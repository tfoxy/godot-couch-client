import { nextTick } from 'vue'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { createRenderStreamClient, type RenderStreamClient, type ExtensionSession } from '@scenewire/render-stream-client'
import replay from '../../docs/vectors/session/replay.json'
import { SessionHost } from '../src/session-host'
import { loadProfile, SessionProfile } from '../src/session-profile'
import { pictureResolution } from '../src/picture-resolution'
import { play } from '../src/session'
import { WasmCoreAdapter } from '../src/wasm-core'
import type { GuestInput, Predictor } from '../src/predictor'
import { core, live_sessions } from './test-core'
import { IntersectionDouble } from './intersection-double'

vi.mock('@scenewire/render-stream-client', async importOriginal => ({
  ...await importOriginal<typeof import('@scenewire/render-stream-client')>(),
  createRenderStreamClient: vi.fn(),
}))

// Hold completions while exercising the real core, socket and input adapter.
// The standalone browser suite covers the installed worker and its watchdog.
class ControlledRunner {
  ready = true
  startup = vi.fn()
  submit = vi.fn((_inputs: readonly GuestInput[]) => {
    this.ready = false
    return true
  })
  dispose = vi.fn()
  constructor(readonly hooks: ConstructorParameters<typeof Predictor>[0]) { runner = this }
}
let runner: ControlledRunner
vi.mock('../src/predictor', () => ({ Predictor: class {
  constructor(hooks: ConstructorParameters<typeof Predictor>[0]) { return new ControlledRunner(hooks) }
} }))

const { objects, roots, frame, sequence, viewGeneration } = replay.fixture
const definition = JSON.stringify({
  schema: 1, gestures: { peek: true, drag: true, scroll: true },
  settings: [{ key: 'quality', label: 'Quality', type: 'bool', default: false, scope: 'host', applies: 'live' }],
  presets: [{ id: 'clear', label: 'Clear', values: { quality: true } }],
  actions: [{ id: 'ok', kind: 'confirm', label: 'Confirm' }], seats: [{ id: '01', label: 'Left' }],
})
const grant = { type: 'objects', frame, sequence, objects }
const offer = JSON.stringify({
  sessionVersion: 1, gameId: 'example', streamVersions: [24], autoSeat: true, hostLobby: false,
  layers: [
    { layer: 'C', fallback: 'Required', requires: ['stream'], features: [{ id: 'view', label: 'Live view' }] },
    { layer: 'B', schema: 1, bytes: definition.length, sha256: 'a'.repeat(64), fallback: 'Live view only',
      requires: ['profile', 'movement'], features: [{ id: 'controls', label: 'Controls' }] },
    { layer: 'A', abi: 1, bytes: 8, sha256: 'b'.repeat(64), fallback: 'Controls and movement',
      requires: ['prediction'], features: [{ id: 'prediction', label: 'Prediction' }] },
  ],
})

class Control {
  static OPEN = 1
  static current: Control
  readyState = Control.OPEN
  onopen!: () => void
  onclose!: () => void
  onmessage!: (event: { data: string }) => void
  sent: Record<string, unknown>[] = []
  constructor() { Control.current = this }
  send(raw: string) { this.sent.push(JSON.parse(raw)) }
  receive(record: object) { this.onmessage({ data: JSON.stringify({ viewGeneration, ...record }) }) }
  close() { this.readyState = 3 }
}

beforeEach(() => {
  vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout', 'performance'] })
  vi.stubGlobal('WebSocket', Control)
  vi.stubGlobal('requestAnimationFrame', () => 1)
  vi.spyOn(document, 'hasFocus').mockReturnValue(true)
  IntersectionDouble.install()
})
let cleanup: (() => void) | undefined
afterEach(() => {
  cleanup?.()
  cleanup = undefined
  vi.restoreAllMocks()
  vi.useRealTimers()
  vi.unstubAllGlobals()
  expect(live_sessions()).toBe(0)
})

function start(seatId?: string, layer: 'A' | 'B' | 'missing' = 'B', dragContinuity = false,
  { data = definition, minor, early, streamIdentity = false, replacing = false }:
    { data?: string; minor?: number; early?: object; streamIdentity?: boolean; replacing?: boolean } = {}) {
  const session = core.createSession()
  const host = new SessionHost('https://host.example')
  const installed = ['stream', 'profile', 'movement']
  if (layer !== 'B') installed.push('prediction')
  const advertised = { ...JSON.parse(offer), minor }
  if (dragContinuity) {
    installed.push('dragContinuity')
    advertised.layers[1].features.push({ id: 'dragContinuity', label: 'Continuous drag' })
  }
  if (streamIdentity) {
    installed.push('streamIdentity')
    advertised.layers[1].features.push({ id: 'streamIdentity', label: 'Extra controls on a shared screen' })
  }
  const negotiated = JSON.parse(session.call('session_start', JSON.stringify({ offer: JSON.stringify(advertised), installed })))
  expect(negotiated.selected).toBe(layer === 'B' ? 'B' : 'A')
  const profile = new SessionProfile(core, viewGeneration, data, negotiated.dragContinuity, negotiated.minor)
  const shown = { frame, sequence }
  const movement = profile.receiver
  vi.spyOn(movement, 'movementPicture').mockReturnValue(shown)
  vi.spyOn(movement, 'movementRoots').mockImplementation(ids => roots.filter(r => ids.includes(r.instanceId)))
  vi.spyOn(movement, 'movementPoses').mockImplementation(ids => roots.flatMap((r, i) =>
    ids.includes(r.instanceId) ? [{ ...r, pose: objects[i].pose as [number, number, number, number, number, number] }] : []))
  vi.spyOn(movement, 'movementEvidence').mockImplementation((prior, next, recent) => ({
    picture: movement.movementPicture(), priorPoses: movement.movementPoses(prior), nextRoots: movement.movementRoots(next),
    recentRoots: movement.movementRoots(recent), recentPoses: movement.movementPoses(recent),
  }))
  const apply = vi.spyOn(movement, 'movementApply').mockReturnValue(true)
  const clear = vi.spyOn(movement, 'movementClear')
  const pick = vi.spyOn(movement, 'movementPick').mockImplementation(([x, y]) => {
    // Invert the current displayed rotation and translation, then map
    // the local point through the original host pose.
    const drawn = apply.mock.lastCall?.[1].find(row => row.handle === 'b')?.drawn
    if (!drawn) return null
    const u = y - drawn[5], v = drawn[4] - x
    return { handle: 'b', local: [u, v], mapped: [80 - v, 20 + u], drawn: [x, y] }
  })
  const receiver = {
    connect: vi.fn(), dispose: vi.fn(), nextTapEcho: vi.fn(),
    cssToPresentation: (x: number, y: number) => ({ x, y }),
    stats: vi.fn(() => ({ deferredPayloads: 0 })),
  }
  vi.mocked(createRenderStreamClient).mockReturnValue(receiver as unknown as RenderStreamClient)
  const changed = vi.fn()
  const closed = vi.fn()
  const ready = vi.fn()
  const attempt = play(core, session, host, viewGeneration, 'top-center', vi.fn(), ready, closed, changed, undefined, negotiated.streamIdentity,
    false, false, replacing)
  cleanup = () => { attempt.leave(); session.free() }
  if (layer === 'A') profile.enablePrediction(Uint8Array.of(0, 97, 115, 109, 1, 0, 0, 0))
  if (layer === 'missing') attempt.disablePrediction()
  attempt.join('Alex', profile, seatId)
  const socket = Control.current
  socket.onopen()
  expect(socket.sent[0]).toMatchObject({ layer: layer === 'A' ? 'A' : 'B', name: 'Alex' })
  expect(socket.sent[0]!.minor).toBe(minor)
  socket.receive({ type: 'seat', seatId: 'one' })
  socket.receive({ type: 'access', allowed: true })
  socket.receive({ type: 'attempt', attemptId: 'first' })
  if (early) socket.receive(early)
  const resourceBase = '/render-stream/' + 'a'.repeat(32)
  socket.receive({ type: 'stream', presentationRevision: 7, descriptor: {
    protocol: 24, token: 'a'.repeat(64), resourceBase, url: resourceBase + '/ws', inputEcho: !streamIdentity, presentation: replay.fixture.presentation,
  } })
  const options = vi.mocked(createRenderStreamClient).mock.lastCall![0]
  expect(options.extensions).toEqual([movement])
  if (!streamIdentity) options.onPresentation!([1280, 720], 'view')
  const canvas = options.canvas
  canvas.setPointerCapture = vi.fn()
  canvas.hasPointerCapture = () => false
  function touch(type: string, x = 45, y = 30, pointerId = 7) {
    canvas.dispatchEvent(new PointerEvent(type, { pointerType: 'touch', isPrimary: pointerId === 7,
      button: 0, pointerId, clientX: x, clientY: y }))
  }
  function inputs() { return socket.sent.filter(m => m.type === 'input').map(m => m.action) }
  return { socket, changed, closed, touch, inputs, apply, clear, receiver, options, attempt, pick, profile, movement, ready }
}

it('receipts each drawn stream in one capture session with metrics and input echo off', async () => {
  const { socket, options, ready, receiver, attempt } = start(undefined, 'B', false, { streamIdentity: true })
  const receipts = () => socket.sent.filter(m => m.type === 'firstFrame')
  const stream = (id: string): ExtensionSession => ({
    sessionId: 'view', streamId: id, presentation: [1280, 720],
    itemMeta: { fields: ['instance_id', 'mouse_filter'], groups: [], metaKeys: [] },
    requestRedraw: vi.fn(), mouseFilter: vi.fn(), pickOrder: vi.fn(),
  })
  const first = 'a'.repeat(32)
  const second = 'b'.repeat(32)
  const extension = options.extensions![0]
  const draw = (seq: number) => options.pacingObserver?.onPresent?.({ seqs: [seq], newestSeq: seq, tMs: seq })
  expect(socket.sent[0]).toMatchObject({ layer: 'B', streamIdentity: true })
  extension.onSession!(stream(first))
  await Promise.resolve()
  expect(receipts()).toEqual([])
  expect(ready).not.toHaveBeenCalled()
  options.onPresentation!([1280, 720], 'view')
  draw(1)
  await Promise.resolve()
  expect(receipts()).toEqual([{ type: 'firstFrame', viewGeneration, attemptId: 'first', streamId: first }])
  draw(2)
  extension.onSession!(stream(second))
  options.pacingObserver?.onPresent?.({ seqs: [], newestSeq: 0, tMs: 1 })
  await Promise.resolve()
  expect(receipts()).toHaveLength(1)
  // Scenewire does not call onPresentation again for the same capture and size.
  draw(1)
  draw(2)
  extension.onSession!(stream('c'.repeat(32)))
  await Promise.resolve()
  expect(receipts()).toEqual([
    { type: 'firstFrame', viewGeneration, attemptId: 'first', streamId: first },
    { type: 'firstFrame', viewGeneration, attemptId: 'first', streamId: second },
  ])
  expect(ready).toHaveBeenCalledOnce()
  expect(receiver.nextTapEcho).not.toHaveBeenCalled()
  attempt.fallback()
  draw(1)
  await Promise.resolve()
  expect(receipts()).toHaveLength(2)
  expect(options.pacingObserver?.onPresent).toBeUndefined()
})

it('receipts the stream drawn when a held picture is replaced, not the first one', async () => {
  const { socket, options, ready, receiver } = start(undefined, 'B', false, { streamIdentity: true, replacing: true })
  const receipts = () => socket.sent.filter(m => m.type === 'firstFrame')
  const stream = (id: string): ExtensionSession => ({
    sessionId: 'view', streamId: id, presentation: [1280, 720],
    itemMeta: { fields: ['instance_id', 'mouse_filter'], groups: [], metaKeys: [] },
    requestRedraw: vi.fn(), mouseFilter: vi.fn(), pickOrder: vi.fn(),
  })
  const extension = options.extensions![0]
  const draw = (seqs: number[]) => options.pacingObserver!.onPresent!({ seqs, newestSeq: 1, tMs: 1 })
  receiver.stats.mockReturnValue({ deferredPayloads: 1 })
  extension.onSession!(stream('a'.repeat(32)))
  options.onPresentation!([1280, 720], 'view')
  draw([1])
  await Promise.resolve()
  extension.onSession!(stream('b'.repeat(32)))
  draw([2])
  await Promise.resolve()
  expect(receipts()).toEqual([])
  expect(ready).not.toHaveBeenCalled()
  receiver.stats.mockReturnValue({ deferredPayloads: 0 })
  draw([])
  await Promise.resolve()
  expect(receipts()).toEqual([{ type: 'firstFrame', viewGeneration, attemptId: 'first', streamId: 'b'.repeat(32) }])
  expect(ready).toHaveBeenCalledOnce()
})

it.each(['A'.repeat(32), ''])('closes on a drawn invalid stream ID (%j)', async streamId => {
  const { socket, options, ready, closed } = start(undefined, 'B', false, { streamIdentity: true })
  options.extensions![0].onSession!({
    sessionId: 'view', streamId, presentation: [1280, 720],
    itemMeta: { fields: ['instance_id', 'mouse_filter'], groups: [], metaKeys: [] },
    requestRedraw: vi.fn(), mouseFilter: vi.fn(), pickOrder: vi.fn(),
  })
  await Promise.resolve()
  expect(closed).not.toHaveBeenCalled()
  options.onPresentation!([1280, 720], 'view')
  options.pacingObserver?.onPresent?.({ seqs: [1], newestSeq: 1, tMs: 1 })
  await Promise.resolve()
  expect(socket.sent.filter(m => m.type === 'firstFrame')).toEqual([])
  expect(ready).not.toHaveBeenCalled()
  expect(closed).toHaveBeenCalledOnce()
})

it('uses the shared hold threshold, replays a drag without a new picture and releases only once', () => {
  const { socket, touch, inputs, apply, receiver, options } = start()
  socket.receive(grant)
  touch('pointerdown')
  vi.advanceTimersByTime(99)
  expect(apply.mock.calls.some(([, rows]) => rows.some(r => r.raised))).toBe(false)
  vi.advanceTimersByTime(1)
  expect(apply.mock.lastCall?.[1].find(row => row.handle === 'b')).toMatchObject({ raised: true, drawn: [0, 1, -1, 0, 80, 8] })
  touch('pointermove', 53)
  expect(inputs()).not.toContainEqual(expect.objectContaining({ pressed: true }))
  touch('pointermove', 54)
  touch('pointermove', 55)
  touch('pointermove', 56)
  touch('pointercancel')
  touch('lostpointercapture')
  touch('pointerup')
  const sampled = inputs()
  const startIndex = sampled.findIndex(value => (value as { pressed: boolean }).pressed)
  expect(startIndex).toBeGreaterThanOrEqual(0)
  expect(sampled.slice(startIndex).map(value => (value as { kind: string }).kind))
    .toEqual(['button', 'move', 'move', 'move', 'button'])
  expect(sampled.at(-1)).toMatchObject({ pressed: false })
  expect(socket.sent.filter(m => m.type === 'firstFrame')).toHaveLength(1)
  expect(receiver.nextTapEcho).not.toHaveBeenCalled()
  expect(options.pacingObserver?.onPresent).toBeUndefined()
  for (let requestId = sampled.length; requestId > 0; requestId--)
    socket.receive({ type: 'result', requestId, outcome: 'ok', hostFrame: frame })
})

it('cancels a held drag on settings open and excludes the game during an edit', async () => {
  const { socket, touch, inputs, changed } = start()
  socket.receive(grant)
  socket.receive({ type: 'choices', seats: ['01'], actions: ['ok'], revision: 1 })
  touch('pointerdown')
  touch('pointermove', 57)
  const click = (selector: string) => document.querySelector<HTMLButtonElement>(selector)!.click()
  click('[aria-label=Settings]')
  await nextTick()
  expect(inputs().at(-1)).toMatchObject({ pressed: false })
  const n = inputs().length
  touch('pointerdown')
  touch('pointerup')
  expect(inputs()).toHaveLength(n)
  click('[data-preset-id=clear]')
  await nextTick()
  expect(socket.sent.some(m => m.type === 'settings')).toBe(false)
  click('.confirm-primary')
  expect(socket.sent.at(-1)).toMatchObject({ type: 'settings', values: { quality: true } })
  click('[data-action-id=ok]')
  expect(inputs().at(-1)).toEqual({ kind: 'action', id: 'ok', revision: 1 })
  socket.receive({ type: 'result', requestId: inputs().length, outcome: 'ok', hostFrame: frame })
  vi.advanceTimersByTime(500)
  await nextTick()
  expect(document.querySelector<HTMLButtonElement>('[data-action-id=ok]')!.disabled).toBe(true)
  socket.receive({ type: 'choices', seats: ['01'], actions: [], revision: 2 })
  await nextTick()
  click('[data-seat-id="01"]')
  expect(inputs().at(-1)).toEqual({ kind: 'seat', id: '01', revision: 2 })
  expect(changed).not.toHaveBeenCalled()
  socket.receive({ type: 'result', requestId: inputs().length, outcome: 'ok', hostFrame: frame })
  expect(changed).toHaveBeenCalledExactlyOnceWith({ name: 'Alex', seatId: '01' })
})

const seated = JSON.stringify({
  ...JSON.parse(definition),
  settings: [
    { key: 'refresh_rate', label: 'Frame limit', type: 'range', min: 15, max: 60, step: 5, default: 60,
      scope: 'seat', applies: 'live' },
    { key: 'stream_freeze_spines', label: 'Freeze character animations', type: 'bool', default: false,
      scope: 'seat', applies: 'live' },
    { key: 'outlines', label: 'Outlines', type: 'bool', default: false, group: 'readability' },
    { key: 'contrast', label: 'Contrast', type: 'bool', default: false, group: 'display' },
    { key: 'shared', label: 'Shared', type: 'bool', default: false, scope: 'host', applies: 'live' },
    { key: 'native_flag', label: 'Native only', type: 'bool', default: false, scope: 'seat', applies: 'live',
      platforms: ['native'] },
  ],
  presets: [
    { id: 'saver', label: 'Saver', values: { refresh_rate: 30, stream_freeze_spines: true } },
    { id: 'mixed', label: 'Mixed', values: { refresh_rate: 45, shared: true } },
  ],
})

async function openSeatPanel() {
  const run = start(undefined, 'B', false, { data: seated, minor: 1 })
  const element = <T extends HTMLElement = HTMLButtonElement>(selector: string) => document.querySelector<T>(selector)!
  element('[aria-label=Settings]').click()
  await nextTick()
  const toggle = (key: string) => element(`[data-setting-key="${key}"] [role="switch"]`)
  return {
    ...run, element, toggle,
    on: (key: string) => toggle(key).getAttribute('aria-checked'),
    rate: () => element('[data-setting-key="refresh_rate"] .range-control output').textContent,
    asked: () => element('[role="alertdialog"]'),
    records: () => run.socket.sent.filter(m => m.type === 'settings').map(m => m.values),
    async answer(values: Record<string, unknown>) {
      run.socket.receive({ type: 'settings', values })
      await nextTick()
    },
  }
}

it('sends a seat edit as one record without asking, and shows the value the host returns', async () => {
  const panel = await openSeatPanel()
  const { element, toggle, on, rate, asked, records, answer } = panel
  expect([...document.querySelectorAll('.setting-group h3')].map(heading => heading.textContent))
    .toEqual(['Performance', 'Display', 'Readability', 'Controls', 'Sound'])
  expect(element('[data-setting-key="stream_freeze_spines"] .kind-mark')).toBeNull()
  toggle('stream_freeze_spines').focus()
  await nextTick()
  expect(element('.panel-help').textContent).toMatch(/^\s*This seat/)
  toggle('stream_freeze_spines').click()
  await nextTick()
  expect(asked()).toBeNull()
  expect(records()).toEqual([{ stream_freeze_spines: true }])
  const slider = element<HTMLInputElement>('input[type="range"]')
  for (const key of ['Home', 'Enter'])
    slider.dispatchEvent(new KeyboardEvent('keydown', { key, bubbles: true, cancelable: true }))
  await nextTick()
  expect(asked()).toBeNull()
  expect(records().slice(1)).toEqual([{ refresh_rate: 15 }])
  toggle('outlines').click()
  await nextTick()
  // The host answers with its own values: they win for the seat, and a setting of this device keeps its own.
  await answer({ refresh_rate: 25, stream_freeze_spines: false, outlines: false })
  expect([rate(), on('stream_freeze_spines'), on('outlines')]).toEqual(['25', 'false', 'true'])
  expect(records()).toHaveLength(2)
})

it('takes a host reply that also names a setting of the native client only', async () => {
  const { toggle, on, records, answer } = await openSeatPanel()
  toggle('stream_freeze_spines').click()
  toggle('outlines').click()
  await nextTick()
  expect([on('stream_freeze_spines'), records().length]).toEqual(['true', 1])
  await answer({ stream_freeze_spines: false, native_flag: true, outlines: false })
  expect([on('stream_freeze_spines'), on('outlines')]).toEqual(['false', 'true'])
  expect(toggle('native_flag')).toBeNull()
  expect(records()).toHaveLength(1)
})

it('still asks about a preset that also changes all seats', async () => {
  const { element, asked, records, rate, on } = await openSeatPanel()
  element('[data-preset-id="saver"]').click()
  await nextTick()
  expect(asked()).toBeNull()
  expect(records()).toEqual([{ refresh_rate: 30, stream_freeze_spines: true }])
  element('[data-preset-id="mixed"]').click()
  await nextTick()
  expect([...asked().querySelectorAll('li')].map(line => line.textContent)).toEqual(['Shared: Off → On'])
  expect(records()).toHaveLength(1)
  element('.confirm-primary').click()
  await nextTick()
  expect(records().slice(1)).toEqual([{ refresh_rate: 45, shared: true }])
  expect([rate(), on('shared')]).toEqual(['45', 'true'])
})

it('refuses a seat edit and a seat preset after access is lost', async () => {
  const { socket, profile, element, toggle, on, records } = await openSeatPanel()
  socket.receive({ type: 'access', allowed: false })
  await nextTick()
  expect([toggle('stream_freeze_spines'), element('[data-preset-id="saver"]')].map(button => button.disabled))
    .toEqual([true, true])
  expect(toggle('outlines').disabled).toBe(false)
  toggle('stream_freeze_spines').click()
  element('[data-preset-id="saver"]').click()
  await nextTick()
  expect([on('stream_freeze_spines'), records()]).toEqual(['false', []])
  const api = new WasmCoreAdapter(core, profile.definition, {}, undefined, undefined,
    { hostAccess: () => false, inputEcho: false, profile: profile.session })
  const refused = { ok: false, error: expect.stringContaining('view-only') }
  expect(api.change_settings({ stream_freeze_spines: true })).toEqual(refused)
  expect(api.apply_preset('saver')).toEqual(refused)
  api.dispose()
})

it('restores the host on a rejected replacement and downgrades without reconnecting', async () => {
  const { socket, apply, clear, attempt, receiver } = start()
  apply.mockReturnValueOnce(false)
  socket.receive(grant)
  expect(clear).toHaveBeenCalled()
  attempt.fallback()
  attempt.fallback()
  socket.receive({ ...grant, sequence: 2 })
  expect(socket.sent.filter(m => m.type === 'fallback')).toHaveLength(1)
  expect(receiver.dispose).not.toHaveBeenCalled()
  document.querySelector<HTMLButtonElement>('[aria-label=Settings]')!.click()
  await nextTick()
  expect(document.querySelector('.session-controls')).toBeNull()
  expect(document.querySelector('[data-setting-key=refresh_rate]')).not.toBeNull()
})

it('expires a held drag at 500 ms and keeps a late release from becoming a C click', () => {
  const { socket, touch, inputs } = start()
  socket.receive(grant)
  touch('pointerdown')
  touch('pointermove', 54)
  vi.advanceTimersByTime(499)
  expect(inputs()).not.toContainEqual(expect.objectContaining({ pressed: false }))
  vi.advanceTimersByTime(1)
  expect(inputs().at(-1)).toMatchObject({ pressed: false })
  const released = inputs().length
  touch('pointerup')
  window.dispatchEvent(new Event('resize'))
  expect(inputs()).toHaveLength(released)
})

it('keeps a held drag while each record comes after its picture has been replaced', () => {
  const { socket, touch, inputs, movement } = start()
  socket.receive(grant)
  touch('pointerdown')
  touch('pointermove', 54)
  const released = () => inputs().filter(action => (action as { pressed?: boolean }).pressed === false)
  for (let late = 1; late <= 4; late++) {
    vi.advanceTimersByTime(300)
    vi.mocked(movement.movementPicture).mockReturnValue({ frame: frame + late, sequence: sequence + late })
    socket.receive({ ...grant, frame: frame + late - 1, sequence: sequence + late })
    expect(released()).toEqual([])
  }
  vi.advanceTimersByTime(500)
  expect(released()).toHaveLength(1)
})

it('keeps 60 identical records and applied pictures on the small calls, including early timers', () => {
  const { socket, profile, movement, apply } = start()
  const calls = vi.spyOn(profile.session, 'require')
  socket.receive(grant)
  calls.mockClear()
  const count = (method: string) => calls.mock.calls.filter(([name]) => name === method).length
  for (let n = 1; n <= 60; n++) {
    vi.advanceTimersByTime(17)
    const shown = { frame: frame + n, sequence: sequence + n }
    if (n === 20) socket.receive({ type: 'choices', seats: ['01'], actions: [], revision: 1 })
    socket.receive({ ...grant, ...shown }) // waits for the picture
    vi.mocked(movement.movementPicture).mockReturnValue(shown)
    movement['applied'](shown)
  }
  expect(count('profile_same')).toBe(60)
  expect(count('profile_route')).toBe(1) // the choices alone, which leave the record remembered
  expect(count('gesture_sync')).toBe(2) // the initial deadline and its early rearm
  expect(count('gesture_same')).toBe(120)
  expect(apply).toHaveBeenCalledTimes(1)
  calls.mockClear()
  socket.receive({ ...grant, frame: frame + 60, sequence: sequence + 60 })
  socket.receive({ ...grant, frame: frame + 59, sequence: sequence + 61 })
  expect(count('profile_same')).toBe(2)
  expect(count('profile_route')).toBe(0)
  expect(count('gesture_same')).toBe(0)
  expect(count('gesture_sync')).toBe(0)
  vi.advanceTimersByTime(499)
  expect(profile['activeIds']).toEqual(roots.map(row => row.instanceId))
  vi.advanceTimersByTime(1)
  expect(profile['activeIds']).toEqual([])
})

it('resolves a queued same record in full when the next picture moves a card', () => {
  const { socket, profile, movement } = start()
  const calls = vi.spyOn(profile.session, 'require')
  socket.receive(grant)
  vi.advanceTimersByTime(300)
  const shown = { frame: frame + 1, sequence: sequence + 1 }
  socket.receive({ ...grant, ...shown })
  expect(profile['pendingIds']).toEqual(roots.map(row => row.instanceId))
  vi.mocked(movement.movementPoses).mockImplementation(ids => roots.flatMap((r, i) =>
    ids.includes(r.instanceId) ? [{ ...r, pose: [objects[i].pose[0], objects[i].pose[1], objects[i].pose[2],
      objects[i].pose[3], objects[i].pose[4] + 1, objects[i].pose[5]] }] : []))
  vi.mocked(movement.movementPicture).mockReturnValue(shown)
  calls.mockClear()
  vi.mocked(movement.movementEvidence).mockClear()
  vi.mocked(movement.movementPoses).mockClear()
  movement['applied'](shown)
  expect(movement.movementEvidence).toHaveBeenCalledTimes(1)
  expect(vi.mocked(movement.movementPoses).mock.calls.filter(([ids]) => ids.length)).toHaveLength(1)
  expect(calls.mock.calls.find(([name]) => name === 'gesture_sync')?.[1]).toMatchObject({ nextRoots: roots })
  expect(profile['pendingIds']).toEqual([])
  vi.advanceTimersByTime(200)
  expect(profile['activeIds']).toEqual(roots.map(row => row.instanceId)) // past the old deadline
  vi.advanceTimersByTime(300)
  expect(profile['activeIds']).toEqual([])
})

it('takes full paths for changed records, changed root identity, pointer events and cancel', () => {
  const { socket, profile, movement, touch } = start()
  const calls = vi.spyOn(profile.session, 'require')
  const count = (method: string) => calls.mock.calls.filter(([name]) => name === method).length
  socket.receive(grant)
  const changed = [{ ...objects[0], pose: [1, 0, 0, 1, 21, 30] }, objects[1]]
  const added = { ...objects[0], handle: 'c', instanceId: 'extra' }
  const extraRoot = { instanceId: added.instanceId, root: 'rc', itemGeneration: 1 }
  vi.mocked(movement.movementRoots).mockImplementation(ids => [...roots, extraRoot].filter(r => ids.includes(r.instanceId)))
  vi.mocked(movement.movementPoses).mockImplementation(ids => [...roots, extraRoot].flatMap((r, i) =>
    ids.includes(r.instanceId) ? [{ ...r, pose: [...(changed[i] ?? added).pose] as [number, number, number, number, number, number] }] : []))
  for (const [n, cards] of [[1, changed], [2, [...changed, added]], [3, changed]] as const) {
    calls.mockClear()
    socket.receive({ ...grant, sequence: sequence + n, objects: cards })
    expect(count('profile_route')).toBe(1)
    expect(count('gesture_sync')).toBe(1)
  }
  calls.mockClear()
  touch('pointerdown')
  expect(count('gesture_sync')).toBe(1)
  expect(count('gesture_event')).toBeGreaterThan(0)
  socket.receive({ ...grant, sequence: sequence + 4, objects: changed })
  expect(count('profile_route')).toBe(1)
  profile.cancel('invalidated')
  calls.mockClear()
  socket.receive({ ...grant, sequence: sequence + 5, objects: changed })
  expect(count('profile_route')).toBe(1)
  // A released alias must not disable idle refreshes for the rest of the view.
  calls.mockClear()
  const idle = { frame: frame + 1, sequence: sequence + 1 }
  socket.receive({ ...grant, frame: idle.frame, sequence: sequence + 6, objects: changed })
  vi.mocked(movement.movementPicture).mockReturnValue(idle)
  movement['applied'](idle)
  expect(count('profile_same')).toBe(1)
  expect(count('gesture_same')).toBe(2)
  expect(count('profile_route')).toBe(0)
  expect(count('gesture_sync')).toBe(0)
  vi.mocked(movement.movementRoots).mockImplementation(ids => roots
    .filter(r => ids.includes(r.instanceId)).map(r => ({ ...r, itemGeneration: r.itemGeneration + 1 })))
  vi.mocked(movement.movementPoses).mockImplementation(ids => roots.flatMap((r, i) =>
    ids.includes(r.instanceId) ? [{ ...r, itemGeneration: r.itemGeneration + 1,
      pose: changed[i]!.pose as [number, number, number, number, number, number] }] : []))
  const shown = { frame: frame + 2, sequence: sequence + 2 }
  vi.mocked(movement.movementPicture).mockReturnValue(shown)
  calls.mockClear()
  movement['applied'](shown)
  expect(count('gesture_sync')).toBe(1)
  expect(profile['activeIds']).toEqual([])
})

it('only compares unique literal top-level JSON counters within the UTF-8 record limit', () => {
  const { profile } = start(undefined, 'B', false, { minor: 1 })
  const calls = vi.spyOn(profile.session, 'require')
  const raw = JSON.stringify({ ...grant, viewGeneration, sequence: 10, future: { frame: 1, sequence: 1, text: '' } })
  const length = new TextEncoder().encode(raw).length
  const pad = 'é'.repeat(Math.floor((32768 - length) / 2)) + 'x'.repeat((32768 - length) % 2)
  const exact = raw.replace('"text":""', `"text":"${pad}"`)
  expect(new TextEncoder().encode(exact)).toHaveLength(32768)
  expect(profile.route(exact)).toBe(true)
  calls.mockClear()
  expect(profile.route(exact.replace('"sequence":10', '"sequence":11'))).toBe(true)
  expect(calls.mock.calls.some(([name]) => name === 'profile_same')).toBe(true)
  expect(calls.mock.calls.some(([name]) => name === 'profile_route')).toBe(false)
  calls.mockClear()
  expect(profile.route(exact.replace('"sequence":10', '"sequence":100'))).toBe(false)
  expect(calls.mock.calls.some(([name]) => name === 'profile_route')).toBe(true)
  expect(calls.mock.calls.some(([name]) => name === 'profile_same')).toBe(false)
  // The leading zero and nested-counter changes fit the byte limit. Only the
  // strict top-level integer comparison should send them through the full path.
  expect(profile.route(raw.replace('"sequence":10', '"sequence":12'))).toBe(true)
  calls.mockClear()
  expect(profile.route(raw.replace('"sequence":10', '"sequence":013'))).toBe(false)
  expect(calls.mock.calls.some(([name]) => name === 'profile_same')).toBe(false)
  expect(calls.mock.calls.some(([name]) => name === 'profile_route')).toBe(true)
  expect(profile.route(raw.replace('"sequence":10', '"sequence":13'))).toBe(true)
  calls.mockClear()
  const nestedChanged = raw.replace('"frame":1,', '"frame":2,').replace('"sequence":10', '"sequence":14')
  expect(profile.route(nestedChanged)).toBe(true)
  expect(calls.mock.calls.some(([name]) => name === 'profile_same')).toBe(false)
  expect(calls.mock.calls.some(([name]) => name === 'profile_route')).toBe(true)
  calls.mockClear()
  expect(profile.route(nestedChanged.slice(0, -1) + ',"sequence":15}')).toBe(false)
  expect(calls.mock.calls.some(([name]) => name === 'profile_same')).toBe(false)
  expect(calls.mock.calls.some(([name]) => name === 'profile_route')).toBe(true)
})

it('drops access-revoked snapshots and sends no duplicate release after host cancellation', () => {
  const { socket, touch, inputs, apply } = start()
  socket.receive(grant)
  touch('pointerdown')
  touch('pointermove', 54)
  const sent = inputs().length
  socket.receive({ type: 'access', allowed: false })
  socket.receive({ ...grant, sequence: 2 })
  apply.mockClear()
  socket.receive({ type: 'access', allowed: true })
  touch('pointerup')
  vi.advanceTimersByTime(501)
  expect(inputs()).toHaveLength(sent)
  expect(apply).not.toHaveBeenCalled()
})

it('releases on resize and ignores a repeated lost capture notification', () => {
  const { socket, touch, inputs } = start()
  socket.receive(grant)
  touch('pointerdown')
  touch('pointermove', 54)
  window.dispatchEvent(new Event('resize'))
  touch('lostpointercapture')
  touch('pointerup')
  expect(inputs().filter(value => (value as { kind: string }).kind === 'button'))
    .toEqual([expect.objectContaining({ pressed: true }), expect.objectContaining({ pressed: false })])
})

it('rejects malformed optional data and can still join the base view with no profile handle', async () => {
  const host = new SessionHost('https://host.example')
  const session = core.createSession()
  const negotiated = JSON.parse(session.call('session_start', JSON.stringify({ offer, installed: ['stream', 'profile', 'movement'] })))
  const attempt = play(core, session, host, viewGeneration, 'top-right', vi.fn(), vi.fn(), vi.fn())
  cleanup = () => { attempt.leave(); session.free() }
  const data = new TextEncoder().encode(JSON.stringify({ ...JSON.parse(definition), actions: [{ id: 'bad', kind: 'script' }] }))
  const read = vi.spyOn(host, 'artifact').mockResolvedValue(data)
  const signal = new AbortController().signal
  await expect(loadProfile(core, host, viewGeneration, negotiated.available[1], signal)).rejects.toThrow('profile_start')
  expect(read).toHaveBeenCalledExactlyOnceWith('profile', negotiated.available[1], signal, undefined)
  attempt.fallback()
  attempt.join('Alex')
  const socket = Control.current
  socket.onopen()
  expect(socket.sent).toHaveLength(1)
  expect(socket.sent[0]).toMatchObject({ type: 'join', name: 'Alex', layer: 'C' })
})

it.each([1, undefined])('reads a seat setting only with the negotiated minor %s', async minor => {
  const host = new SessionHost('https://host.example')
  const session = core.createSession()
  cleanup = () => session.free()
  const negotiated = JSON.parse(session.call('session_start', JSON.stringify({
    offer: JSON.stringify({ ...JSON.parse(offer), minor }), installed: ['stream', 'profile', 'movement'],
  })))
  expect(negotiated.minor).toBe(minor)
  const data = new TextEncoder().encode(JSON.stringify({ ...JSON.parse(definition), presets: [], settings: [
    { key: 'outlines', label: 'Outlines', type: 'bool', default: false, scope: 'seat', group: 'readability' },
  ] }))
  const read = vi.spyOn(host, 'artifact').mockResolvedValue(data)
  const signal = new AbortController().signal
  const loaded = loadProfile(core, host, viewGeneration, negotiated.available[1], signal, false, negotiated.minor)
  if (minor === undefined) await expect(loaded).rejects.toThrow('profile_start')
  else {
    const profile = await loaded
    expect(profile.definition.settings).toMatchObject([{ key: 'outlines', scope: 'seat', group: 'readability' }])
    profile.dispose()
  }
  expect(read).toHaveBeenCalledExactlyOnceWith('profile', negotiated.available[1], signal, minor)
})

it('does not use a profile returned after its view has been cancelled', async () => {
  const host = new SessionHost('https://host.example')
  const signal = new AbortController()
  vi.spyOn(host, 'artifact').mockImplementation(async () => {
    signal.abort()
    return new TextEncoder().encode(definition)
  })
  await expect(loadProfile(core, host, viewGeneration, { bytes: 123, sha256: 'b'.repeat(64) }, signal.signal))
    .rejects.toMatchObject({ name: 'AbortError' })
})

it('preserves the accepted seat, player and picture resolution when reconnecting without falling back to C', () => {
  const { socket, closed } = start('01')
  expect(socket.sent[0]).toMatchObject({ type: 'join', layer: 'B', name: 'Alex', seatId: '01' })
  socket.onclose()
  expect(closed).toHaveBeenCalledExactlyOnceWith('disconnected', '', { name: 'Alex', seatId: '01' })
  expect(socket.sent.some(m => m.type === 'fallback')).toBe(false)
  cleanup!()
  pictureResolution.value = 0.5
  const replacement = start('01', 'B', false, { replacing: true })
  pictureResolution.value = 1
  expect(replacement.options.backingScale).toBe(0.5)
})

it('retries the exact seat when the connection drops before a seat result, even after access revocation', async () => {
  const { socket, closed, changed, inputs } = start()
  socket.receive({ type: 'choices', seats: ['01'], actions: [], revision: 1 })
  document.querySelector<HTMLButtonElement>('[aria-label=Settings]')!.click()
  await nextTick()
  document.querySelector<HTMLButtonElement>('[data-seat-id="01"]')!.click()
  expect(inputs().at(-1)).toMatchObject({ kind: 'seat', id: '01' })
  socket.receive({ type: 'access', allowed: false })
  socket.onclose()
  expect(closed).toHaveBeenCalledExactlyOnceWith('disconnected', '', { name: 'Alex', seatId: '01' })
  expect(changed).not.toHaveBeenCalled()
  expect(socket.sent.some(m => m.type === 'fallback')).toBe(false)
})

it('ends a refused seat switch without trying another seat', () => {
  const { socket, profile, closed, changed } = start()
  socket.receive({ type: 'choices', seats: ['01'], actions: [], revision: 1 })
  profile.select('seat', '01')
  socket.receive({ type: 'result', requestId: 1, outcome: 'refused', hostFrame: frame })
  expect(closed).toHaveBeenCalledExactlyOnceWith('disconnected', 'The selected seat is unavailable. Choose a player.', undefined)
  expect(changed).not.toHaveBeenCalled()
})

it('never substitutes automatic assignment when an explicitly chosen seat loses B support', () => {
  const { socket, attempt, closed } = start('01')
  attempt.fallback()
  expect(closed).toHaveBeenCalledExactlyOnceWith('disconnected', 'The selected seat is unavailable. Choose a player.', undefined)
  expect(socket.sent.filter(m => m.type === 'join' || m.type === 'fallback')).toEqual([
    expect.objectContaining({ type: 'join', seatId: '01', layer: 'B' }),
  ])
})

it('ignores a secondary cancellation while the first touch continues dragging', () => {
  const { socket, touch, inputs } = start()
  socket.receive(grant)
  touch('pointerdown')
  touch('pointermove', 54)
  touch('pointerdown', 43, 25, 8)
  touch('pointercancel', 43, 25, 8)
  touch('lostpointercapture', 43, 25, 8)
  touch('pointermove', 56)
  expect(inputs().at(-1)).toMatchObject({ kind: 'move' })
  expect(inputs()).not.toContainEqual(expect.objectContaining({ pressed: false }))
  touch('pointerup', 56)
  expect(inputs().filter(a => (a as { pressed?: boolean }).pressed === false)).toHaveLength(1)
})

it('still cancels a scroll when its second captured contact is lost', () => {
  const { socket, touch, inputs, clear } = start()
  socket.receive(grant)
  touch('pointerdown')
  touch('pointerdown', 43, 25, 8)
  touch('pointercancel', 43, 25, 8)
  touch('pointermove', 45, 109)
  touch('pointerup')
  expect(clear).toHaveBeenCalled()
  expect(inputs()).toHaveLength(0)
})

it('does not forward a new press on a target mapped beyond the host edge', () => {
  const { socket, touch, inputs, pick } = start()
  socket.receive(grant)
  pick.mockReturnValueOnce({
    handle: 'b', local: [0, 0], mapped: [45, 720], drawn: [45, 708],
  })
  touch('pointerdown', 45, 708)
  touch('pointerup', 45, 708)
  expect(inputs()).toHaveLength(0)
})

it.each(['pointermove', 'pointerup'])('balances at the last valid host point on an out-of-range %s', type => {
  const { socket, touch, inputs } = start()
  socket.receive(grant)
  touch('pointerdown')
  touch('pointermove', 54)
  // The raised pose moves the target up 12. A captured y of 708 maps
  // to 720, exactly outside this 1280 by 720 presentation.
  touch(type, 54, 708)
  touch('pointercancel')
  touch('pointerup')
  expect(inputs().filter(a => (a as { pressed?: boolean }).pressed === false))
    .toEqual([{ kind: 'button', button: 'left', pressed: false, x: 54, y: 30 }])
  expect(inputs().every(a => (a as { y: number }).y < 720)).toBe(true)
})

it('keeps a predicted touch drag when its drawn hit maps beyond the host edge', () => {
  const { socket, touch, inputs, profile } = start(undefined, 'A', false, { minor: 1 })
  socket.receive(grant)
  touch('pointerdown')
  touch('pointermove', 54)
  profile.predictionFrame()
  const binding = runner.hooks.current()!.bindings.find(b => b.instanceId === objects[1].instanceId)!
  runner.hooks.apply({ ok: true, redraw: false, commands: [{ handle: binding.handle, generation: binding.generation,
    ops: 3, palette: 0, pose: [0, 1, -1, 0, 150, 20] }] })
  touch('pointermove', 56)
  expect(profile.owns(7)).toBe(true)
  expect(inputs().at(-1)).toEqual({ kind: 'move', x: 47, y: 42 })
  touch('pointerup', 56)
  expect(inputs().filter(a => (a as { pressed?: boolean }).pressed === false)).toEqual([
    { kind: 'button', button: 'left', pressed: false, x: 45, y: 42 },
  ])
})

it('still cancels a predicted drag when the ordinary pose maps offscreen', () => {
  const { socket, touch, inputs, profile } = start(undefined, 'A', false, { minor: 1 })
  socket.receive(grant)
  touch('pointerdown')
  touch('pointermove', 54)
  profile.predictionFrame()
  const binding = runner.hooks.current()!.bindings.find(b => b.instanceId === objects[1].instanceId)!
  runner.hooks.apply({ ok: true, redraw: false, commands: [{ handle: binding.handle, generation: binding.generation,
    ops: 3, palette: 0, pose: [0, 1, -1, 0, 70, 20] }] })
  touch('pointermove', 1)
  expect(profile.owns(7)).toBe(false)
  touch('pointerup', 1)
  expect(inputs().filter(a => (a as { pressed?: boolean }).pressed === false)).toEqual([
    { kind: 'button', button: 'left', pressed: false, x: 54, y: 30 },
  ])
})

it('joins B with the selected seat when prediction is unavailable before join', () => {
  const { socket, profile, touch, inputs } = start('01', 'missing')
  expect(socket.sent[0]).toMatchObject({ layer: 'B', seatId: '01' })
  expect(socket.sent.some(m => m.type === 'fallback')).toBe(false)
  expect(profile.predicting).toBe(false)
  socket.receive(grant)
  touch('pointerdown')
  touch('pointermove', 54)
  touch('pointerup')
  expect(inputs().at(-1)).toMatchObject({ pressed: false })
})

function words(input: string) {
  const bytes = Uint8Array.from(input.match(/../g)!, byte => Number.parseInt(byte, 16))
  const data = new DataView(bytes.buffer)
  return (offset: number) => data.getUint32(offset, true)
}

it('submits ordered coalesced drag samples and their request IDs on input frames with metrics hidden', () => {
  const frames: FrameRequestCallback[] = []
  vi.stubGlobal('requestAnimationFrame', (fn: FrameRequestCallback) => frames.push(fn))
  const { socket, touch, inputs, options, receiver } = start(undefined, 'A')
  socket.receive(grant)
  touch('pointerdown')
  const move = (x: number) => new PointerEvent('pointermove',
    { pointerId: 7, pointerType: 'touch', clientX: x, clientY: 30, isPrimary: true })
  const batch = move(56)
  Object.defineProperty(batch, 'getCoalescedEvents', { value: () => [move(54), move(55), move(56)] })
  options.canvas.dispatchEvent(batch)
  expect(inputs().map(x => (x as { kind: string }).kind)).toEqual(['button', 'move', 'move', 'move'])
  socket.receive({ type: 'result', requestId: 3, outcome: 'ok', hostFrame: frame })
  socket.receive({ type: 'result', requestId: 1, outcome: 'ok', hostFrame: frame })
  frames.shift()!(0)
  expect(runner.submit).toHaveBeenCalledTimes(1)
  const read = words(runner.submit.mock.calls[0][0][0].input)
  const events = 64 + 112 * read(40)
  expect(read(44)).toBe(5)
  expect(Array.from({ length: 5 }, (_, i) => [read(events + i * 48 + 8), read(events + i * 48 + 12)]))
    .toEqual([[1, 0], [3, 1], [4, 2], [5, 3], [5, 4]])
  expect(read(48)).toBe(2)
  expect([read(events + 5 * 48 + 4), read(events + 5 * 48 + 28)]).toEqual([3, 1])
  expect(runner.hooks.current()).toMatchObject({ frame, sequence, viewGeneration })
  touch('pointermove', 57)
  touch('pointerup', 58)
  frames.shift()!(16)
  expect(runner.submit).toHaveBeenCalledTimes(1)
  expect(runner.hooks.current()).toBeNull()
  runner.ready = true
  frames.shift()!(32)
  expect(runner.submit).toHaveBeenCalledTimes(2)
  const next = words(runner.submit.mock.calls[1][0][0].input)
  expect(next(44)).toBe(2)
  expect([next(events + 12), next(events + 60)]).toEqual([5, 6])
  expect(receiver.nextTapEcho).not.toHaveBeenCalled()
  expect(options.pacingObserver?.onPresent).toBeUndefined()
  expect(socket.sent.filter(m => m.type === 'firstFrame')).toHaveLength(1)
})

it('submits sealed motion and the current picture together when a target moves', () => {
  const { socket, touch, movement, profile, apply } = start('01', 'A')
  const extra = { ...roots[0], instanceId: '9007199254740995', root: 'rc' }
  vi.mocked(movement.movementRoots).mockImplementation(ids => [...roots, extra].filter(r => ids.includes(r.instanceId)))
  const bounds = vi.spyOn(movement, 'movementBounds').mockReturnValue([{ ...extra, bounds: [0, 0, 20, 20] }])
  socket.receive({ ...grant, objects: [...objects, { ...objects[0], instanceId: extra.instanceId, handle: 'c', group: null, flags: 0 }] })
  touch('pointerdown')
  touch('pointermove', 54)
  bounds.mockReturnValue([{ ...extra, bounds: [1, 0, 20, 20] }])
  profile.predictionFrame()
  expect(runner.submit).toHaveBeenCalledTimes(1)
  const job = runner.submit.mock.calls[0][0]
  expect(job).toHaveLength(2)
  const [sealed, live] = job.map(entry => words(entry.input))
  expect([sealed(44), live(44)]).toEqual([3, 0])
  expect(live(12)).toBe(sealed(12) + 1)
  const current = runner.hooks.current()!
  expect(current.call).toBe(live(12))
  const target = current.bindings.find(b => b.instanceId === objects[1].instanceId)!
  runner.hooks.apply({ ok: true, redraw: false, commands: [{ handle: target.handle, generation: target.generation,
    ops: 3, palette: 0, pose: [0, 1, -1, 0, 98, 38] }] })
  expect(apply.mock.lastCall![1].find(r => r.handle === 'b')!.drawn).toEqual([0, 1, -1, 0, 98, 38])
  expect(profile.predictionReason).toBeUndefined()
})

it('retires missing bounds and re-anchors the held drag when evidence returns', () => {
  const { socket, touch, movement, profile } = start('01', 'A')
  const extra = { ...roots[0], instanceId: '9007199254740995', root: 'rc' }
  vi.mocked(movement.movementRoots).mockImplementation(ids => [...roots, extra].filter(r => ids.includes(r.instanceId)))
  const bounds = vi.spyOn(movement, 'movementBounds').mockReturnValue([])
  socket.receive({ ...grant, objects: [...objects, { ...objects[0], instanceId: extra.instanceId, handle: 'c', group: null, flags: 0 }] })
  touch('pointerdown')
  touch('pointermove', 54)
  profile.predictionFrame()
  expect(runner.submit).not.toHaveBeenCalled()
  expect(profile.owns(7)).toBe(true)
  bounds.mockReturnValue([{ ...extra, bounds: [0, 0, 20, 20] }])
  touch('pointermove', 56)
  profile.predictionFrame()
  expect(runner.submit).toHaveBeenCalledTimes(1)
  expect(profile.predicting).toBe(true)
  expect(socket.sent.filter(m => m.type === 'fallback')).toEqual([])
})

it('cancels the old layout on suspension without disabling prediction', () => {
  const { socket, touch, profile } = start('01', 'A')
  socket.receive(grant)
  touch('pointerdown')
  touch('pointermove', 54)
  profile.predictionFrame()
  const layout = runner.hooks.current()!.layout
  runner.hooks.suspended!()
  expect(profile.owns(7)).toBe(false)
  expect(profile.predicting).toBe(true)
  expect(runner.dispose).not.toHaveBeenCalled()
  socket.receive({ ...grant, sequence: sequence + 1 })
  touch('pointerdown')
  touch('pointermove', 54)
  profile.predictionFrame()
  expect(runner.submit).toHaveBeenCalledTimes(1)
  runner.ready = true
  profile.predictionFrame()
  expect(runner.hooks.current()!.layout).toBeGreaterThan(layout)
  expect(socket.sent.filter(m => m.type === 'fallback')).toEqual([])
})

it.each(['worker', 'replace', 'bounds', 'invalid_batch'])('keeps a held drag and seat in B after %s failure', failure => {
  const { socket, touch, inputs, movement, profile, apply, attempt } = start('01', 'A')
  const extra = { ...roots[0], instanceId: '9007199254740995', root: 'rc' }
  vi.mocked(movement.movementRoots).mockImplementation(ids => [...roots, extra].filter(r => ids.includes(r.instanceId)))
  const bounds = vi.spyOn(movement, 'movementBounds').mockImplementation(() => { throw Error() })
  socket.receive(failure === 'bounds'
    ? { ...grant, objects: [...objects, { ...objects[0], instanceId: extra.instanceId, handle: 'c', group: null, flags: 0 }] }
    : grant)
  touch('pointerdown')
  touch('pointermove', 54)
  profile.predictionFrame()
  if (failure === 'worker') runner.hooks.fallback('predictor_failed')
  if (failure === 'invalid_batch') {
    runner.hooks.current()
    runner.hooks.apply({ ok: true, redraw: false, commands: [{ handle: 99, generation: 1,
      ops: 1, palette: 0, pose: [1, 0, 0, 1, 0, 0] }] })
  }
  if (failure === 'replace') {
    const grant = runner.hooks.current()!.bindings.find(b => b.instanceId === objects[1].instanceId)!
    apply.mockReturnValueOnce(false)
    runner.hooks.apply({ ok: true, redraw: true, commands: [{ handle: grant.handle, generation: grant.generation,
      ops: 3, palette: 0, pose: [0, 1, -1, 0, 98, 38] }] })
    expect(apply.mock.calls.at(-2)![1].find(r => r.handle === 'b')!.drawn).toEqual([0, 1, -1, 0, 98, 38])
    expect(apply.mock.lastCall![1].find(r => r.handle === 'b')!.drawn).not.toEqual([0, 1, -1, 0, 98, 38])
  }
  if (failure === 'bounds') expect(bounds).toHaveBeenCalledWith([extra.instanceId])
  expect(runner.dispose).toHaveBeenCalledTimes(1)
  expect(profile.predicting).toBe(false)
  expect(profile.owns(7)).toBe(true)
  runner.hooks.fallback('timeout')
  attempt.disablePrediction()
  expect(profile.predictionReason).toBe(({ worker: 'predictor_failed', replace: 'replace_failed',
    bounds: 'bounds_failed', invalid_batch: 'invalid_batch' } as Record<string, string>)[failure])
  expect(socket.sent.filter(m => m.type === 'fallback')).toEqual([{ type: 'fallback', viewGeneration, layer: 'B' }])
  expect(socket.sent.filter(m => m.type === 'join')).toHaveLength(1)
  expect(inputs()).not.toContainEqual(expect.objectContaining({ pressed: false }))
  touch('pointermove', 58)
  touch('pointerup', 58)
  expect(inputs().filter(x => (x as { kind: string }).kind === 'button'))
    .toEqual([expect.objectContaining({ pressed: true }), expect.objectContaining({ pressed: false })])
  socket.receive({ type: 'choices', seats: ['01'], actions: ['ok'], revision: 1 })
  expect(profile.choices.value?.seats).toEqual(['01'])
})

it('keeps A for a new drag after an interactive generation changes with a queued move', () => {
  const { socket, touch, inputs, movement, profile, apply, clear } = start('01', 'A')
  const extra = { ...roots[0], instanceId: '9007199254740995', root: 'rc' }
  const evidence = { ...objects[0], instanceId: extra.instanceId, handle: 'c', group: null, flags: 0 }
  const target = { ...roots[1] }
  const current = [roots[0], target, extra]
  vi.mocked(movement.movementRoots).mockImplementation(ids => current.filter(r => ids.includes(r.instanceId)))
  vi.mocked(movement.movementPoses).mockImplementation(ids => current.slice(0, 2).flatMap((r, i) =>
    ids.includes(r.instanceId) ? [{ ...r, pose: objects[i].pose as [number, number, number, number, number, number] }] : []))
  const bounds = vi.spyOn(movement, 'movementBounds').mockReturnValue([{ ...extra, bounds: [0, 0, 20, 20] }])
  socket.receive({ ...grant, objects: [...objects, evidence] })
  touch('pointerdown')
  touch('pointermove', 54)
  profile.predictionFrame()
  expect(runner.submit).toHaveBeenCalledTimes(1)
  touch('pointermove', 56)
  expect(bounds).toHaveBeenLastCalledWith([extra.instanceId])

  // Checking the delayed completion synchronizes the newly displayed picture.
  target.itemGeneration++
  const picture = { frame: frame + 3, sequence: sequence + 2 }
  vi.mocked(movement.movementPicture).mockReturnValue(picture)
  expect(runner.hooks.current()).toBeNull()
  expect(clear).toHaveBeenCalled()
  expect(profile.owns(7)).toBe(false)
  expect(inputs().at(-1)).toMatchObject({ kind: 'button', pressed: false })
  runner.ready = true
  profile.predictionFrame()
  expect(profile.predicting).toBe(true)
  expect(runner.submit).toHaveBeenCalledTimes(1)
  touch('pointerup')

  const fresh = { ...objects[1], generation: objects[1].generation + 1 }
  socket.receive({ ...grant, frame: picture.frame, sequence: sequence + 1, objects: [objects[0], fresh, evidence] })
  profile.predictionFrame()
  expect(runner.submit).toHaveBeenCalledTimes(1)
  touch('pointerdown')
  touch('pointermove', 54)
  profile.predictionFrame()
  expect(runner.submit).toHaveBeenCalledTimes(2)
  const binding = runner.hooks.current()!.bindings.find(b => b.instanceId === target.instanceId)!
  expect(binding).toMatchObject({ generation: fresh.generation, itemGeneration: target.itemGeneration })
  const pose: [number, number, number, number, number, number] = [0, 1, -1, 0, 98, 38]
  runner.hooks.apply({ ok: true, redraw: false, commands: [{ handle: binding.handle, generation: binding.generation,
    ops: 3, palette: 0, pose }] })
  expect(apply.mock.lastCall![1].find(row => row.handle === fresh.handle)!.drawn).toEqual(pose)
  touch('pointerup')
  expect(inputs().filter(x => (x as { kind: string }).kind === 'button').map(x => (x as { pressed: boolean }).pressed))
    .toEqual([true, false, true, false])
  expect(runner.dispose).not.toHaveBeenCalled()
  expect(socket.sent.filter(m => m.type === 'fallback')).toEqual([])
})

it.each(['A', 'B'] as const)('keeps one physical drag across a verified hierarchy change in %s', layer => {
  const { socket, touch, inputs, movement, profile, apply, clear, pick, options } = start('01', layer, true)
  expect(socket.sent[0]).toMatchObject({ dragContinuity: true })
  const source = { ...objects[1], parent: null, drag: { id: 'd1', held: false } }
  const target = { ...roots[1] }
  const current = [roots[0], target]
  vi.mocked(movement.movementRoots).mockImplementation(ids => current.filter(r => ids.includes(r.instanceId)))
  vi.mocked(movement.movementPoses).mockImplementation(ids => current.flatMap((r, i) =>
    ids.includes(r.instanceId) ? [{ ...r, pose: objects[i].pose as [number, number, number, number, number, number] }] : []))
  socket.receive({ ...grant, objects: [objects[0], source] })
  touch('pointerdown')
  touch('pointermove', 54)
  profile.predictionFrame()
  touch('pointermove', 56)
  expect(inputs()).toMatchObject([{ kind: 'button', pressed: true }, { kind: 'move' }, { kind: 'move' }])
  const held = { ...source, generation: source.generation + 1, flags: 1, drag: { id: 'd1', held: true } }
  const update = { ...grant, frame: frame + 3, sequence: sequence + 1, objects: [objects[0], held] }
  if (layer === 'B') socket.receive(update)
  target.itemGeneration++
  vi.mocked(movement.movementPicture).mockReturnValue({ frame: update.frame, sequence: sequence + 2 })
  // A receiver cannot pick a visible-only held row, even with a captured handle.
  pick.mockReturnValue(null)
  if (layer === 'A') {
    expect(runner.hooks.current()).toBeNull()
    expect(clear).toHaveBeenCalled()
    expect(profile.owns(7)).toBe(true)
    runner.ready = true
    touch('pointermove', 64, 36)
    profile.predictionFrame()
    expect(runner.submit).toHaveBeenCalledTimes(1)
    expect(inputs()).toHaveLength(3)
    socket.receive(update)
  }
  touch('pointermove', 71, 38)
  expect(inputs()).toHaveLength(4)
  expect(inputs().at(-1)).toMatchObject({ kind: 'move', x: 71, y: 38 })
  expect(profile.owns(7)).toBe(true)
  expect(options.canvas.setPointerCapture).toHaveBeenCalledTimes(1)
  expect(apply.mock.lastCall![1].find(row => row.handle === held.handle))
    .toMatchObject({ generation: held.generation, flags: 1 })
  if (layer === 'A') {
    profile.predictionFrame()
    expect(runner.submit).toHaveBeenCalledTimes(2)
    const binding = runner.hooks.current()!.bindings.find(b => b.instanceId === target.instanceId)!
    expect(binding).toMatchObject({ generation: held.generation, itemGeneration: target.itemGeneration })
    const pose: [number, number, number, number, number, number] = [0, 1, -1, 0, 98, 38]
    runner.hooks.apply({ ok: true, redraw: false, commands: [{ handle: binding.handle, generation: binding.generation,
      ops: 3, palette: 0, pose }] })
    expect(apply.mock.lastCall![1].find(row => row.handle === held.handle)!.drawn).toEqual(pose)
    expect(runner.dispose).not.toHaveBeenCalled()
  }
  touch('pointerup', 78, 44)
  touch('lostpointercapture')
  expect(inputs()).toHaveLength(5)
  expect(inputs().at(-1)).toMatchObject({ kind: 'button', pressed: false, x: 78, y: 44 })
  expect(profile.owns(7)).toBe(false)
  expect(socket.sent.filter(m => m.type === 'fallback')).toEqual([])
})

// Pointer marks, as the host receives them.
const touchRules = { oneTapActs: true, releaseClearsFocus: false, peekLift: 0, dragLift: 0, returnsCanceled: true }
const lifts = { ...touchRules, peekLift: 24, dragLift: 48 }
const record = (gestures: object) => ({ type: 'settings', values: {}, gestures })
type Run = ReturnType<typeof start>
const drawnAt = (run: Run) => run.apply.mock.lastCall?.[1].find(row => row.handle === 'b')?.drawn

it('draws a changed lift at once on a still picture', () => {
  const run = start(undefined, 'B', false, { minor: 1 })
  run.socket.receive(record(lifts))
  run.socket.receive(grant)
  run.touch('pointerdown')
  vi.advanceTimersByTime(100)
  const [a, b, c, d, x, y] = drawnAt(run)!
  const sent = run.inputs().length
  run.socket.receive(record({ ...lifts, peekLift: 40 }))
  expect(drawnAt(run)).toEqual([a, b, c, d, x, y - 16])
  run.socket.receive(record({ ...lifts, peekLift: 0 }))
  expect(drawnAt(run)).toEqual([a, b, c, d, x, y + 24])
  expect(run.inputs()).toHaveLength(sent)
})

it.each(['B', 'A'] as const)('obeys gestures that came before the view, joined in %s and playing B', layer => {
  const run = start(undefined, layer, false, { minor: 1, early: record(lifts) })
  if (layer === 'A') {
    run.attempt.disablePrediction()
    expect(runner.dispose).toHaveBeenCalled()
    expect(run.socket.sent.at(-1)).toMatchObject({ type: 'fallback', layer: 'B' })
  }
  run.socket.receive(grant)
  run.touch('pointerdown')
  run.touch('pointerup')
  expect(run.inputs()).toMatchObject([{ kind: 'move' }, { kind: 'button', pressed: true },
    { kind: 'button', pressed: false }])
})

type Sent = { kind: string; pressed?: boolean; pointer?: string; cancelled?: boolean }
interface Marked { layer?: 'B' | 'C'; over?: boolean; minor?: number; gestures?: object | null }

// Over a target the profile owns the contact. Beside it, and in C, the shell
// forwards the contact itself.
function marked({ layer = 'B', over = false, minor = 1, gestures = touchRules }: Marked = {}) {
  let tick!: FrameRequestCallback
  vi.stubGlobal('requestAnimationFrame', (fn: FrameRequestCallback) => { tick = fn; return 1 })
  const run = start(undefined, 'B', false, { minor: minor || undefined })
  run.socket.receive({ type: 'settings', values: {}, ...(gestures && { gestures }) })
  if (layer === 'C') run.attempt.fallback()
  else {
    run.socket.receive(grant)
    if (!over) run.pick.mockReturnValue(null)
  }
  const canvas = run.options.canvas
  const pointer = (pointerType: string, type: string, x = 45) => canvas.dispatchEvent(new PointerEvent(type,
    { pointerType, isPrimary: true, pointerId: 7, button: 0, clientX: x, clientY: 30 }))
  function tap(pointerType: string) {
    pointer(pointerType, 'pointerdown')
    pointer(pointerType, 'pointerup')
  }
  function press(pointerType: string) {
    pointer(pointerType, 'pointerdown')
    pointer(pointerType, 'pointermove', 54)
    tick(0)
  }
  function drag(pointerType: string) {
    press(pointerType)
    pointer(pointerType, 'pointermove', 60)
    tick(0)
    pointer(pointerType, 'pointerup', 60)
  }
  const actions = () => run.inputs() as Sent[]
  const marks = () => actions().map(({ kind, pressed, pointer }) => [kind, pressed, pointer])
  return { ...run, pointer, tap, press, drag, actions, marks, frame: () => tick(0) }
}

it.each([
  ['C', false, 'touch', true], ['B', false, 'touch', true], ['B', true, 'touchGesture', true],
  ['B', true, 'touchGesture', false],
] as const)('marks a tap and a drag by touch in %s, over a target: %s, as %s, one tap acts: %s',
  (layer, over, mark, oneTapActs) => {
  const run = marked({ layer, over, gestures: { ...touchRules, oneTapActs } })
  run.tap('touch')
  // Without one tap acting, a first tap on a target only focuses it.
  const clicked = [['button', true, mark], ['button', false, mark]]
  const tapped = !over ? clicked : [['move', undefined, mark], ...(oneTapActs ? clicked : [])]
  expect(run.marks()).toEqual(tapped)
  run.drag('touch')
  expect(run.marks().slice(tapped.length)).toEqual([
    ['button', true, mark], ['move', undefined, mark], ['move', undefined, mark], ['button', false, mark],
  ])
  expect(run.actions().filter(action => 'cancelled' in action)).toEqual([])
})

it.each([
  ['pen', false, 'touch'], ['pen', true, 'touchGesture'], ['mouse', false, undefined], ['mouse', true, undefined],
] as const)('marks a %s like a finger or not at all, over a target: %s', (device, over, mark) => {
  const run = marked({ over })
  run.pointer(device, 'pointermove')
  run.frame()
  // A hovering pen is never the profile's, so the shell forwards it itself.
  expect(run.marks()).toEqual([['move', undefined, device === 'pen' ? 'touch' : undefined]])
  run.drag(device)
  const sent = run.actions().slice(1)
  expect(sent.filter(action => action.kind === 'button').map(action => action.pressed)).toEqual([true, false])
  expect(sent.map(action => action.pointer)).toEqual(sent.map(() => mark))
})

const interrupt: Record<string, (run: ReturnType<typeof marked>) => unknown> = {
  settings: async () => {
    document.querySelector<HTMLButtonElement>('[aria-label=Settings]')!.click()
    await nextTick()
  },
  blur: () => window.dispatchEvent(new Event('blur')),
  lostpointercapture: run => run.pointer('touch', 'lostpointercapture'),
  pointercancel: run => run.pointer('touch', 'pointercancel'),
}

it.each((['B', 'C'] as const).flatMap(layer => Object.keys(interrupt).flatMap(way =>
  ([['touch', 'touch'], ['pen', 'touch'], ['mouse', undefined]] as const)
    .map(([device, mark]) => [layer, way, device, mark] as const))))(
  'balances a press the shell holds in %s, ended by %s of a %s, with its mark', async (layer, way, device, mark) => {
    const run = marked({ layer })
    run.pointer(device, 'pointerdown')
    await interrupt[way]!(run)
    expect(run.marks()).toEqual([['button', true, mark], ['button', false, mark]])
    expect(run.actions().filter(action => 'cancelled' in action)).toEqual([])
  })

it.each([...Object.keys(interrupt), 'resize'].flatMap(way =>
  ([['touch', 'touchGesture'], ['pen', 'touchGesture'], ['mouse', undefined]] as const)
    .map(([device, mark]) => [way, device, mark] as const)))(
  'passes on the release of a drag the profile owns, ended by %s of a %s, complete', async (way, device, mark) => {
    const run = marked({ over: true })
    run.press(device)
    if (way === 'resize') window.dispatchEvent(new Event('resize'))
    else await interrupt[way]!(run)
    const buttons = run.actions().filter(action => action.kind === 'button')
    expect(buttons.map(({ pressed, pointer, cancelled }) => [pressed, pointer, cancelled]))
      .toEqual([[true, mark, undefined], [false, mark, mark && true]])
  })

it('marks a release as cancelled only for a host that puts the target back', () => {
  const run = marked({ over: true, gestures: { ...touchRules, returnsCanceled: false } })
  run.press('touch')
  run.pointer('touch', 'pointercancel')
  expect(run.actions().at(-1)).toMatchObject({ pressed: false, pointer: 'touchGesture' })
  expect(run.actions().at(-1)).not.toHaveProperty('cancelled')
})

it.each([
  ['B', false, 1], ['B', true, 1], ['C', false, 1], ['B', false, 0], ['B', true, 0], ['C', false, 0],
] as const)('puts no mark on the wire in %s, over a target %s, without gestures from a host of minor %s',
  (layer, over, minor) => {
    const run = marked({ layer, over, minor, gestures: null })
    run.tap('touch')
    run.press('pen')
    run.pointer('pen', 'pointercancel')
    expect(run.actions().filter(action => action.pressed === false).length).toBeGreaterThan(0)
    expect(JSON.stringify(run.socket.sent)).not.toMatch(/"pointer"|cancelled/)
  })
