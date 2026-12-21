import { nextTick } from 'vue'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { createRenderStreamClient, type RenderStreamClient } from '@scenewire/render-stream-client'
import replay from '../../docs/vectors/session/replay.json'
import { SessionHost } from '../src/session-host'
import { loadProfile, SessionProfile } from '../src/session-profile'
import { play } from '../src/session'
import { core, live_sessions } from './test-core'
import { IntersectionDouble } from './intersection-double'

vi.mock('@scenewire/render-stream-client', async importOriginal => ({
  ...await importOriginal<typeof import('@scenewire/render-stream-client')>(),
  createRenderStreamClient: vi.fn(),
}))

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

function start(seatId?: string) {
  const session = core.createSession()
  const host = new SessionHost('https://host.example')
  const negotiated = JSON.parse(session.call('session_start', JSON.stringify({ offer, installed: ['stream', 'profile', 'movement'] })))
  expect(negotiated.selected).toBe('B')
  const profile = new SessionProfile(core, viewGeneration, definition)
  const shown = { frame, sequence }
  const movement = profile.receiver
  vi.spyOn(movement, 'movementPicture').mockReturnValue(shown)
  vi.spyOn(movement, 'movementRoots').mockImplementation(ids => roots.filter(r => ids.includes(r.instanceId)))
  vi.spyOn(movement, 'movementPoses').mockImplementation(ids => roots.flatMap((r, i) =>
    ids.includes(r.instanceId) ? [{ ...r, pose: objects[i].pose as [number, number, number, number, number, number] }] : []))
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
  }
  vi.mocked(createRenderStreamClient).mockReturnValue(receiver as unknown as RenderStreamClient)
  const changed = vi.fn()
  const closed = vi.fn()
  const attempt = play(core, session, host, viewGeneration, 'top-center', vi.fn(), vi.fn(), closed, changed)
  cleanup = () => { attempt.leave(); session.free() }
  attempt.join('Alex', profile, seatId)
  const socket = Control.current
  socket.onopen()
  expect(socket.sent[0]).toMatchObject({ layer: 'B', name: 'Alex' })
  socket.receive({ type: 'seat', seatId: 'one' })
  socket.receive({ type: 'access', allowed: true })
  socket.receive({ type: 'attempt', attemptId: 'first' })
  const resourceBase = '/render-stream/' + 'a'.repeat(32)
  socket.receive({ type: 'stream', presentationRevision: 7, descriptor: {
    protocol: 24, token: 'a'.repeat(64), resourceBase, url: resourceBase + '/ws', inputEcho: true, presentation: replay.fixture.presentation,
  } })
  const options = vi.mocked(createRenderStreamClient).mock.lastCall![0]
  expect(options.extensions).toEqual([movement])
  options.onPresentation!([1280, 720], 'view')
  const canvas = options.canvas
  canvas.setPointerCapture = vi.fn()
  canvas.hasPointerCapture = () => false
  function touch(type: string, x = 45, y = 30, pointerId = 7) {
    canvas.dispatchEvent(new PointerEvent(type, { pointerType: 'touch', isPrimary: pointerId === 7,
      button: 0, pointerId, clientX: x, clientY: y }))
  }
  function inputs() { return socket.sent.filter(m => m.type === 'input').map(m => m.action) }
  return { socket, changed, closed, touch, inputs, apply, clear, receiver, options, attempt, pick }
}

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
  expect(read).toHaveBeenCalledExactlyOnceWith('profile', negotiated.available[1], signal)
  attempt.fallback()
  attempt.join('Alex')
  const socket = Control.current
  socket.onopen()
  expect(socket.sent).toHaveLength(1)
  expect(socket.sent[0]).toMatchObject({ type: 'join', name: 'Alex', layer: 'C' })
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

it('preserves the accepted seat and player when reconnecting without falling back to C', () => {
  const { socket, closed } = start('01')
  expect(socket.sent[0]).toMatchObject({ type: 'join', layer: 'B', name: 'Alex', seatId: '01' })
  socket.onclose()
  expect(closed).toHaveBeenCalledExactlyOnceWith('disconnected', '', { name: 'Alex', seatId: '01' })
  expect(socket.sent.some(m => m.type === 'fallback')).toBe(false)
})

it('stops when the connection drops before a seat result, even after access revocation', async () => {
  const { socket, closed, changed, inputs } = start()
  socket.receive({ type: 'choices', seats: ['01'], actions: [], revision: 1 })
  document.querySelector<HTMLButtonElement>('[aria-label=Settings]')!.click()
  await nextTick()
  document.querySelector<HTMLButtonElement>('[data-seat-id="01"]')!.click()
  expect(inputs().at(-1)).toMatchObject({ kind: 'seat', id: '01' })
  socket.receive({ type: 'access', allowed: false })
  socket.onclose()
  expect(closed).toHaveBeenCalledExactlyOnceWith('disconnected', expect.stringMatching(/Seat change interrupted/), undefined)
  expect(changed).not.toHaveBeenCalled()
  expect(socket.sent.some(m => m.type === 'fallback')).toBe(false)
})

it('never substitutes automatic assignment when an explicitly chosen seat loses B support', () => {
  const { socket, attempt, closed } = start('01')
  attempt.fallback()
  expect(closed).toHaveBeenCalledExactlyOnceWith('disconnected', expect.stringMatching(/requested seat/), undefined)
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
