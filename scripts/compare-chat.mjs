import { createInterface } from "node:readline"
import { isDeepStrictEqual } from "node:util"
import { createHarness, protocolVersion } from "@acuo/theseus"

const input = createInterface({ input: process.stdin })[Symbol.asyncIterator]()
async function read() {
  const { done, value } = await input.next()
  if (done) throw Error("Input ended")
  return JSON.parse(value)
}
function send(event) {
  process.stdout.write(JSON.stringify(event) + "\n")
}

const { command, saved } = await read()
const { version, runId } = command
if (version !== protocolVersion) throw Error("Unsupported protocol")
let state = saved
const authorized = [...(saved?.results ?? []), ...(command.results ?? [])]
const harness = createHarness({
  store: {
    load(id) {
      return state?.runId === id ? state : undefined
    },
    commit(next, previous) {
      if (next.runId !== runId || (state?.revision ?? 0) !== previous) return false
      state = next
      return true
    }
  },
  verifyResult(result) {
    return authorized.some(item => isDeepStrictEqual(result, item))
  },
  async *model(turn, signal) {
    if (turn.runId !== runId || !isDeepStrictEqual(turn.results, authorized)) throw Error("Results changed")
    const revision = state.revision
    send({ version, runId, revision, kind: "model" })
    while (!signal.aborted) {
      const reply = await read()
      if (reply.version !== version || reply.runId !== runId || reply.revision !== revision) throw Error("Wrong turn")
      const { kind, text, calls } = reply
      if (kind === "progress") {
        yield { kind, text }
        continue
      }
      if (kind === "calls") yield { kind, calls }
      else if (kind === "candidate") yield { kind, text }
      else throw Error("Invalid reply")
      return
    }
  }
})
for await (const event of harness.run(command)) send(event)
process.stdin.destroy()
