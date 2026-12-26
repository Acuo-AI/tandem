import test from 'node:test'
import { createHash } from 'node:crypto'
import assert from 'node:assert/strict'
import { spawn } from 'node:child_process'
import { createInterface } from 'node:readline'
import { advance } from '../runtime.mjs'
const tools = [
  { name: 'read', description: 'Read a host approved file.', parameters: { type: 'object', properties: { path: { type: 'string' } }, required: ['path'], additionalProperties: false } },
  { name: 'write', description: 'Write a host approved file.', parameters: { type: 'object', properties: { path: { type: 'string' }, content: { type: 'string' } }, required: ['path', 'content'], additionalProperties: false } }
]
const start = () => ({ type: 'start', systemPrompt: 'Complete the assignment and verify it.', prompt: 'Fix the project and verify the result.', tools, contextTokens: 131072, outputTokens: 65536 })
const call = (id, name = 'read', args = '{"path":"fixture.txt"}') => ({ id, name, arguments: args })
const calls = (...tool_calls) => ({ type: 'model_result', content: '', tool_calls, finish_reason: 'tool_calls' })
const done = content => ({ type: 'model_result', content, finish_reason: 'stop' })
const receipt = (id, content, isError = false) => ({ role: 'tool', tool_call_id: id, content, isError })
const restore = (base, boundary, toolResults) => ({ ...base, snapshot: boundary.snapshot, toolResults })
const openingSystemOnly = request => assert.equal(request.messages.findIndex((message, index) => index > 0 && message.role === 'system'), -1, `late system message in a ${request.purpose} request`)
const summaries = result => result.snapshot.events.filter(event => event.type === 'compaction/summary').length

async function boundary(base = start(), items = [call('read-1')]) {
  return advance(base, async request => {
    assert.deepEqual(request.tools, base.tools)
    assert.equal(request.toolChoice, 'auto')
    assert.deepEqual(Object.keys(request).sort(), ['id', 'messages', 'purpose', 'toolChoice', 'tools', 'type'])
    return calls(...items)
  })
}

function restoreDelta(base, response, log, toolResults) {
  const { events, active, position, ...state } = response.snapshot
  assert.equal(state.version, 2)
  assert.equal(position, log.length + events.length)
  for (const event of events) {
    assert.equal(event.seq, log.length)
    log.push(event)
  }
  return { ...base, toolResults, snapshot: { ...state, position, events: active.map(seq => log[seq]) } }
}

test('checkpoint recovery sends only active events and keeps exact prior evidence past one frame', async () => {
  const base = { ...start(), checkpointVersion: 2, contextTokens: 98304, outputTokens: 2048 }
  const log = []
  let current = await boundary(base)
  const body = 'abcdef12'.repeat(32768)
  let compactions = 0
  let peak = 0
  const receipts = []
  for (let i = 1; i <= 68; i++) {
    const content = 'verified batch ' + i + ' ' + body
    receipts.push(content)
    const step = restoreDelta(base, current, log, [receipt(current.toolCalls[0].id, content)])
    peak = Math.max(peak, Buffer.byteLength(JSON.stringify(step)))
    current = await advance(step, async request => {
      openingSystemOnly(request)
      if (request.purpose === 'compaction') {
        compactions++
        return done('Counted and verified.')
      }
      return i === 68 ? done('Verified all batches.') : calls(call('read-' + (i + 1)))
    })
    peak = Math.max(peak, Buffer.byteLength(JSON.stringify(current)))
  }
  restoreDelta(base, current, log, [])
  assert.equal(current.type, 'final')
  assert.ok(compactions > 1)
  assert.ok(peak < 16 * 1024 * 1024)
  const saved = log.filter(event => event.type === 'tool/result')
  assert.deepEqual(saved.map(event => event.data.message.content[0].text), receipts)
  assert.ok(Buffer.byteLength(JSON.stringify(log)) > 16 * 1024 * 1024)
  for (const entry of saved) assert.equal(log[entry.sourceEventSeqs[0]].data.callId, entry.data.message.toolCallId)
})

test('upgrade keeps the original snapshot, matches pending calls and rejects rearranged history', async () => {
  const first = await boundary(start(), [call('one'), call('two')])
  const before = structuredClone(first)
  const base = { ...start(), checkpointVersion: 2 }
  const next = await advance(restore(base, first, [receipt('one', 'a'), receipt('two', 'b')]), async () => calls(call('three'), call('four')))
  assert.deepEqual(first, before)
  const log = [...first.snapshot.events]
  const step = restoreDelta(base, next, log, [receipt('three', 'c'), receipt('four', 'd')])
  const bad = structuredClone(step)
  bad.snapshot.events.pop()
  await assert.rejects(advance(bad, async () => assert.fail('unexpected model')), { code: 'invalid_snapshot' })
  await assert.rejects(advance({ ...step, toolResults: [...step.toolResults].reverse() }, async () => assert.fail('unexpected model')), { code: 'result_mismatch' })
  const completed = await advance(step, async request => {
    assert.deepEqual(request.messages.filter(item => item.role === 'tool').map(item => item.content), ['a', 'b', 'c', 'd'])
    return done('Verified.')
  })
  assert.equal(completed.type, 'final')
})

test('real Theseus loop restores verified results through read, correction, write and final verification', async () => {
  const base = start()
  const first = await boundary(base)
  assert.equal(first.type, 'boundary')
  const second = await advance(restore(base, first, [receipt('read-1', 'Failing assertion: expected 2, received 1')]), async request => {
    assert.deepEqual(request.messages.filter(message => message.role === 'tool'), [{ role: 'tool', content: 'Failing assertion: expected 2, received 1', tool_call_id: 'read-1' }])
    return calls(call('write-1', 'write', '{"path":"fixture.txt","content":"2"}'))
  })
  const third = await advance(restore(base, second, [receipt('write-1', 'Saved')]), async request => {
    assert.equal(request.messages.filter(message => message.role === 'tool').length, 2)
    return calls(call('verify-1'))
  })
  const final = await advance(restore(base, third, [receipt('verify-1', 'Checks passed')]), async request => {
    assert.deepEqual(request.messages.filter(message => message.role === 'tool').map(message => message.tool_call_id), ['read-1', 'write-1', 'verify-1'])
    assert.ok(!JSON.stringify(request).includes('TOOL_OUTCOME_UNKNOWN'))
    return done('The correction passed verification.')
  })
  assert.equal(final.type, 'final')
  assert.equal(final.content, 'The correction passed verification.')
  assert.deepEqual(final.snapshot.events.filter(event => event.type === 'tool/result').map(event => event.data.message.toolCallId), ['read-1', 'write-1', 'verify-1'])
})

test('saved messages preserve the previous reader format across a handoff', async () => {
  const first = await boundary(start())
  const next = await advance(restore(start(), first, [receipt('read-1', 'ready')]), async () => calls(call('next')))
  const ids = new Set()
  for (const event of next.snapshot.events) {
    assert.ok(Number.isSafeInteger(event.time))
    if (!event.surfaceOp) continue
    const message = event.data.message ?? event.data
    assert.ok(message.id && !ids.has(message.id))
    ids.add(message.id)
    if (message.role === 'assistant') {
      assert.ok(Array.isArray(event.data.stream))
      assert.deepEqual(message.source, { kind: 'model', provider: 'tandem', model: 'selected' })
    } else if (message.role === 'tool') {
      assert.deepEqual(message.source, { kind: 'tool', callId: message.toolCallId })
    } else if (message.role === 'system') {
      assert.equal(event.seq, 0)
      assert.equal(message.source.kind, 'system-prompt')
    } else {
      assert.equal(message.source.kind, 'user')
    }
  }
  assert.equal(ids.size, 5)
})

test('batch checkpoint contains every call in order and only supplied tools are advertised', async () => {
  const first = await boundary(start(), [call('a'), call('b')])
  assert.deepEqual(first.toolCalls.map(item => item.id), ['a', 'b'])
  const final = await advance(restore(start(), first, [receipt('a', 'A'), receipt('b', 'B')]), async request => {
    assert.deepEqual(request.tools, tools)
    assert.deepEqual(request.messages.filter(message => message.role === 'tool').map(message => message.content), ['A', 'B'])
    return done('Both verified.')
  })
  assert.equal(final.type, 'final')
})

test('denied and malformed tool calls return to the model for correction without local execution', async () => {
  const first = await boundary(start(), [call('bad', 'write', '{broken')])
  assert.equal(first.toolCalls[0].arguments, '{broken')
  const next = await advance(restore(start(), first, [receipt('bad', 'Denied: malformed arguments and no write authorization.', true)]), async request => {
    assert.match(request.messages.find(message => message.role === 'tool').content, /Denied/)
    return calls(call('corrected'))
  })
  assert.equal(next.toolCalls[0].name, 'read')
  assert.equal(next.snapshot.events.filter(event => event.type === 'tool/result')[0].data.message.isError, true)
})

test('missing, reordered, duplicate and extra receipts fail before a model request', async () => {
  const first = await boundary(start(), [call('a'), call('b')])
  for (const receipts of [[], [receipt('a', 'A')], [receipt('b', 'B'), receipt('a', 'A')], [receipt('a', 'A'), receipt('a', 'A')], [receipt('a', 'A'), receipt('b', 'B'), receipt('c', 'C')]]) {
    await assert.rejects(advance(restore(start(), first, receipts), async () => assert.fail('must not request model')), { code: 'result_mismatch' })
  }
})

test('changed pending call references are rejected', async () => {
  const first = await boundary()
  first.snapshot.pending.calls[0].arguments = '{"path":"other.txt"}'
  await assert.rejects(advance(restore(start(), first, [receipt('read-1', 'Result')]), async () => assert.fail('must not request model')), { code: 'invalid_snapshot' })
})

test('cutoff and empty answers never become successful final answers', async () => {
  await assert.rejects(advance(start(), async () => ({ ...done('Partial'), finish_reason: 'length' })), { code: 'response_cut_short' })
  await assert.rejects(advance(start(), async () => done('')), { code: 'response_empty' })
})

test('provider failure and malformed duplicate call IDs do not yield executable checkpoints', async () => {
  await assert.rejects(advance(start(), async () => ({ type: 'model_error', code: 'provider_offline' })))
  await assert.rejects(advance(start(), async () => calls(call('a'), call('a'))))
})

test('Theseus compaction summarizes old tool results and resumes with preserved host schemas', async () => {
  const base = { ...start(), contextTokens: 8192, outputTokens: 1024 }
  let current = await boundary(base)
  const purposes = []
  const sent = []
  for (let index = 0; index < 5; index += 1) {
    const id = current.toolCalls[0].id
    current = await advance(restore(base, current, [receipt(id, `Receipt ${index}: ` + 'verified evidence '.repeat(600))]), async request => {
      purposes.push(request.purpose)
      sent.push(structuredClone(request))
      assert.deepEqual(request.tools, tools)
      if (request.purpose === 'compaction') {
        assert.equal(request.toolChoice, 'none')
        assert.deepEqual(Object.keys(request).sort(), ['id', 'messages', 'purpose', 'toolChoice', 'tools', 'type'])
        return done('Read results verified. Preserve completed writes and continue the assignment.')
      }
      return index === 4 ? done('Completed after compaction.') : calls(call(`next-${index}`))
    })
  }
  assert.equal(current.type, 'final')
  assert.ok(purposes.includes('compaction'))
  assert.ok(summaries(current) > 0)
  sent.forEach(openingSystemOnly)
  assert.equal(current.snapshot.events.filter(event => event.type === 'tool/result').length, 5)
})

test('compaction and a changed system prompt never put a system message after the first', async () => {
  const base = { ...start(), contextTokens: 8192, outputTokens: 1024 }
  const sent = []
  let current = await advance(base, async request => {
    sent.push(structuredClone(request))
    return calls(call('read-0'))
  })
  for (let index = 0; index < 6; index += 1) {
    const id = current.toolCalls[0].id
    const step = { ...base, systemPrompt: `Complete the assignment and verify it, step ${index}.` }
    current = await advance(restore(step, current, [receipt(id, `Receipt ${index}: ` + 'verified evidence '.repeat(600))]), async request => {
      sent.push(structuredClone(request))
      if (request.purpose === 'compaction') return done('Read results verified. Continue the assignment.')
      return index === 5 ? done('Completed after compaction.') : calls(call(`next-${index}`))
    })
  }
  assert.equal(current.type, 'final')
  assert.ok(summaries(current) > 1, `only ${summaries(current)} compaction summaries were committed`)
  const firstCompaction = sent.findIndex(request => request.purpose === 'compaction')
  assert.ok(firstCompaction >= 0 && sent.slice(firstCompaction + 1).some(request => request.purpose === 'conversation'))
  for (const request of sent) {
    openingSystemOnly(request)
    assert.equal(request.messages[0].role, 'system')
  }
  const last = sent.findLast(request => request.purpose === 'conversation')
  assert.equal(last.messages[0].content, 'Complete the assignment and verify it, step 5.')
})

function processRun(onMessage, initial = start()) {
  return new Promise((resolve, reject) => {
    const child = spawn(process.execPath, [new URL('../sidecar.mjs', import.meta.url).pathname], { stdio: ['pipe', 'pipe', 'pipe'] })
    const messages = []
    let stderr = ''
    const timeout = setTimeout(() => { child.kill('SIGKILL'); reject(new Error('Sidecar did not exit')) }, 10000)
    child.stderr.on('data', data => { stderr += data })
    createInterface({ input: child.stdout }).on('line', line => {
      try {
        const message = JSON.parse(line)
        messages.push(message)
        onMessage(message, value => child.stdin.write(JSON.stringify(value) + '\n'))
      } catch (error) { child.kill('SIGKILL'); reject(error) }
    })
    child.on('error', reject)
    child.on('exit', code => { clearTimeout(timeout); resolve({ code, messages, stderr }) })
    child.stdin.write(JSON.stringify(initial) + '\n')
  })
}

test('the host and runtime agree on checkpoint format before any model request', async () => {
  const result = await processRun((message, send) => {
    if (message.type === 'model') send({ ...calls(call('first')), id: message.id })
  }, { ...start(), checkpointVersion: 2 })
  assert.deepEqual(result.messages.map(message => message.type), ['checkpoint', 'model', 'boundary'])
  assert.equal(result.messages[0].version, 2)
  assert.equal(result.messages.at(-1).snapshot.version, 2)
  const refused = await processRun(() => {}, { ...start(), checkpointVersion: 3 })
  assert.deepEqual(refused.messages, [{ type: 'error', code: 'unsupported_checkpoint' }])
})

test('legacy snapshot travels separately from new results and must match before inference', async () => {
  const { snapshot } = await boundary()
  const snapshotDigest = createHash('sha256').update(JSON.stringify(snapshot)).digest('hex')
  const header = { ...start(), checkpointVersion: 2, snapshotDigest, toolResults: [receipt('read-1', 'checked')] }
  const result = await processRun((message, send) => {
    if (message.snapshotFrame) send(snapshot)
    if (message.type === 'model') send({ ...done('Verified.'), id: message.id })
  }, header)
  assert.deepEqual(result.messages.map(message => message.type), ['checkpoint', 'model', 'final'])
  const changed = await processRun((message, send) => {
    if (message.snapshotFrame) send({ ...snapshot, sessionId: 'another session' })
  }, header)
  assert.deepEqual(changed.messages.at(-1), { type: 'error', code: 'invalid_snapshot' })
  assert.equal(changed.messages.length, 2)
})

test('NDJSON process completes one host completion and exits cleanly', async () => {
  const result = await processRun((message, send) => {
    if (message.type === 'model') send({ ...done('Process verified.'), id: message.id })
  })
  assert.equal(result.code, 0)
  assert.deepEqual(result.messages.map(message => message.type), ['model', 'final'])
  assert.equal(result.messages[1].content, 'Process verified.')
})

test('NDJSON cancellation interrupts an outstanding model request', async () => {
  const result = await processRun((message, send) => {
    if (message.type === 'model') send({ type: 'cancel' })
  })
  assert.equal(result.code, 1)
  assert.deepEqual(result.messages.map(message => message.type), ['model', 'error'])
  assert.equal(result.messages[1].code, 'canceled')
})

test('NDJSON rejects unknown model response correlation', async () => {
  const result = await processRun((message, send) => {
    if (message.type === 'model') send({ ...done('Wrong response.'), id: 'wrong' })
  })
  assert.equal(result.code, 1)
  assert.equal(result.messages.at(-1).code, 'unexpected_message')
})

test('partial tool calls from an output cutoff never cross the effect boundary', async () => {
  await assert.rejects(advance(start(), async () => ({ ...calls(call('partial')), content: 'Still working', finish_reason: 'length' })), { code: 'response_cut_short' })
})

test('tool boundary preserves useful assistant progress text', async () => {
  const result = await advance(start(), async () => ({ ...calls(call('read-progress')), content: 'Checking the failing assertion.' }))
  assert.equal(result.content, 'Checking the failing assertion.')
})


test('nonalphabetical host tool inventory preserves exact order and nested schemas', async () => {
  const base = { ...start(), tools: [...tools].reverse() }
  await advance(base, async request => {
    assert.deepEqual(request.tools, base.tools)
    return done('Ordered inventory verified.')
  })
})

test('a single summary keeps call identities and never repeats a provider request', async () => {
  const base = { ...start(), contextTokens: 8192, outputTokens: 1024 }
  let previous = await boundary(base)
  let summaries = 0
  for (let n = 0; n < 5; n++) {
    let asked = 0
    let compacted = 0
    const id = previous.toolCalls[0].id
    previous = await advance(restore(base, previous, [receipt(id, 'complete '.repeat(1800))]), async request => {
      if (request.purpose === 'compaction') {
        compacted++
        summaries++
        const seen = request.messages.flatMap(row => row.tool_calls ?? []).map(call => call.id)
        assert.ok(seen.length)
        assert.deepEqual(request.messages.filter(row => row.role === 'tool').map(row => row.tool_call_id), seen)
        return done('Read and recorded.')
      }
      asked++
      return calls(call('later-' + n))
    })
    assert.equal(asked, 1)
    assert.ok(compacted <= 1)
    assert.equal(previous.snapshot.pending.log.run.checkpoint.engine, 'theseus')
  }
  assert.ok(summaries > 1)
})

test('old pending batches without an engine checkpoint never repeat the request', async () => {
  const base = start()
  const first = await boundary(base)
  delete first.snapshot.pending.log.run
  let turns = 0
  const next = await advance(restore({ ...base, checkpointVersion: 2 }, first, [receipt('read-1', 'saved')]), async request => {
    turns++
    assert.deepEqual(request.messages.filter(row => row.role === 'tool').map(row => row.content), ['saved'])
    return calls(call('next'))
  })
  assert.equal(turns, 1)
  assert.equal(next.snapshot.pending.log.run.checkpoint.engine, 'theseus')
  const invalid = structuredClone(first)
  invalid.snapshot.pending.log.run = next.snapshot.pending.log.run
  await assert.rejects(advance(restore(base, invalid, [receipt('read-1', 'saved')]), async () => assert.fail()), { code: 'invalid_snapshot' })
})

test('a large result is stored once in the event segment and the pending handoff fits in a frame', async () => {
  const base = { ...start(), checkpointVersion: 2, contextTokens: 2400000, outputTokens: 1024 }
  const first = await boundary(base)
  const transcript = []
  const value = 'x'.repeat(6 * 1024 * 1024)
  const step = restoreDelta(base, first, transcript, [receipt('read-1', value)])
  const second = await advance(step, async () => calls(call('read-2')))
  assert.ok(Buffer.byteLength(JSON.stringify(second)) < 16 * 1024 * 1024)
  assert.equal(second.snapshot.pending.log.run.checkpoint.engine, 'theseus')
  const next = restoreDelta(base, second, transcript, [receipt('read-2', 'verified')])
  const last = await advance(next, async request => {
    assert.deepEqual(request.messages.filter(item => item.role === 'tool').map(item => item.content.length), [value.length, 8])
    return done('All read.')
  })
  assert.equal(last.type, 'final')
})
