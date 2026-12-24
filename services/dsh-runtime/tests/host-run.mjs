import { createInterface } from "node:readline"
import { permission } from "node:process"

if (!permission || permission.has("child") || permission.has("fs.write", import.meta.filename) ||
    permission.has("fs.read", "/etc/passwd") || process.env.TANDEM_HOST_CANARY) process.exit(2)

const input = createInterface({ input: process.stdin })[Symbol.asyncIterator]()
async function read() {
  const { value, done } = await input.next()
  if (done) throw Error()
  return JSON.parse(value)
}
function send(frame) {
  process.stdout.write(JSON.stringify(frame) + "\n")
}

const { command, saved } = await read()
const { version, runId, kind } = command
if (version !== 1 || !runId || (kind === "start" ? saved != null :
    saved.runId !== runId || saved.revision !== command.revision)) process.exit(3)
const revision = (saved?.revision ?? 0) + 1
const position = { version, runId, revision }
const pending = saved?.pending ?? []
switch (kind) {
  case "start": send({ ...position, kind: "started" }); break
  case "results": send({ ...position, kind: "accepted", results: command.results }); break
  case "suspend": send({ ...position, kind: "suspended" }); break
  case "resume": send({ ...position, kind: "resumed", pending }); break
  case "cancel": send({ ...position, kind: "cancelled" }); break
  default: process.exit(4)
}
if (kind === "start" || kind === "results" || (kind === "resume" && !pending.length)) {
  send({ ...position, kind: "model" })
  for (;;) {
    const reply = await read()
    if (reply.runId !== runId || reply.version !== version || reply.revision !== revision) process.exit(5)
    if (reply.kind === "progress") {
      send(reply)
      continue
    }
    if (reply.kind !== "candidate" && reply.kind !== "calls") process.exit(6)
    send({ ...reply, revision: revision + 1 })
    break
  }
}
process.stdin.destroy()
