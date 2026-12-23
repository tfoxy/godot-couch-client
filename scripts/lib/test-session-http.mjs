import assert from 'node:assert/strict'
import test from 'node:test'
import { checkGesture } from './session-http.mjs'

const actions = [{ kind: 'button', button: 'left', pressed: true }, { kind: 'button', button: 'left', pressed: false },
  { kind: 'key', key: 'KeyA', pressed: true }, { kind: 'key', key: 'KeyA', pressed: false }]
const sent = actions.map((action, i) => ({ type: 'input', viewGeneration: 1, requestId: i + 1, action }))
const ok = sent.map(({ requestId }) => ({ type: 'result', viewGeneration: 1, requestId, outcome: 'ok' }))
const replace = (list, index, change) => list.map((item, i) => i === index ? { ...item, ...change } : item)

test('accepts a gesture whose every edge the host accepted', () => checkGesture(sent, ok))
for (const [name, a, b] of [
  ['a refused release', sent, replace(ok, 1, { outcome: 'refused' })],
  ['a missing result', sent, ok.slice(0, 3)],
  ['a result for another request', sent, replace(ok, 1, { requestId: 9 })],
  ['a result for another view', sent, replace(ok, 1, { viewGeneration: 2 })],
  ['another button released', replace(sent, 1, { action: { ...actions[1], button: 'right' } }), ok],
  ['a second press', replace(sent, 3, { action: actions[2] }), ok],
  ['access lost', sent, [...ok, { type: 'access', viewGeneration: 1, allowed: false }]],
]) test('rejects ' + name, () => assert.throws(() => checkGesture(a, b), assert.AssertionError))
