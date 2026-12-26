import { randomUUID } from 'node:crypto'
import { isDeepStrictEqual } from 'node:util'
import { createHarness, protocolVersion } from '@acuo/theseus'
import { createEngine } from '@acuo/theseus/engine'

export const maximumFrameBytes = 16 * 1024 * 1024

export class RuntimeError extends Error {
  constructor(code) {
    super(code)
    this.code = code
  }
}

function requireValue(condition, code = 'invalid_request') {
  if (!condition) throw new RuntimeError(code)
}

function plainObject(value) {
  return value !== null && typeof value === 'object' && !Array.isArray(value)
}

function text(value) {
  return typeof value === 'string'
}

function clone(value) {
  return JSON.parse(JSON.stringify(value))
}

export const checkpointVersion = 2

function restoreSeed(snapshot) {
  const { events, pending, position } = snapshot
  requireValue(Number.isSafeInteger(position) && position > 0 && Array.isArray(events) && events.length > 0 &&
    Array.isArray(pending?.calls), 'invalid_snapshot')
  const local = new Map()
  const seed = events.map((event, seq) => {
    requireValue(plainObject(event) && Number.isSafeInteger(event.seq) && event.seq >= 0 && event.seq < position &&
      !local.has(event.seq), 'invalid_snapshot')
    local.set(event.seq, seq)
    const copy = { ...event, seq }
    if (copy.surfaceOp) {
      copy.surfaceOp = 'append'
      if (event.type === 'tool/result' && event.sourceEventSeqs) {
        copy.sourceEventSeqs = event.sourceEventSeqs.map(index => local.get(index))
        requireValue(copy.sourceEventSeqs.every(Number.isSafeInteger), 'invalid_snapshot')
      } else delete copy.sourceEventSeqs
    }
    return copy
  })
  const calls = pending.calls.map(call => {
    requireValue(plainObject(call) && local.has(call.seq), 'invalid_snapshot')
    return { ...call, seq: local.get(call.seq) }
  })
  return { ...snapshot, events: seed, pending: { ...pending, calls } }
}

function normalizeStart(start) {
  requireValue(plainObject(start) && start.type === 'start')
  requireValue(text(start.systemPrompt) && text(start.prompt))
  requireValue(Number.isSafeInteger(start.contextTokens) && start.contextTokens > 0)
  requireValue(Number.isSafeInteger(start.outputTokens) && start.outputTokens > 0 && start.outputTokens < start.contextTokens)
  requireValue(Array.isArray(start.tools) && start.tools.length <= 256)
  const names = new Set()
  for (const tool of start.tools) {
    requireValue(plainObject(tool) && text(tool.name) && /^[A-Za-z0-9_-]{1,128}$/.test(tool.name))
    requireValue(!names.has(tool.name) && text(tool.description) && plainObject(tool.parameters))
    names.add(tool.name)
  }
  requireValue(start.checkpointVersion === undefined || start.checkpointVersion === checkpointVersion, 'unsupported_checkpoint')
  const saved = start.snapshot ?? null
  const incremental = saved?.version === checkpointVersion
  requireValue(!incremental || start.checkpointVersion === checkpointVersion, 'unsupported_checkpoint')
  const snapshot = incremental ? restoreSeed(saved) : saved
  const results = start.toolResults ?? []
  requireValue(Array.isArray(results))
  if (snapshot !== null) {
    requireValue(plainObject(snapshot) && (incremental || snapshot.version === protocolVersion) && text(snapshot.sessionId), 'invalid_snapshot')
    requireValue(Array.isArray(snapshot.events) && snapshot.events.length > 0 && plainObject(snapshot.pending), 'invalid_snapshot')
    requireValue(Array.isArray(snapshot.pending.calls) && snapshot.pending.calls.length > 0 && plainObject(snapshot.pending.log), 'invalid_snapshot')
    requireValue(results.length === snapshot.pending.calls.length, 'result_mismatch')
    const ids = new Set()
    for (const [index, call] of snapshot.pending.calls.entries()) {
      const result = results[index]
      requireValue(plainObject(call) && text(call.id) && text(call.name) && text(call.arguments) && Number.isSafeInteger(call.seq), 'invalid_snapshot')
      requireValue(!ids.has(call.id), 'invalid_snapshot')
      ids.add(call.id)
      requireValue(plainObject(result) && result.tool_call_id === call.id && text(result.content), 'result_mismatch')
      requireValue(result.isError === undefined || typeof result.isError === 'boolean', 'result_mismatch')
    }
  } else requireValue(results.length === 0, 'result_mismatch')
  return { ...clone(start), snapshot: clone(snapshot), toolResults: clone(results) }
}

function wireMessage(message) {
  const chunks = []
  const reasoning = []
  const calls = []
  for (const block of message.content) {
    if (block.type === 'text') chunks.push(block.text)
    else if (block.type === 'reasoning') reasoning.push(block.text)
    else if (block.type === 'tool-call') calls.push({ id: block.id, name: block.name, arguments: block.arguments })
    else if (block.type === 'tool-addition') chunks.push(`Tool now available: ${block.toolName}`)
    else if (block.type === 'tool-removal') chunks.push(`Tool no longer available: ${block.toolName}`)
    else throw new RuntimeError('unsupported_content')
  }
  const result = { role: message.role === 'developer' ? 'user' : message.role, content: chunks.join('\n') }
  if (calls.length) result.tool_calls = calls
  if (reasoning.length) result.reasoning_content = reasoning.join('\n')
  if (message.role === 'tool') result.tool_call_id = message.toolCallId
  return result
}

function checkedReply(response) {
  requireValue(response?.type === 'model_result' && text(response.content) && Array.isArray(response.tool_calls ?? []), 'invalid_model_response')
  const calls = response.tool_calls ?? []
  const ids = new Set()
  for (const call of calls) {
    requireValue(plainObject(call) && text(call.id) && call.id.trim() && !ids.has(call.id), 'invalid_model_response')
    requireValue(text(call.name) && call.name.trim() && text(call.arguments), 'invalid_model_response')
    ids.add(call.id)
  }
  requireValue(response.finish_reason !== 'length', 'response_cut_short')
  requireValue(response.finish_reason === (calls.length ? 'tool_calls' : 'stop'), 'invalid_model_response')
  requireValue(calls.length || response.content.trim(), 'response_empty')
  return { calls, content: response.content }
}

function history(start) {
  const events = start.snapshot?.events ?? []
  const visible = []
  for (const entry of events) {
    if (entry.surfaceOp?.op === 'replace') {
      const { startSeq, endSeq } = entry.surfaceOp
      const first = visible.findIndex(item => item.seq === startSeq)
      const last = visible.findIndex(item => item.seq === endSeq)
      requireValue(first >= 0 && last >= first, 'invalid_snapshot')
      visible.splice(first, last - first + 1, entry)
      continue
    }
    if (entry.surfaceOp && ['user/message', 'assistant/message', 'tool/result'].includes(entry.type)) {
      visible.push(entry)
    }
  }
  const prior = start.snapshot?.pending
  if (prior) {
    for (const call of prior.calls) {
      const record = events[call.seq]
      requireValue(record?.type === 'tool/call' && record.data.callId === call.id &&
        record.data.name === call.name && record.data.arguments === call.arguments, 'invalid_snapshot')
    }
    const last = visible.at(-1)
    requireValue(last?.type === 'assistant/message' && isDeepStrictEqual(wireMessage(last.data.message).tool_calls,
      prior.calls.map(({ id, name, arguments: raw }) => ({ id, name, arguments: raw }))), 'invalid_snapshot')
  }
  return visible
}

function hostCalls(items, tools) {
  return items.map(({ id, name, arguments: raw }) => {
    let value
    try { value = JSON.parse(raw) } catch {}
    if (plainObject(value) && tools.some(tool => tool.name === name)) return { id, name, arguments: value }
    return { id, name: 'tandem.repair', arguments: { name, raw } }
  })
}

function offeredTools(start) {
  const tools = start.tools.map(({ name, description, parameters }) => ({ name, description, schema: parameters }))
  tools.push({ name: 'tandem.repair', description: 'Return an invalid proposal for correction.', schema: { type: 'object' } })
  return tools
}

async function handoff(start, response, signal) {
  const tools = offeredTools(start)
  const runId = randomUUID()
  const calls = hostCalls(response.calls, tools)
  let state
  const harness = createHarness({
    engine: createEngine({ contextTokens: start.contextTokens, outputTokens: start.outputTokens }),
    store: {
      load: () => state,
      commit(next, previous) {
        if (next.runId !== runId || (state?.revision ?? 0) !== previous) return false
        state = next
        return true
      }
    },
    verifyResult: () => false,
    async *model() {
      signal.throwIfAborted()
      yield { kind: 'calls', calls, text: response.content }
    }
  })
  for await (const event of harness.run({ version: protocolVersion, runId, kind: 'start', tools,
    input: start.prompt, instructions: start.systemPrompt })) signal.throwIfAborted()
  requireValue(state.checkpoint && isDeepStrictEqual(state.pending, calls), 'invalid_snapshot')
  return state
}

async function dispatch(start, prior, model, signal) {
  const tools = offeredTools(start)
  const { contextTokens, outputTokens } = start
  const pending = start.snapshot?.pending
  let state = pending?.log?.run
  if (state) {
    requireValue(state.status === 'waiting' && state.checkpoint && state.version === protocolVersion &&
      isDeepStrictEqual(state.pending, hostCalls(pending.calls, state.tools)), 'invalid_snapshot')
    try { createEngine({ contextTokens, outputTokens }).validate(state) }
    catch { throw new RuntimeError('invalid_snapshot') }
  }
  if (pending && (!state || !isDeepStrictEqual(state.tools, tools) || state.input !== start.prompt)) {
    state = await handoff(start, { calls: pending.calls, content: '' }, signal)
  }
  const runId = state?.runId ?? randomUUID()
  let response
  let fault
  let summarizing = false
  const results = []
  const engine = createEngine({ contextTokens, outputTokens, context: () => ({ instructions: start.systemPrompt }) })
  const harness = createHarness({
    engine,
    store: {
      load: id => state?.runId === id ? state : undefined,
      commit(next, revision) {
        if (next.runId !== runId || (state?.revision ?? 0) !== revision) return false
        state = next
        return true
      }
    },
    verifyResult(result) {
      return results.some(value => isDeepStrictEqual(value, result)) ||
        pending?.log.run?.results.some(value => isDeepStrictEqual(value, result)) === true
    },
    async *model(turn, active, context) {
      try {
        const compact = context.purpose === 'compaction'
        if (compact && !summarizing) return
        const request = {
          type: 'model', id: randomUUID(), purpose: context.purpose, tools: start.tools,
          toolChoice: compact ? 'none' : 'auto',
          messages: compact ? context.messages : await prior(async messages => {
            summarizing = true
            try { return await harness.compaction.summarize(messages, signal) }
            finally { summarizing = false }
          })
        }
        signal.throwIfAborted()
        const reply = checkedReply(await model(request, AbortSignal.any([signal, active])))
        signal.throwIfAborted()
        if (compact) {
          requireValue(!reply.calls.length, 'invalid_model_response')
          yield { kind: 'candidate', text: reply.content }
          return
        }
        response = reply
        if (reply.calls.length) yield { kind: 'calls', calls: hostCalls(reply.calls, tools), text: reply.content }
        else yield { kind: 'candidate', text: reply.content }
      } catch (error) {
        if (!summarizing) fault = error
        throw error
      }
    }
  })
  const opening = { version: protocolVersion, kind: 'start', runId, instructions: start.systemPrompt, input: start.prompt, tools }
  try {
    for (const [index, result] of start.toolResults.entries()) {
      results.push({ runId, call: state.pending[index], outcome: result.isError ? { kind: 'failed', reason: result.content } : { kind: 'value', value: result.content } })
    }
    const command = pending ? { version: protocolVersion, kind: 'results', runId, revision: state.revision, results } : opening
    let terminal
    for await (const event of harness.run(command)) {
      signal.throwIfAborted()
      terminal = event
    }
    if (fault) throw fault
    requireValue(response && terminal?.revision === state.revision && terminal.runId === runId, 'invalid_model_response')
    if (response.calls.length) {
      requireValue(terminal.kind === 'calls' && state.checkpoint &&
        isDeepStrictEqual(terminal.calls, hostCalls(response.calls, tools)), 'invalid_tool_batch')
    } else requireValue(terminal.kind === 'candidate' && terminal.text === response.content, 'invalid_model_response')
    return { response, state }
  } catch (error) {
    signal.throwIfAborted()
    throw fault ?? (error instanceof RuntimeError ? error : new RuntimeError('invalid_snapshot'))
  }
}

export async function advance(input, model, signal = new AbortController().signal) {
  const start = normalizeStart(input)
  signal.throwIfAborted()
  const previous = input.snapshot
  const incremental = start.checkpointVersion === checkpointVersion
  const sessionId = previous?.sessionId ?? randomUUID()
  const offset = previous?.position ?? previous?.events.length ?? 0
  const events = []
  const active = history(start).map(entry => previous.events[entry.seq])
  const previousCalls = previous?.pending.calls ?? []
  const turn = (previous?.pending.log.turn ?? 0) + 1
  const append = (type, data, fields = {}) => {
    const event = { type, data, seq: offset + events.length, time: Date.now(), ...fields }
    events.push(event)
    if (event.surfaceOp && type !== 'system/message') active.push(event)
    return event.seq
  }
  const message = (role, text, source = { kind: role }) => ({
    id: randomUUID(), role, source, content: [{ type: 'text', text }],
  })
  let opening = previous?.events.find(entry => entry.type === 'system/message')?.seq
  if (!previous) {
    opening = append('system/message', { turn, step: 1, message: message('system', start.systemPrompt, { kind: 'system-prompt' }) }, { surfaceOp: 'append' })
    append('user/message', message('user', start.prompt), { surfaceOp: 'append' })
  }
  for (const [index, result] of start.toolResults.entries()) {
    const tool = { ...message('tool', result.content, { kind: 'tool', callId: result.tool_call_id }), toolCallId: result.tool_call_id, isError: result.isError ?? false }
    append('tool/result', { turn: turn - 1, step: 1, message: tool }, { surfaceOp: 'append', sourceEventSeqs: [previousCalls[index].seq] })
  }
  let summarized = false
  const messages = entries => entries.map(entry => wireMessage(entry.data.message ?? entry.data))
  const system = { role: 'system', content: start.systemPrompt }
  const prompt = async summarize => {
    let rows = messages(active)
    const boundary = active.findLastIndex(event => event.type === 'assistant/message')
    const available = start.contextTokens - start.outputTokens
    const size = JSON.stringify([system, ...rows, ...start.tools]).length
    if (boundary > 1 && size >= 3 * available) {
      const originals = active.slice(0, boundary)
      const source = [system, ...messages(originals), { role: 'user', content: 'Summarize the completed work, evidence and outstanding steps. Preserve corrections and decisions.' }]
      let summary
      try { summary = await summarize(source) }
      catch { signal.throwIfAborted() }
      const text = 'Earlier work, for reference only.\n' + summary
      if (summary && text.length < JSON.stringify(originals).length) {
        summarized = true
        append('compaction/summary', { turn, step: 1, summary })
        const replaced = active.splice(0, boundary)
        append('user/message', message('user', text), { surfaceOp: { op: 'replace', startSeq: replaced[0].seq, endSeq: replaced.at(-1).seq },
          sourceEventSeqs: replaced.map(entry => entry.seq) })
        active.unshift(active.pop())
        rows = messages(active)
      }
    }
    if (!rows.some(row => row.role === 'user' && row.content === start.prompt)) rows.unshift({ role: 'user', content: start.prompt })
    if (previous) rows.push({ role: 'user', content: 'Continue the assignment using the saved tool results. Do not repeat completed actions.' })
    return [system, ...rows]
  }
  const { state, response } = await dispatch(start, prompt, model, signal)
  const { calls, content } = response
  const assistant = message('assistant', content, { kind: 'model', provider: 'tandem', model: 'selected' })
  if (!content) assistant.content = []
  assistant.content.push(...calls.map(call => ({ type: 'tool-call', ...call })))
  append('assistant/message', { turn, step: 1, message: assistant, stream: [] }, { surfaceOp: 'append' })
  const requests = calls.map(call => ({ ...call, seq: append('tool/call', { turn, step: 1, callId: call.id, name: call.name, arguments: call.arguments }) }))
  const log = { turn, step: 1 }
  if (calls.length) {
    const reset = summarized || Buffer.byteLength(JSON.stringify(state)) > maximumFrameBytes / 4
    log.run = reset ? await handoff(start, response, signal) : state
  }
  const pending = calls.length ? { calls: requests, log } : null
  const retained = opening === undefined ? [] : [opening]
  for (const event of active) {
    if (event.type === 'tool/result') retained.push(...event.sourceEventSeqs)
    retained.push(event.seq)
  }
  retained.push(...requests.map(entry => entry.seq))
  const snapshot = incremental
    ? { version: checkpointVersion, sessionId, position: offset + events.length, events, active: retained, pending }
    : { version: protocolVersion, sessionId, events: [...(previous?.events ?? []), ...events], pending }
  return pending ? { type: 'boundary', snapshot, content, toolCalls: calls } : { type: 'final', snapshot, content }
}
