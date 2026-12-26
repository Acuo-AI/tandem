import { createInterface } from "node:readline"
import { isDeepStrictEqual } from "node:util"
import { createHarness, protocolVersion } from "@acuo/theseus"
import { createEngine } from "@acuo/theseus/engine"

const input = createInterface({ input: process.stdin })[Symbol.asyncIterator]()
async function read() {
  const { done, value } = await input.next()
  if (done) throw Error("Input ended")
  return JSON.parse(value)
}
function send(event) {
  process.stdout.write(JSON.stringify(event) + "\n")
}

const { command, saved, budget } = await read()
const { version, runId } = command
if (version !== protocolVersion) throw Error("Unsupported protocol")
const limits = budget ?? { contextTokens: 131072, outputTokens: 65536 }
let state
if (saved) {
  const { continuation = {}, ...host } = saved
  if (Object.keys(continuation).some(key => Object.hasOwn(host, key))) throw Error("Invalid saved run")
  state = { ...continuation, ...host }
  if (saved.continuation === undefined && saved.pending.length) {
    if (host.runId !== runId || host.version !== version || !["waiting", "suspended"].includes(host.status)) throw Error("Invalid stored batch")
    let imported
    const previous = host.results.map(result => result.call)
    const replay = createHarness({
      engine: createEngine(limits),
      store: {
        load: () => imported,
        commit(next, revision) {
          if (next.runId !== runId || (imported?.revision ?? 0) !== revision) return false
          imported = next
          return true
        }
      },
      verifyResult: result => host.results.some(value => isDeepStrictEqual(value, result)),
      async *model(turn, signal, context) {
        if (context.purpose === "compaction") return
        yield { kind: "calls", calls: !turn.results.length && previous.length ? previous : host.pending }
      }
    })
    const { input, instructions, tools } = host
    for await (const event of replay.run({ version, runId, kind: "start", input, instructions, tools })) {
      if (event.kind === "calls" && !isDeepStrictEqual(event.calls, previous.length ? previous : host.pending)) throw Error("Changed batch")
    }
    if (previous.length) {
      for await (const event of replay.run({ version, runId, kind: "results", revision: imported.revision, results: host.results })) {
        if (event.kind === "accepted" && !isDeepStrictEqual(event.results, host.results)) throw Error("Changed receipts")
      }
    }
    if (!imported.checkpoint || !isDeepStrictEqual(imported.pending, host.pending) || !isDeepStrictEqual(imported.results, host.results)) throw Error("Cannot restore batch")
    state = { ...imported, ...host }
  }
}
const authorized = [...(saved?.results ?? []), ...(command.results ?? [])]
const harness = createHarness({
  engine: createEngine(limits),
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
  async *model(turn, signal, context) {
    if (context.purpose === "compaction") return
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
      else if (kind === "candidate") {
        if (typeof text !== "string") throw Error("Missing answer")
        yield { kind, text: JSON.stringify(text) }
      }
      else throw Error("Invalid reply")
      return
    }
  }
})
for await (const event of harness.run(command)) {
  if (event.kind === "candidate") event.text = JSON.parse(event.text)
  send(event)
  if (event.kind === "calls") {
    if (!state.checkpoint || state.status !== "waiting" || state.revision !== event.revision) throw Error("Missing saved run")
    const { version, runId, revision, input, instructions, tools, status, pending, results, ...continuation } = state
    send({ version, runId, revision, continuation })
  }
}
process.stdin.destroy()
