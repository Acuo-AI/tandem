import { createInterface } from "node:readline"

const input = createInterface({ input: process.stdin })[Symbol.asyncIterator]()
const { command: { version, runId, input: fault, instructions } } = JSON.parse((await input.next()).value)
const send = value => process.stdout.write(JSON.stringify(value) + "\n")
const position = { version, runId, revision: 1 }
send({ ...position, kind: "started" })
const request = { ...position, kind: "model" }
if (fault === "foreign") request.runId += "other"
if (fault === "endpoint") request.endpoint = "elsewhere"
if (fault === "tools") request.tools = []
if (fault === "revision") request.revision++
if (fault === "exit") process.exit(1)
send(request)
const { value } = await input.next()
if (value) {
  if (instructions === "window_control" || instructions === "window_guidance") process.exit(1)
  const result = { ...JSON.parse(value), revision: 2 }
  if (fault === "target") result.calls[0].arguments.bed = "elsewhere"
  if (fault === "answer") result.text = "Unverified"
  if (fault === "broken") process.stdout.write('{\n')
  if (fault === "stale") result.revision--
  send(result)
  if (fault === "duplicate") send(result)
  if (fault === "late failure") process.exitCode = 1
}
process.stdin.destroy()
