import { spawnSync } from 'node:child_process'
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { fileURLToPath } from 'node:url'
import { readFileSync } from 'node:fs'

const worker = fileURLToPath(new URL('../host.mjs', import.meta.url))
const details = { version: 1, runId: 'turn' }
const pending = [{ id: 'first', name: 'lookup', arguments: { number: 1 } }]
const start = { ...details, kind: 'start', input: '', instructions: 'Answer', tools: [{ name: 'lookup', description: 'Look up a number', schema: { type: 'object' } }] }
const results = [{ runId: details.runId, call: pending[0], outcome: { kind: 'value', value: { count: 2 } } }]
const command = { ...details, kind: 'results', revision: 2, results }
const answer = { ...details, kind: 'candidate', revision: 3, text: 'Two' }

function exchange(command, saved, reply, fails = false) {
  const input = [{ command, saved }, reply].filter(Boolean).map(row => JSON.stringify(row) + '\n').join('')
  const child = spawnSync(process.execPath, [worker], { input, encoding: 'utf8' })
  if (fails) {
    assert.notEqual(child.status, 0)
    assert.doesNotMatch(child.stdout, /"kind":"model"/)
    return
  }
  assert.equal(child.status, 0, child.stderr)
  return child.stdout.trim().split('\n').map(line => JSON.parse(line))
}

function begin() {
  const frames = exchange(start, null, { ...details, revision: 1, kind: 'calls', calls: pending })
  assert.deepEqual(frames.map(frame => frame.kind), ['started', 'model', 'calls', undefined])
  const { continuation } = frames[3]
  assert.equal(continuation.checkpoint.engine, 'theseus')
  assert.equal(continuation.checkpoint.runId, details.runId)
  return { ...details, status: 'waiting', revision: 2, input: start.input, instructions: start.instructions, tools: start.tools, pending, results: [], continuation }
}

test('the reviewed GitHub archive supplies the native engine', () => {
  const lock = JSON.parse(readFileSync(new URL('../package-lock.json', import.meta.url)))
  const pkg = JSON.parse(readFileSync(new URL('../node_modules/@acuo/theseus/package.json', import.meta.url)))
  const pin = lock.packages['node_modules/@acuo/theseus']
  assert.equal(pkg.name, '@acuo/theseus')
  assert.equal(pkg.version, pin.version)
  assert.equal(pkg.license, 'Apache-2.0')
  assert.equal(pin.resolved, 'https://github.com/Acuo-AI/theseus/releases/download/v' + pkg.version + '/acuo-theseus-' + pkg.version + '.tgz')
  assert.equal(pin.resolved, lock.packages[''].dependencies[pkg.name])
  assert.match(pin.integrity, /^sha512-/)
})

test('independent processes retain a verified checkpoint through approval and reject stale or modified work', () => {
  const saved = begin()
  assert.equal(exchange({ ...details, kind: 'suspend', revision: 2 }, saved)[0].kind, 'suspended')
  const paused = { ...saved, status: 'suspended', revision: 3 }
  assert.deepEqual(exchange({ ...details, kind: 'resume', revision: 3 }, paused)[0].pending, pending)
  const resumed = { ...saved, revision: 4 }
  const accepted = exchange({ ...command, revision: 4 }, resumed, { ...answer, revision: 5 })
  assert.deepEqual(accepted.map(event => event.kind), ['accepted', 'model', 'candidate'])
  assert.equal(accepted.at(-1).text, answer.text)
  exchange(command, resumed, answer, true)
  const altered = structuredClone(saved)
  altered.continuation.checkpoint.runId = 'different'
  exchange(command, altered, answer, true)
  assert.equal(exchange({ ...details, kind: 'cancel', revision: 2 }, saved)[0].kind, 'cancelled')
})

test('an older waiting or suspended host can continue without a second model request', () => {
  const saved = begin()
  delete saved.continuation
  const later = [{ ...pending[0], id: 'second' }]
  const next = exchange(command, saved, { ...details, kind: 'calls', revision: 3, calls: later })
  assert.deepEqual(next.slice(0, 3).map(event => event.kind), ['accepted', 'model', 'calls'])
  const suspended = { ...saved, pending: later, results, status: 'suspended', revision: 5 }
  assert.deepEqual(exchange({ ...details, kind: 'resume', revision: 5 }, suspended)[0].pending, later)
  const final = exchange({ ...command, revision: 6, results: [{ ...results[0], call: later[0] }] },
    { ...suspended, status: 'waiting', revision: 6 }, { ...answer, revision: 7 })
  assert.deepEqual(final.map(event => event.kind), ['accepted', 'model', 'candidate'])
})
