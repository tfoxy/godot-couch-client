import { nextTick } from 'vue'
import { expect, it, vi } from 'vitest'
import { createRenderStreamClient, type RenderStreamClient } from '@scenewire/render-stream-client'
import { SessionHost } from '../src/session-host'
import { play } from '../src/session'
import { core, live_sessions } from './test-core'
import { IntersectionDouble } from './intersection-double'
import { CloseWatcherDouble } from './close-watcher-double'

vi.mock('@scenewire/render-stream-client', () => ({ createRenderStreamClient: vi.fn() }))

class Control extends EventTarget {
  static OPEN = 1
  static current: Control
  readyState = 1
  onopen!: () => void
  onclose!: () => void
  onmessage!: (event: { data: string }) => void
  sent: Record<string, unknown>[] = []
  constructor() { super(); Control.current = this }
  close() { this.readyState = 3 }
  send(text: string) { this.sent.push(JSON.parse(text)) }
  receive(record: object) { this.onmessage({ data: JSON.stringify({ viewGeneration: 1, ...record }) }) }
}

it('binds draws, input, metrics and cleanup to one view', async () => {
  IntersectionDouble.install()
  vi.stubGlobal('WebSocket', Control)
  vi.spyOn(document, 'hasFocus').mockReturnValue(true)
  const receiver = {
    connect: vi.fn(), dispose: vi.fn(), setInputEcho: vi.fn(), nextTapEcho: vi.fn(),
    setStaticShaders: vi.fn(), cssToPresentation: vi.fn(() => ({ x: 35, y: 60 })),
  }
  vi.mocked(createRenderStreamClient).mockReturnValue(receiver as unknown as RenderStreamClient)
  let padDown = true
  Object.defineProperty(navigator, 'getGamepads', { configurable: true, value: () =>
    [{ mapping: 'standard', buttons: Array.from({ length: 12 }, (_, i) => ({ pressed: padDown && [0, 4, 5, 10, 11].includes(i) })) }] })
  let tick!: FrameRequestCallback
  vi.stubGlobal('requestAnimationFrame', (fn: FrameRequestCallback) => { tick = fn; return 1 })
  const session = core.createSession()
  const host = new SessionHost('https://host.example')
  host.hostShaders = true
  const offer = JSON.stringify({ sessionVersion: 1, gameId: 'example', autoSeat: true, hostLobby: false,
    streamVersions: [24], layers: [{ layer: 'C', features: [{ id: 'stream', label: 'Stream' }],
      fallback: 'Stream required', requires: ['stream'] }] })
  const start = () => JSON.parse(session.call('session_start', JSON.stringify({ offer, installed: ['stream'] })))
  const { viewGeneration, settingsAnchor } = start()
  const ready = vi.fn()
  const closed = vi.fn()
  const attempt = play(core, session, host, viewGeneration, settingsAnchor, vi.fn(), ready, closed)
  try {
    attempt.join('Alex')
    const socket = Control.current
    socket.onopen()
    expect(socket.sent[0]).toMatchObject({ type: 'join', name: 'Alex' })
    socket.receive({ type: 'seat', seatId: 'one' })
    socket.receive({ type: 'access', allowed: true })
    socket.receive({ type: 'attempt', attemptId: 'first' })
    const resourceBase = '/render-stream/' + 'a'.repeat(32)
    socket.receive({ type: 'stream', presentationRevision: 7, descriptor: {
      protocol: 24, token: 'a'.repeat(64), resourceBase, url: resourceBase + '/ws', inputEcho: true, presentation: [800, 600],
    } })
    expect(receiver.connect).toHaveBeenCalledOnce()
    const options = vi.mocked(createRenderStreamClient).mock.calls[0][0]
    expect(socket.sent).toHaveLength(1)
    expect(options.pacingObserver!.onPresent).toBeUndefined()
    options.onPresentation!([800, 600], 'view')
    expect(ready).toHaveBeenCalledOnce()
    expect(socket.sent[1]).toMatchObject({ type: 'firstFrame', attemptId: 'first' })
    tick(1)
    padDown = false
    tick(2)
    expect(socket.sent.slice(2).map(m => m.action)).toEqual([true, false].flatMap(pressed =>
      ['faceSouth', 'leftBumper', 'rightBumper', 'stickPress'].map(input => ({ kind: 'pad', input, pressed }))))
    const canvas = options.canvas
    canvas.setPointerCapture = vi.fn()
    canvas.hasPointerCapture = () => false
    const click = () => {
      for (const type of ['pointerdown', 'pointerup'])
        canvas.dispatchEvent(new PointerEvent(type, { isPrimary: true, pointerId: 1, button: 0 }))
    }
    click()
    expect(receiver.nextTapEcho).not.toHaveBeenCalled()
    document.querySelector<HTMLButtonElement>('[aria-label=Settings]')!.click()
    await nextTick()
    const slider = document.querySelector<HTMLInputElement>('input[type="range"]')!
    // The live view's frame limit is this seat's: unmarked and never asked about.
    const row = slider.closest('.setting-row')!
    expect(row.textContent).toContain('Frame limit')
    expect(row.querySelector('.kind-mark')).toBeNull()
    expect(document.querySelector('.panel-help')!.textContent).toContain('This seat. Changes the frame limit for this seat.')
    socket.receive({ type: 'access', allowed: false })
    await nextTick()
    expect(slider.disabled).toBe(true)
    expect(document.querySelector('.view-only')?.textContent).toBe('View only. The host has not given you control.')
    slider.value = '42'
    slider.dispatchEvent(new Event('change'))
    await nextTick()
    expect(socket.sent.some(m => m.type === 'settings')).toBe(false)
    expect(slider.value).toBe('60')
    socket.receive({ type: 'access', allowed: true })
    await nextTick()
    expect(slider.disabled).toBe(false)
    expect(document.querySelector('.view-only')).toBeNull()
    slider.value = '42'
    slider.dispatchEvent(new Event('change'))
    await nextTick()
    expect(document.querySelector('[role="alertdialog"]')).toBeNull()
    expect(socket.sent.filter(m => m.type === 'settings')).toMatchObject([{ values: { refreshRate: 42 } }])
    expect(slider.value).toBe('42')
    // This device's own choice: on at first, kept, and never sent to the host.
    expect(options.staticShaders).toBe(false)
    const effects = () => document.querySelector<HTMLButtonElement>('[data-setting-key="shell:moving_effects"] button')!
    const messages = socket.sent.length
    for (const still of [true, false]) {
      effects().click()
      await nextTick()
      expect(receiver.setStaticShaders).toHaveBeenLastCalledWith(still)
      expect(localStorage.getItem('moving-effects')).toBe(still ? 'off' : 'on')
    }
    expect(socket.sent).toHaveLength(messages)
    const strip = document.querySelector('.stats-strip')!
    IntersectionDouble.show(strip, true)
    expect(receiver.setInputEcho).toHaveBeenCalledWith(1)
    expect(options.pacingObserver!.onPresent).toBeTypeOf('function')
    IntersectionDouble.show(strip, false)
    expect(receiver.setInputEcho).toHaveBeenLastCalledWith(0)
    expect(options.pacingObserver!.onPresent).toBeUndefined()
    document.querySelector<HTMLButtonElement>('.panel-resume')!.click()
    await nextTick()
    click()
    expect(receiver.nextTapEcho).not.toHaveBeenCalled()
    expect(socket.sent.at(-1)).toMatchObject({ type: 'input', displayedRevision: 7, action: { pressed: false } })
    canvas.dispatchEvent(new KeyboardEvent('keydown', { code: 'KeyK', bubbles: true }))
    window.dispatchEvent(new Event('blur'))
    expect(socket.sent.slice(-2).map(m => m.action)).toEqual([true, false].map(pressed =>
      ({ kind: 'key', key: 'KeyK', pressed })))
    window.dispatchEvent(new Event('focus'))
    document.querySelector<HTMLButtonElement>('.settings-button')!.click()
    await nextTick()
    document.querySelector<HTMLButtonElement>('[aria-labelledby="setting-shell:show_stats_pill-label"]')!.click()
    document.querySelector<HTMLButtonElement>('.panel-resume')!.click()
    await nextTick()
    const pill = document.querySelector('.stats-pill')!
    IntersectionDouble.show(pill, true)
    const tag = { stream_id: 'b'.repeat(32), run: 2, seq: 1 }
    receiver.nextTapEcho.mockReturnValue(tag)
    click()
    expect(socket.sent.at(-1)?.inputEcho).toEqual(tag)
    IntersectionDouble.show(pill, false)
    click()
    expect(receiver.nextTapEcho).toHaveBeenCalledOnce()
    expect(socket.sent.at(-1)).not.toHaveProperty('inputEcho')
    socket.receive({ type: 'access', allowed: false })
    const count = socket.sent.length
    click()
    expect(socket.sent).toHaveLength(count)
    socket.onclose()
    expect(receiver.dispose).toHaveBeenCalledOnce()
    expect(start().viewGeneration).toBe(2)
    options.onPresentation!([800, 600], 'old')
    socket.onopen()
    socket.receive({ type: 'access', allowed: true })
    click()
    expect(socket.sent).toHaveLength(count)
    expect(closed).toHaveBeenCalledOnce()
  } finally {
    attempt.leave()
    session.free()
    Reflect.deleteProperty(navigator, 'getGamepads')
    vi.restoreAllMocks()
    vi.unstubAllGlobals()
  }
  expect(live_sessions()).toBe(0)
})

it('paces pointer samples on core results without delaying input edges or replaying stale positions', () => {
  vi.stubGlobal('WebSocket', Control)
  vi.spyOn(document, 'hasFocus').mockReturnValue(true)
  vi.mocked(createRenderStreamClient).mockReturnValue({
    connect: vi.fn(), dispose: vi.fn(), cssToPresentation: (x: number, y: number) => ({ x, y }),
  } as unknown as RenderStreamClient)
  let tick!: FrameRequestCallback
  vi.stubGlobal('requestAnimationFrame', (fn: FrameRequestCallback) => { tick = fn; return 1 })
  const session = core.createSession()
  const host = new SessionHost('https://host.example')
  const offer = JSON.stringify({ sessionVersion: 1, gameId: 'example', autoSeat: true, hostLobby: false,
    streamVersions: [24], layers: [{ layer: 'C', features: [{ id: 'stream', label: 'Stream' }],
      fallback: 'Stream required', requires: ['stream'] }] })
  const { viewGeneration, settingsAnchor } = JSON.parse(session.call('session_start', JSON.stringify({ offer, installed: ['stream'] })))
  const closed = vi.fn()
  const attempt = play(core, session, host, viewGeneration, settingsAnchor, vi.fn(), vi.fn(), closed)
  try {
    attempt.join('Alex')
    const socket = Control.current
    socket.onopen()
    socket.receive({ type: 'seat', seatId: 'one' })
    socket.receive({ type: 'access', allowed: true })
    const resourceBase = '/render-stream/' + 'a'.repeat(32)
    socket.receive({ type: 'stream', presentationRevision: 7, descriptor: {
      protocol: 24, token: 'a'.repeat(64), resourceBase, url: resourceBase + '/ws', presentation: [800, 600],
    } })
    const options = vi.mocked(createRenderStreamClient).mock.lastCall![0]
    options.onPresentation!([800, 600], 'view')
    const canvas = options.canvas
    canvas.setPointerCapture = vi.fn()
    canvas.hasPointerCapture = () => false
    const pointer = (type: string, x: number) => canvas.dispatchEvent(new PointerEvent(type,
      { isPrimary: true, pointerId: 1, button: 0, clientX: x, clientY: 5 }))
    // Happy DOM models WheelEvent as UIEvent, without MouseEvent coordinates.
    const wheel = (x: number) => canvas.dispatchEvent(Object.assign(
      new WheelEvent('wheel', { deltaY: 1 }), { clientX: x, clientY: 5 }))
    const inputs = () => socket.sent.filter(m => m.type === 'input')
    const result = (requestId: number) => socket.receive({ type: 'result', requestId, hostFrame: 3, outcome: 'ok' })

    for (let x = 1; x <= 200; x++) {
      pointer('pointermove', x)
      tick(x)
    }
    const limit = inputs().length
    expect(limit).toBeGreaterThan(0)
    expect(limit).toBeLessThan(64)
    result(2)
    tick(201)
    expect(inputs()).toHaveLength(limit + 1)
    expect(inputs().at(-1)?.action).toEqual({ kind: 'move', x: 200, y: 5 })
    result(2) // A duplicate does not free another slot.
    for (let x = 1; x <= 200; x++) wheel(x)
    tick(202)
    expect(inputs()).toHaveLength(limit + 1)
    result(1)
    tick(203)
    expect(inputs()).toHaveLength(limit + 2)
    expect(inputs().at(-1)?.action).toEqual({ kind: 'wheel', x: 200, y: 5, ticks: -1 })

    pointer('pointerdown', 201)
    pointer('pointermove', 202)
    pointer('pointerup', 203)
    for (const type of ['keydown', 'keyup']) canvas.dispatchEvent(new KeyboardEvent(type, { code: 'KeyK', bubbles: true }))
    expect(inputs().slice(-4).map(m => m.action)).toEqual([
      { kind: 'button', button: 'left', x: 201, y: 5, pressed: true },
      { kind: 'button', button: 'left', x: 203, y: 5, pressed: false },
      { kind: 'key', key: 'KeyK', pressed: true },
      { kind: 'key', key: 'KeyK', pressed: false },
    ])
    const count = inputs().length
    for (let id = 3; id <= count; id++) result(id)
    tick(204)
    expect(inputs()).toHaveLength(count)

    for (let x = 1; x <= 200; x++) {
      pointer('pointermove', x)
      wheel(x)
    }
    pointer('pointermove', 201)
    tick(205)
    expect(inputs().slice(count).map(m => m.action)).toEqual([
      { kind: 'wheel', x: 200, y: 5, ticks: -1 }, { kind: 'move', x: 201, y: 5 },
    ])
    pointer('pointermove', 202)
    window.dispatchEvent(new Event('blur'))
    window.dispatchEvent(new Event('focus'))
    tick(206)
    expect(inputs()).toHaveLength(count + 2)
    wheel(203)
    socket.receive({ type: 'access', allowed: false })
    socket.receive({ type: 'access', allowed: true })
    tick(207)
    expect(inputs()).toHaveLength(count + 2)
    pointer('pointermove', 204)
    tick(208)
    expect(inputs().at(-1)?.action).toEqual({ kind: 'move', x: 204, y: 5 })
    expect(closed).not.toHaveBeenCalled()
    wheel(205)
    socket.onclose()
    tick(209)
    expect(inputs()).toHaveLength(count + 3)
  } finally {
    attempt.leave()
    session.free()
    vi.restoreAllMocks()
    vi.unstubAllGlobals()
  }
  expect(live_sessions()).toBe(0)
})

it('leaves nothing for Back to close when a session ends with the panel open', async () => {
  CloseWatcherDouble.install()
  vi.stubGlobal('WebSocket', Control)
  vi.mocked(createRenderStreamClient).mockReturnValue({
    connect: vi.fn(), dispose: vi.fn(),
  } as unknown as RenderStreamClient)
  const session = core.createSession()
  const host = new SessionHost('https://host.example')
  const offer = JSON.stringify({ sessionVersion: 1, gameId: 'example', autoSeat: true, hostLobby: false,
    streamVersions: [24], layers: [{ layer: 'C', features: [{ id: 'stream', label: 'Stream' }],
      fallback: 'Stream required', requires: ['stream'] }] })
  const attempts: ReturnType<typeof play>[] = []
  const button = (selector: string) => document.querySelector<HTMLButtonElement>(selector)!
  async function connect() {
    const { viewGeneration, settingsAnchor } = JSON.parse(session.call('session_start', JSON.stringify({ offer, installed: ['stream'] })))
    const closed = vi.fn()
    const attempt = play(core, session, host, viewGeneration, settingsAnchor, vi.fn(), vi.fn(), closed)
    attempts.push(attempt)
    attempt.join('Alex')
    const socket = Control.current
    const receive = (record: object) => socket.receive({ viewGeneration, ...record })
    socket.onopen()
    receive({ type: 'seat', seatId: 'one' })
    receive({ type: 'access', allowed: true })
    const resourceBase = '/render-stream/' + 'a'.repeat(32)
    receive({ type: 'stream', presentationRevision: 7, descriptor: {
      protocol: 24, token: 'a'.repeat(64), resourceBase, url: resourceBase + '/ws', presentation: [800, 600],
    } })
    vi.mocked(createRenderStreamClient).mock.lastCall![0].onPresentation!([800, 600], 'view')
    expect(document.querySelector('.settings-panel')).toBeNull()
    expect(CloseWatcherDouble.back()).toBe(false)
    button('.settings-button').click()
    await nextTick()
    expect(CloseWatcherDouble.open).toHaveLength(1)
    return { socket, closed }
  }
  try {
    const lost = await connect()
    lost.socket.onclose()
    expect(lost.closed).toHaveBeenCalledOnce()
    expect(CloseWatcherDouble.back()).toBe(false)

    // The next view starts with the panel closed, and Back closes it once opened.
    const next = await connect()
    expect(CloseWatcherDouble.back()).toBe(true)
    await nextTick()
    expect(document.querySelector('.settings-panel')).toBeNull()
    expect(next.closed).not.toHaveBeenCalled()

    button('.settings-button').click()
    await nextTick()
    button('.leave').click()
    expect(next.closed).toHaveBeenCalledOnce()
    expect(CloseWatcherDouble.back()).toBe(false)
  } finally {
    for (const attempt of attempts) attempt.leave()
    session.free()
    vi.restoreAllMocks()
    vi.unstubAllGlobals()
  }
  expect(live_sessions()).toBe(0)
})
