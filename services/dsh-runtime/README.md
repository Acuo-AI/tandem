# Tandem DSH runtime

This package runs Tandem's background task loop using the pinned DeepSeek Harness SDK. It supplies DSH with host-owned model completions and host-owned tools. It does not load DSH's CLI, filesystem tools, shell tools, provider credentials, user plugins, or package installation features.

Node 24.22.3 or newer is required. Install dependencies with `npm ci --ignore-scripts`, run checks with `npm test`, and start the process with `node sidecar.mjs`. Tandem's application package includes its own Node runtime and dependencies.

## Responsibility boundaries

DSH owns agent turns, message history, tool-call interpretation, and history compaction. Tandem owns model selection and inference settings, model admission, tool schemas, permission decisions, effect execution, receipts, task scheduling, cancellation, and durable checkpoints. Every model request passes through Tandem. Every tool batch returns to Tandem before any effect occurs.

The integration uses public DSH plugins and extension APIs. `runtime.mjs` registers a model adapter and a tool executor. The executor checkpoints the full batch and yields. It never invokes the registered tool implementations. Only the supplied tool schemas are advertised, in the supplied order.

## Comparing a separate process

Run `mise run native-dsh-test` from the repository root. The comparison uses disposable Mac stores and a simulated service. The app still uses its usual chat loop and DSH driver by default.

The comparison starts `tests/host-run.mjs` with just the files it needs to read. Each command runs in a new child. The host supplies the run state, receives the transition event and checks any model request against the active run and revision. The child can request the host’s selected model. It has no credentials, network access or ability to run the tools. The host checks progress and the final proposal against the model response, waits for a clean exit and validates the whole batch before allowing any action.

This interface uses version 1 commands (`start`, `results`, `suspend`, `resume` and `cancel`) and argument objects. Tandem compares those objects with the arguments it approved and binds each result to the original call in order. The DSH sidecar below keeps its own checkpoint version and JSON argument strings.

If a comparison fails, check the first difference. A rejected request should never reach the model. A rejected batch should leave the service untouched. A lost reply can still have a saved receipt, so compare actual writes with the ledger before repeating anything. The scripted run checks the host contract. It does not measure model quality.

## Process protocol

Input and output use one JSON object per line over standard input and standard output. Each frame is limited to 16 MiB. The process handles one start request and exits after a boundary, a final answer, or an error. Standard output is reserved for protocol messages.

A start request contains:

```json
{
  "type": "start",
  "checkpointVersion": 2,
  "systemPrompt": "Trusted task instructions",
  "prompt": "The assignment",
  "tools": [{ "name": "lookup", "description": "Look up a record", "parameters": { "type": "object", "properties": {} } }],
  "contextTokens": 131072,
  "outputTokens": 65536,
  "snapshot": null,
  "toolResults": []
}
```

A version 2 host waits for `checkpoint` with `version` 2 before accepting any model request. Omitting `checkpointVersion` keeps the original whole-snapshot protocol. If an older snapshot plus the latest results would exceed one frame, the host sends `snapshotDigest` in place of `snapshot`. After the runtime acknowledges `snapshotFrame`, the host sends that JSON snapshot as a separate frame. Each frame must fit the same limit. The runtime checks the SHA-256 of the snapshot bytes before inference.

The runtime emits `model` with a string `id`, messages, tools, `toolChoice`, and `purpose`. Messages carry `role`, string `content`, and optional `tool_calls` or `tool_call_id`. Each tool call has `id`, `name`, and a raw JSON `arguments` string. The host answers with `model_result`, the same `id`, string `content`, optional `tool_calls`, and `finish_reason` (`stop`, `tool_calls`, or `length`). Optional `reasoning_content` is preserved. Alternatively, the host returns `model_error` with the same `id` and a failure `code`.

The runtime then emits one of:

- `boundary`: an opaque `snapshot`, ordered `toolCalls`, and the latest assistant `content` for progress display.
- `final`: an opaque `snapshot` and verified nonempty assistant `content` from a completed DSH turn.
- `error`: a concise failure `code`. The process exits unsuccessfully.

`final` describes a completed agent turn, not an independent guarantee that the task's claims or effects are correct. Task verification remains part of the assignment and the host's completion policy. A response cut off by the model's output limit is an error, never a successful final answer.

The host persists a boundary before executing any tool. After executing or denying the ordered calls through its existing authority and effect ledger, the host starts a new process with that snapshot and exactly one matching receipt per pending call. Each receipt contains `tool_call_id`, string `content`, and optional boolean `isError`. Extra `role: "tool"` fields are accepted. Missing, reordered, duplicate, or extra receipts are rejected before inference.

The runtime seeds a new in-memory DSH session from the active history, appends the actual receipts with their original source references, closes the interrupted turn, and resumes. It does not call DSH's disk-session recovery path, which would manufacture unknown-outcome receipts before the host reconciles effects. If a host crashes during an effect, the host must reconcile its durable ledger before supplying the receipt. Replaying the same saved snapshot does not itself execute any effect.

A `cancel` input or termination signal aborts pending model requests and the DSH agent. Closing standard input before a result is a failure. Unknown or duplicate model response identifiers are rejected.

## Compaction and limits

The standard DSH token meter and basic compaction plugin summarize earlier history through the same host model adapter. The meter currently estimates text at four characters per token with structural overhead. It is not the selected model's exact tokenizer. The compaction threshold reserves the start request's `outputTokens` and additional headroom, and summaries request no tools. `outputTokens` is a planning reserve only: it never appears in a `model` message, and the host decides whether its model request carries an output limit. Output and thinking settings remain host-owned; this runtime adds no thinking-token cap or per-task tool-round cap.

Version 2 returns new events, the absolute position after the last event, the ordered sequence numbers on the active surface and the pending batch. The host stores new events once per segment. Each segment identifies its task, session, parent, position and event hashes. A restore sends the active events and turn markers. The runtime maps their original sequence numbers to local positions and converts new source references back to absolute positions before returning them. Older results remain readable by task, revision and sequence range after compaction.

The Mac app writes and verifies the segment in a transaction before moving the task's saved pointer. If either step is interrupted, the prior pointer still works. On the next attempt the host checks the segment chain and active events against the pending batch before dispatch. Recorded outcomes come from the effect ledger. Uncertain actions need reconciliation. The first successful version 2 save imports the original version 1 events, preserving the old snapshot for recovery. Deleting the task removes both formats.

Run `mise run dsh-test` to compare model-visible history and original receipts across 68 restores with 256 KiB results. The test measures serialized input and output against the frame limit and compares earlier results and their call references. `mise run native-dsh-test` exercises the Mac database, rollback after an interrupted write, process loss, legacy import, approval after repair and removal of saved evidence.

This first adapter supports text and structured tool calls. Image and file content blocks fail explicitly until a host-mediated representation is added. Host inference context limits and wire limits still apply. Model responses are bounded to 4 MiB, saved results to 6 MB, and task snapshots to 8 MB. Long final answers are retained without the previous 40,000-character report clipping. Oversized output fails explicitly. Progress text is shortened separately from the saved answer.

## Window guidance

The foreground Mac host sends `window_guidance` with a single opaque observation ID. The runtime requests a model response for that ID with no tools. The host checks the live window, frame, permissions and selected route before inference and again before using the answer. The response carries words and optional bounds relative to the top left of the image. Bounds must fit within the unit square.

The runtime returns `guidance` for the same observation. This exchange creates no task snapshot. Pixels and service credentials stay out of the runtime protocol. The host discards stale answers and ends the exchange when sharing stops.

For a window with explicit control, the Mac sends `window_control` and a fresh observation ID. The runtime requests one typed proposal and validates the reply for that observation. The host checks the actual window, focus, capture, permissions, current message and any required decision again before dispatch. Only the Mac can send input. It records the admission and the observed result in the conversation’s effect ledger. After interruption, the host reconciles uncertain steps with the person before retrying. A proposal alone supplies no approval.

## Extending the runtime

Add DSH behavior through explicit imports and registered plugins. Tool additions belong in the host's schema and authority implementation. A new plugin must not introduce direct filesystem access, shell execution, credential discovery, or network inference outside the host bridges. Keep the pinned versions and lockfile aligned when upgrading DSH, then rerun the contract tests for resumed effects, cancellation, malformed calls, and compaction.
