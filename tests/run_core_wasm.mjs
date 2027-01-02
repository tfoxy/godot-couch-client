// Replay the shared core's JSON contract through the browser binding under Node.
import assert from 'node:assert/strict'
import { readFileSync, readdirSync } from 'node:fs'
import { loadCore } from '../web/core/index.ts'
import { live_sessions } from '../web/core/pkg/couch_client_core_wasm.js'
import initValidator, { call as validateGuest } from '../web/core/pkg/guest_validator.js'

await initValidator({ module_or_path: readFileSync(new URL('../web/core/pkg/guest_validator_bg.wasm', import.meta.url)) })

const vectors = new URL('../docs/vectors/', import.meta.url)
const wasmBytes = readFileSync(new URL('../web/core/pkg/couch_client_core_wasm_bg.wasm', import.meta.url))
const loading = loadCore(wasmBytes)
assert.equal(loadCore(), loading, 'concurrent callers share initialization')
const core = await loading
assert.equal(await loadCore(), core, 'subsequent callers share the loaded core')

let passed = 0
let failed = 0
let skipped = 0

function runCase(name, run) {
  try {
    run()
    passed++
    console.log(`PASS  ${name}`)
  } catch (error) {
    failed++
    console.error(`FAIL  ${name}:`, error)
  }
}

// JSON numeric equality treats negative zero and zero as equal.
function parseJson(text) {
  return JSON.parse(text, (_key, value) => value === 0 ? 0 : value)
}

function readVectors(path) {
  const cases = Object.entries(parseJson(readFileSync(new URL(path, vectors), 'utf8')))
  assert.ok(cases.length > 0, `empty suite: ${path}`)
  return cases
}

function replayCase(calls) {
  assert.ok(calls.length > 0, 'empty case')
  const session = core.createSession()
  try {
    for (const [index, step] of calls.entries()) {
      const input = JSON.stringify(step.input)
      assert.ok(step.target === 'free' || step.target === 'session', `unknown target: ${step.target}`)
      const response = step.target === 'free'
        ? (step.method.startsWith('guest_') ? validateGuest : core.call)(step.method, input)
        : session.call(step.method, input)
      assert.deepEqual(parseJson(response), step.expected, `call ${index + 1} ${step.method}`)
    }
  } finally {
    session.free()
  }
}

runCase('session lifecycle/1000 handles', () => {
  assert.equal(live_sessions(), 0)
  const sessions = []
  try {
    for (let i = 0; i < 1000; i++) {
      const session = core.createSession()
      sessions.push(session)
      assert.deepEqual(parseJson(session.call('footprint', '{}')), { ok: true, buffers: 0, retained: 0 })
    }
    assert.equal(live_sessions(), 1000)
    // Dropping the handle must also release an active metrics run.
    const start = sessions[0].call('metrics_start', '{"run":1,"t_us":0,"frame_basis":"presented"}')
    assert.deepEqual(parseJson(start), { ok: true })
    assert.deepEqual(parseJson(sessions[1].call('footprint', '{}')), { ok: true, buffers: 0, retained: 0 })
  } finally {
    for (const session of sessions) session.free()
  }
  assert.equal(live_sessions(), 0)
})

const coreFiles = readdirSync(new URL('core/', vectors)).filter(name => name.endsWith('.json')).sort()
assert.ok(coreFiles.length > 0, 'no core vectors')
for (const file of coreFiles) {
  const suite = file.slice(0, -'.json'.length)
  for (const [name, calls] of readVectors(`core/${file}`)) {
    runCase(`core/${suite}/${name}`, () => replayCase(calls))
  }
}

for (const suite of ['v1', 'players', 'refused-offer', 'other-page', 'secure', 'refusals', 'aspect', 'languages', 'profile', 'movement', 'gestures', 'predicted-drag', 'guest-module', 'guest-snapshot', 'guest-batch', 'pairing', 'pairing-offer', 'pairing-session']) {
  for (const [name, calls] of readVectors(`session/${suite}.json`)) {
    if (suite === 'pairing' && name.startsWith('native-')) {
      skipped++
      console.log(`SKIP  session/${suite}/${name} (native only)`)
      continue
    }
    runCase(`session/${suite}/${name}`, () => replayCase(calls))
  }
}

runCase('native pairing is unavailable in the browser core', () => {
  const cases = Object.fromEntries(readVectors('session/pairing.json'))
  for (const step of cases['native-certificate-and-wt-prefix']) {
    assert.deepEqual(parseJson(core.call(step.method, JSON.stringify(step.input))), { error: 'unknown_method' })
  }
  const session = core.createSession()
  try {
    for (const name of ['native-qr-worked-example', 'native-digits-pc-first-worked-example', 'native-returning']) {
      const step = cases[name][0]
      assert.deepEqual(parseJson(session.call(step.method, JSON.stringify(step.input))), { error: 'invalid_input' })
    }
  } finally {
    session.free()
  }
})

runCase('player list calls during a session', () => {
  const cases = Object.fromEntries(readVectors('session/players.json'))
  const calls = [...cases['return-by-player-id']]
  // Poll the snapshot through the free call while retaining the join handle.
  calls.splice(1, 0, cases['full-list'][0], cases['bad-json'][0])
  replayCase(calls)
})

function freeCall(method, input, ok) {
  return { target: 'free', method, input, expected: { ok } }
}

for (const [name, settings] of readVectors('settings.json')) {
  runCase(`format-2/${name}`, () => replayCase([
    freeCall('validate_settings', { format: 2, settings }, name === 'valid'),
  ]))
}
for (const [name, vector] of readVectors('settings-3.json')) {
  runCase(`format-3/${name}`, () => replayCase([
    freeCall('validate_settings', { format: 3, settings: vector.settings }, vector.validSettings),
    freeCall('validate_presets', { settings: vector.settings, presets: vector.presets }, vector.validPresets),
  ]))
}

runCase('vector session cleanup', () => assert.equal(live_sessions(), 0))
console.log(`Core wasm: ${passed} passed, ${failed} failed, ${skipped} skipped`)
if (failed !== 0) process.exitCode = 1
