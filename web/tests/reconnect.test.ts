import english from '../src/texts/texts-en'
import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { createRenderStreamClient, ResourceMemory, type RenderStreamClient } from '@scenewire/render-stream-client'
import * as binding from '../core'
import { createJoin } from '../src/join'
import { SessionHost } from '../src/session-host'
import { panelMemory } from '../src/panel-place'
import * as choices from '../src/join/preferences'
import { core, live_sessions } from './test-core'
import { movingBackground, movingEffects, movingParticles } from '../src/moving-effects'

vi.mock('@scenewire/render-stream-client', async importOriginal => ({
  ...await importOriginal<typeof import('@scenewire/render-stream-client')>(),
  createRenderStreamClient: vi.fn(),
}))

const origin = 'https://fixture.example'
const offer = {
  sessionVersion: 1, minor: 1, players: true, aspect: true, gameId: 'fixture',
  streamVersions: [24], autoSeat: true, hostLobby: false,
  layers: [{ layer: 'C', fallback: 'Required', requires: ['stream'], features: [{ id: 'view', label: 'Live view' }] }],
}
const list = { revision: 1, nameEntry: true, players: [{ id: 'new', name: 'Alex', devices: 1, joinable: true }] }
let response: object | undefined
let offers: number
const sockets: Control[] = []
const relays: Control[] = []
const receivers: ReturnType<typeof receiver>[] = []
const receiver = () => ({ connect() {}, dispose: vi.fn(), setBackingScale: vi.fn(), stats: vi.fn((): { deferredPayloads?: number } => ({})) })
const control = (selector: string) => document.querySelector<HTMLButtonElement>(selector)!
const tick = (ms = 0) => vi.advanceTimersByTimeAsync(ms)
const options = (index: number) => vi.mocked(createRenderStreamClient).mock.calls[index][0]

class Control {
  static OPEN = 1
  readyState = Control.OPEN
  onopen!: () => void
  onclose!: (event?: { code: number; reason: string }) => void
  onmessage!: (event: { data: string }) => void
  sent: Record<string, unknown>[] = []
  constructor(_url: string, protocols?: string[]) { (protocols ? relays : sockets).push(this) }
  send(raw: string) { this.sent.push(JSON.parse(raw)) }
  close() { this.readyState = 3 }
  receive(record: object) {
    this.onmessage({ data: JSON.stringify({ viewGeneration: this.sent[0].viewGeneration, ...record }) })
  }
  stream(playerId = 'assigned', allowed = true, presentation = [640, 360]) {
    this.receive({ type: 'seat', seatId: 'one', playerId })
    this.receive({ type: 'access', allowed })
    const resourceBase = '/render-stream/' + 'a'.repeat(32)
    this.receive({ type: 'stream', presentationRevision: 7, descriptor: {
      protocol: 24, token: 'test', resourceBase, url: resourceBase + '/ws', presentation,
    } })
  }
}

beforeEach(() => {
  vi.clearAllMocks()
  vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout', 'requestAnimationFrame', 'cancelAnimationFrame'] })
  vi.stubGlobal('WebSocket', Control)
  vi.spyOn(binding, 'loadCore').mockResolvedValue(core)
  vi.spyOn(document, 'hasFocus').mockReturnValue(true)
  sockets.length = relays.length = receivers.length = offers = 0
  response = offer
  vi.stubGlobal('fetch', async (url: string) => {
    if (url.endsWith('/players.json')) return Response.json(list)
    offers++
    if (!response) throw new TypeError('Offline')
    return Response.json(response)
  })
  vi.mocked(createRenderStreamClient).mockImplementation(() => {
    const client = receiver()
    receivers.push(client)
    return client as unknown as RenderStreamClient
  })
  const html = readFileSync(join(import.meta.dirname, '../index.html'), 'utf8')
  document.body.replaceChildren(new DOMParser().parseFromString(html, 'text/html').querySelector('main')!)
  document.querySelector<HTMLInputElement>('#address')!.value = origin
  Object.assign(choices.preferences, { name: 'Alex', automatic: true, layer: 'C' })
})

afterEach(() => {
  window.dispatchEvent(new Event('pagehide'))
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
  vi.useRealTimers()
  expect(live_sessions()).toBe(0)
})

function open(index: number) {
  expect(sockets).toHaveLength(index + 1)
  const socket = sockets[index]
  socket.onopen()
  expect(socket.sent[0]).toMatchObject({ type: 'join', name: 'Alex' })
  return socket
}

async function play() {
  await createJoin(document.querySelector('form')!).start(origin)
  const first = open(0)
  expect(first.sent[0]).not.toHaveProperty('playerId')
  first.stream()
  options(0).onPresentation!([640, 360], 'first')
  return first
}

function resize(width: number, height: number) {
  vi.stubGlobal('innerWidth', width)
  vi.stubGlobal('innerHeight', height)
  window.dispatchEvent(new Event('resize'))
}

const updates = (socket: Control) => socket.sent.filter(m => m.type === 'aspect')

it('keeps picture and motion choices through a disconnect and takes edits made while reconnecting', async () => {
  const first = await play()
  const button = (name: string) => control(`[data-setting-key="shell:moving_${name}"] button`)
  const resolution = (scale: number) => control(`[data-setting-key="shell:picture_resolution"] button[data-value="${scale}"]`)
  control('.settings-button').click()
  await tick()
  expect(button('effects')).toBeNull()
  expect(options(0).backingScale).toBe(1)
  resolution(0.75).click()
  expect(receivers[0].setBackingScale).toHaveBeenLastCalledWith(0.75)
  button('particles').click()
  button('background').click()
  control('.panel-resume').click()
  first.onclose()
  await tick()
  control('.reconnect .settings-button').click()
  await tick()
  expect(resolution(0.75).getAttribute('aria-pressed')).toBe('true')
  resolution(0.5).click()
  expect(receivers[0].setBackingScale).toHaveBeenCalledTimes(1)
  expect(button('particles').getAttribute('aria-checked')).toBe('false')
  expect(button('background').getAttribute('aria-checked')).toBe('false')
  button('effects').click()
  open(1).stream()
  expect(options(1)).toMatchObject({ staticShaders: true, staticParticles: true, staticBackground: true, damageRedraw: true, backingScale: 0.5 })
  await tick()
  resolution(1).click()
  expect(receivers[1].setBackingScale).toHaveBeenLastCalledWith(1)
  for (const name of ['effects', 'particles', 'background']) button(name).click()
  options(1).onPresentation!([640, 360], 'second')
  await tick()
  expect([movingEffects.value, movingParticles.value, movingBackground.value]).toEqual([true, true, true])
})

it.each([true, false])('turns a reconnect cover and its settings only with a held picture (%s)', async held => {
  const touch = vi.spyOn(navigator, 'maxTouchPoints', 'get').mockReturnValue(1)
  const { innerWidth, innerHeight } = window
  try {
    resize(400, 889)
    await createJoin(document.querySelector('form')!).start(origin)
    const first = open(0)
    first.stream()
    if (held) options(0).onPresentation!([640, 360], 'first')
    first.onclose()
    await tick()
    const cover = control('.reconnect')
    expect(cover.classList.contains('sideways')).toBe(held)
    control('.reconnect .settings-button').click()
    await tick()
    const panel = control('#settings-panel')
    expect(!!panel.closest('.picture-layer.sideways')).toBe(held)
    expect(panel.classList.contains('wide')).toBe(held)
    resize(889, 400)
    await tick()
    expect(cover.classList.contains('sideways')).toBe(false)
    expect(!!panel.closest('.picture-layer.sideways')).toBe(false)
    expect(panel.classList.contains('wide')).toBe(true)
  } finally {
    touch.mockRestore()
    resize(innerWidth, innerHeight)
  }
})

it('reports the fitting box once after the last resize, including before the first draw', async () => {
  resize(2400, 1080)
  await createJoin(document.querySelector('form')!).start(origin)
  const first = open(0)
  expect(first.sent[0].aspect).toBe(2400 / 1080)
  resize(1080, 2200)
  await tick(399)
  resize(1080, 2400)
  first.stream()
  await tick(399)
  expect(updates(first)).toEqual([])
  await tick(1)
  expect(updates(first)).toEqual([{ type: 'aspect', aspect: 1080 / 2400, viewGeneration: 1 }])
  options(0).onPresentation!([640, 360], 'first')
  resize(540, 1200)
  await tick(400)
  resize(540, 1080)
  await tick(399)
  resize(540, 1200)
  await tick(400)
  expect(updates(first)).toHaveLength(1)
})

it('waits for the stream when the box has already settled, even without access', async () => {
  resize(0, 0)
  await createJoin(document.querySelector('form')!).start(origin)
  const first = open(0)
  expect(first.sent[0]).not.toHaveProperty('aspect')
  resize(800, 600)
  await tick(401)
  expect(updates(first)).toEqual([])
  first.stream('assigned', false)
  expect(updates(first)).toEqual([{ type: 'aspect', aspect: 800 / 600, viewGeneration: 1 }])
})

it('drops pending changes outside the limits and accepts both endpoints', async () => {
  resize(100, 401)
  const first = await play()
  expect(first.sent[0]).not.toHaveProperty('aspect')
  for (const [width, height] of [[100, 400], [500, 100], [501, 100], [100, 401], [100, 0]]) {
    resize(640, 480)
    await tick(399)
    resize(width, height)
    await tick(400)
  }
  expect(updates(first).map(m => m.aspect)).toEqual([0.25, 5])
})

it('ignores settings and the keyboard, then follows the window again', async () => {
  resize(1080, 2400)
  const first = await play()
  control('[aria-label=Settings]').click()
  await tick()
  const field = document.createElement('input')
  field.type = 'text'
  control('#settings-panel').append(field)
  field.focus()
  resize(1080, 1500)
  await tick(500)
  field.blur()
  resize(1080, 2400)
  await tick(500)
  expect(updates(first)).toEqual([])
  field.focus()
  resize(1080, 2300)
  field.blur()
  await tick(400)
  expect(updates(first).map(m => m.aspect)).toEqual([1080 / 2300])
})

async function joinAfterEdit(height: number) {
  resize(1080, 2400)
  choices.preferences.automatic = false
  const form = document.querySelector('form')!
  await createJoin(form).start(origin)
  const player = control('#player')
  player.focus()
  resize(1080, height)
  form.requestSubmit()
  player.blur()
  await tick(250)
  const first = open(0)
  first.stream()
  return first
}

it('joins with the uncovered box while the name keyboard is closing', async () => {
  const first = await joinAfterEdit(1500)
  expect(first.sent[0].aspect).toBe(1080 / 2400)
  await tick(200)
  resize(1080, 2400)
  await tick(500)
  expect(updates(first)).toEqual([])
})

it('allows a persistent resize from the name edit to settle starting at join', async () => {
  const first = await joinAfterEdit(2200)
  expect(first.sent[0].aspect).toBe(1080 / 2400)
  await tick(399)
  expect(updates(first)).toEqual([])
  await tick(1)
  expect(updates(first).map(m => m.aspect)).toEqual([1080 / 2200])
})

it('keeps the uncovered box across attempts during a text edit', async () => {
  resize(1080, 2400)
  const first = await play()
  control('[aria-label=Settings]').click()
  await tick()
  control('[data-tab=controls]').click()
  await tick()
  const field = control('#settings-panel input[type=text]')
  field.focus()
  resize(1080, 1500)
  first.receive({ type: 'ending', reason: 'presentation' })
  await tick()
  expect(document.activeElement).toBe(field)
  const next = open(1)
  expect(next.sent[0].aspect).toBe(1080 / 2400)
  next.stream()
  field.blur()
  resize(1080, 2400)
  await tick(500)
  expect(updates(next)).toEqual([])
})

it.each(['blur', 'focus retained', 'silent resize'])('waits for the keyboard after rotation with %s', async mode => {
  resize(1080, 2400)
  const first = await play()
  control('[aria-label=Settings]').click()
  await tick()
  control('[data-tab=controls]').click()
  await tick()
  const field = control('#settings-panel input[type=text]')
  field.focus()
  resize(1080, 1500)
  resize(2400, 700)
  await tick(500)
  expect(updates(first)).toEqual([])
  first.receive({ type: 'ending', reason: 'presentation' })
  await tick()
  const next = open(1)
  expect(next.sent[0].aspect).toBe(1080 / 2400)
  next.stream()
  await tick(500)
  expect(document.activeElement).toBe(field)
  if (mode !== 'focus retained') field.blur()
  if (mode === 'silent resize') {
    vi.stubGlobal('innerHeight', 1080)
    await tick(400)
    expect(updates(next)).toEqual([])
  } else resize(2400, 1080)
  await tick(399)
  expect(updates(next)).toEqual([])
  await tick(1)
  expect(updates(next).map(m => m.aspect)).toEqual([2400 / 1080])
})

it('discards a waiting change and samples again at the next join', async () => {
  resize(1280, 720)
  const first = await play()
  resize(1024, 768)
  await tick(399)
  first.receive({ type: 'ending', reason: 'presentation' })
  await tick()
  vi.stubGlobal('innerWidth', 1600)
  vi.stubGlobal('innerHeight', 1000)
  const next = open(1)
  expect(next.sent[0].aspect).toBe(1.6)
  next.stream()
  await tick(500)
  expect(updates(first)).toEqual([])
  expect(updates(next)).toEqual([])
  vi.stubGlobal('innerHeight', 800)
  document.dispatchEvent(new Event('fullscreenchange'))
  await tick(400)
  expect(updates(next)).toEqual([{ type: 'aspect', aspect: 2, viewGeneration: 2 }])
})

it('does not report a box without negotiation', async () => {
  response = { ...offer, aspect: false }
  const first = await play()
  expect(first.sent[0]).not.toHaveProperty('aspect')
  resize(1080, 2400)
  await tick(500)
  expect(updates(first)).toEqual([])
})

function openRelay() {
  const { transport, endpoint } = options(0)
  const close = vi.fn()
  transport!(endpoint, 'render-stream.24', { open() {}, message() {}, close })
  expect(relays).toHaveLength(1)
  return close
}

it.each([[4000, 'reload'], [4001, 'presentation']] as const)('forwards relay close %i %s to the receiver', async (code, reason) => {
  await play()
  const close = openRelay()
  relays[0].onclose({ code, reason })
  await tick()
  expect(close).toHaveBeenCalledExactlyOnceWith(code, reason)
  expect(sockets).toHaveLength(1)
})

it.each([
  { reason: 'lost control' },
  { reason: 'host reload' },
  { reason: 'ending first', signal: 'size', endingFirst: true },
  { reason: 'size first', signal: 'size', endingFirst: false },
  { reason: 'ending before relay close', signal: 'close', endingFirst: true },
  { reason: 'relay close before ending', signal: 'close', endingFirst: false },
])('keeps a picture and blocks input throughout $reason', async ({ reason, signal, endingFirst }) => {
  const presentation = signal !== undefined
  const first = await play()
  const inputs = () => sockets.flatMap(socket => socket.sent.filter(message => message.type === 'input'))
  const press = () => document.body.dispatchEvent(new KeyboardEvent('keydown', { code: 'KeyX', bubbles: true }))
  press()
  expect(inputs()).toHaveLength(1)
  let blank = 0
  let frames = 0
  const drawn = new Set([options(0).canvas])
  function sample() {
    frames++
    if (![...drawn].some(canvas => canvas.isConnected && !canvas.closest('[hidden], [style*="visibility: hidden"]'))) blank++
    press()
    requestAnimationFrame(sample)
  }
  requestAnimationFrame(sample)
  if (presentation) {
    const close = signal === 'close' ? openRelay() : undefined
    const ending = () => first.receive({ type: 'ending', reason: 'presentation' })
    const resized = () => close ? relays[0].onclose({ code: 4000, reason: 'presentation' })
      : options(0).onPresentation!([800, 360], 'first')
    const [before, after] = endingFirst ? [ending, resized] : [resized, ending]
    before()
    await tick()
    expect(sockets).toHaveLength(2)
    after()
    if (close) expect(close).not.toHaveBeenCalled()
  } else if (reason === 'host reload') options(0).onStatus!({ kind: 'ended' })
  else first.onclose()
  await tick()
  expect(first.readyState).toBe(3)
  expect(receivers[0].dispose).not.toHaveBeenCalled()
  const next = open(1)
  expect(next.sent[0]).toMatchObject({ playerId: 'assigned', viewGeneration: 2 })
  const replacement: [number, number] = presentation ? [800, 360] : [640, 360]
  next.stream('replacement', true, replacement)
  const delay = presentation ? 4000 : 500
  await tick(delay - 1)
  expect(document.querySelector('.reconnect')!.textContent).toBe('')
  expect(document.querySelector('.reconnect.dimmed')).toBeNull()
  await tick(1)
  expect(document.querySelector('.reconnect')!.textContent).toContain('Reconnecting…')
  expect(receivers[0].dispose).not.toHaveBeenCalled()
  expect(inputs()).toHaveLength(1)
  drawn.add(options(1).canvas)
  options(1).onPresentation!(replacement, 'next')
  await tick(32)
  expect(frames).toBeGreaterThan(30)
  expect(blank).toBe(0)
  if (signal === 'close') expect(relays).toHaveLength(1)
  expect(receivers[0].dispose).toHaveBeenCalledOnce()
  expect(options(0).canvas.isConnected).toBe(false)
  expect(document.querySelector('.reconnect')).toBeNull()
  expect(inputs()).toHaveLength(2)
  expect(next.sent.at(-1)).toMatchObject({ type: 'input' })
  next.onclose()
  await tick()
  expect(open(2).sent[0]).toMatchObject({ playerId: 'replacement' })
})

it.each(['change of shape', 'lost connection'])('gives the receiver after a %s the same resource memory', async cause => {
  const first = await play()
  const memory = options(0).resourceMemory
  expect(memory).toBeInstanceOf(ResourceMemory)
  expect(memory).toMatchObject({ maxBytes: 128 * 1024 * 1024 })
  if (cause === 'lost connection') first.onclose()
  else first.receive({ type: 'ending', reason: 'presentation' })
  await tick()
  open(1).stream('second')
  expect(options(1).resourceMemory).toBe(memory)
})

it('keeps the original picture if the replacement changes size before its first matching draw', async () => {
  const first = await play()
  first.receive({ type: 'ending', reason: 'presentation' })
  await tick()
  open(1).stream('second')
  options(1).onPresentation!([800, 360], 'second')
  await tick()
  const next = open(2)
  expect(next.sent[0].playerId).toBe('second')
  expect(receivers[0].dispose).not.toHaveBeenCalled()
  expect(receivers[1].dispose).toHaveBeenCalledOnce()
  expect(options(0).canvas.isConnected).toBe(true)
  next.stream('third', true, [800, 360])
  options(2).onPresentation!([800, 360], 'third')
  expect(receivers[0].dispose).toHaveBeenCalledOnce()
  expect(options(2).canvas.isConnected).toBe(true)
})

// A change of the screen's shape, up to a first draw of the new picture that misses images.
async function returnLoading(drawnAfter = 0) {
  const first = await play()
  first.receive({ type: 'ending', reason: 'presentation' })
  await tick()
  const next = open(1)
  next.receive({ type: 'attempt', attemptId: 'second' })
  next.stream('second')
  await tick(drawnAfter)
  receivers[1].stats.mockReturnValue({ deferredPayloads: 2 })
  options(1).onPresentation!([640, 360], 'second')
  await tick()
  return next
}

/** A late image drew again. */
function lateImage(index: number, left?: number) {
  receivers[index].stats.mockReturnValue({ deferredPayloads: left })
  options(index).pacingObserver!.onPresent?.({ seqs: [], newestSeq: 1, tMs: 1 })
  return tick()
}

/** What the host is told of this attempt's picture. */
const receipts = (socket: Control) => socket.sent.filter(m => m.type === 'firstFrame')
const hidden = (index: number) => Boolean(options(index).canvas.closest('[style*="visibility: hidden"]'))
const inputs = () => sockets.flatMap(socket => socket.sent.filter(message => message.type === 'input'))
const press = () => document.body.dispatchEvent(new KeyboardEvent('keydown', { code: 'KeyX', bubbles: true }))

it('shows the returned picture only once its images are there', async () => {
  const next = await returnLoading()
  const waits = () => {
    press()
    expect(inputs()).toHaveLength(0)
    expect(receipts(next)).toEqual([])
    expect(receivers[0].dispose).not.toHaveBeenCalled()
    expect(options(0).canvas.isConnected).toBe(true)
    expect(hidden(1)).toBe(true)
  }
  waits()
  await lateImage(1, 1)
  waits()
  await lateImage(1)
  expect(receipts(next)).toHaveLength(1)
  expect(receivers[0].dispose).toHaveBeenCalledOnce()
  expect(hidden(1)).toBe(false)
  press()
  expect(inputs()).toHaveLength(1)
  expect(options(1).pacingObserver!.onPresent).toBeUndefined()
  await tick(5000)
  expect(receipts(next)).toHaveLength(1)
})

it('shows the returned picture 2 s after its first draw, also in a hidden page', async () => {
  const next = await returnLoading()
  vi.spyOn(document, 'hidden', 'get').mockReturnValue(true)
  await tick(1999)
  expect(receipts(next)).toEqual([])
  expect(receivers[0].dispose).not.toHaveBeenCalled()
  await tick(1)
  expect(receipts(next)).toHaveLength(1)
  expect(receivers[0].dispose).toHaveBeenCalledOnce()
  expect(hidden(1)).toBe(false)
  expect(options(1).pacingObserver!.onPresent).toBeUndefined()
  expect(document.querySelector('.reconnect')).toBeNull()
})

it.each(['a first join', 'a return after a drop before any picture'])('does not wait for images on %s', async kind => {
  await createJoin(document.querySelector('form')!).start(origin)
  let socket = open(0)
  let index = 0
  socket.receive({ type: 'attempt', attemptId: 'first' })
  socket.stream()
  if (kind !== 'a first join') {
    socket.onclose()
    await tick()
    socket = open(index = 1)
    socket.receive({ type: 'attempt', attemptId: 'second' })
    socket.stream()
  }
  receivers[index].stats.mockReturnValue({ deferredPayloads: 2 })
  options(index).onPresentation!([640, 360], 'view')
  expect(receipts(socket)).toHaveLength(1)
  expect(hidden(index)).toBe(false)
  expect(options(index).pacingObserver!.onPresent).toBeUndefined()
})

it('ends the wait for images when the player leaves', async () => {
  // Late enough for the cover, which holds Leave, to come during the wait.
  const next = await returnLoading(2500)
  await tick(1500)
  expect(receipts(next)).toEqual([])
  control('.reconnect .leave').click()
  expect(receivers[0].dispose).toHaveBeenCalledOnce()
  expect(receivers[1].dispose).toHaveBeenCalledOnce()
  await tick(5000)
  await lateImage(1)
  expect(receipts(next)).toEqual([])
  expect(vi.getTimerCount()).toBe(0)
})

it.each(['change of shape', 'lost connection'])('keeps the old picture through another %s during the wait', async cause => {
  const next = await returnLoading()
  await tick(1000)
  if (cause === 'change of shape') options(1).onPresentation!([800, 360], 'second')
  else next.onclose()
  await tick(500)
  const third = open(2)
  await tick(5000)
  await lateImage(1)
  expect(receipts(next)).toEqual([])
  expect(receivers[1].dispose).toHaveBeenCalledOnce()
  expect(receivers[0].dispose).not.toHaveBeenCalled()
  expect(options(0).canvas.isConnected).toBe(true)
  third.receive({ type: 'attempt', attemptId: 'third' })
  third.stream('third')
  options(2).onPresentation!([640, 360], 'third')
  await tick()
  expect(receipts(third)).toHaveLength(1)
  expect(receivers[0].dispose).toHaveBeenCalledOnce()
})

it('keeps the old picture when a drawn change of shape needs no more images', async () => {
  const next = await returnLoading()
  // The receiver queues the new size before it reports the same draw.
  receivers[1].stats.mockReturnValue({ deferredPayloads: 0 })
  queueMicrotask(() => options(1).onPresentation!([800, 360], 'second'))
  options(1).pacingObserver!.onPresent!({ seqs: [2], newestSeq: 2, tMs: 0 })
  await tick()
  expect(receipts(next)).toEqual([])
  expect(receivers[0].dispose).not.toHaveBeenCalled()
  expect(options(0).canvas.isConnected).toBe(true)
})

it.each(['name-unknown', 'place-taken'])('tries the last name once before selection on %s', async code => {
  const first = await play()
  first.onclose()
  await tick()
  const second = open(1)
  expect(second.sent[0]).toMatchObject({ playerId: 'assigned' })
  second.receive({ type: 'denied', code: 'place-taken', text: 'Place taken.' })
  await tick()
  const third = open(2)
  expect(third.sent[0]).not.toHaveProperty('playerId')
  third.receive({ type: 'seat', seatId: 'one', playerId: 'reassigned' })
  third.receive({ type: 'denied', code, text: 'Choose another player.' })
  await tick(3000)
  expect(sockets).toHaveLength(3)
  expect(document.querySelector('.join-notice')).toBeNull()
  expect(document.body.textContent).not.toContain('Choose another player.')
  expect(control('#players button').textContent).toBe('Alex')
  expect(receivers[0].dispose).toHaveBeenCalledOnce()
})

it('recovers by name when the host no longer offers player selection', async () => {
  const first = await play()
  response = { ...offer, players: false }
  first.onclose()
  await tick()
  expect(open(1).sent[0]).not.toHaveProperty('playerId')
})

it('backs off on lost offers and failed sockets, then returns to the host after 30 seconds', async () => {
  const first = await play()
  response = undefined
  first.onclose()
  await tick()
  expect(offers).toBe(2)
  await tick(499)
  expect(offers).toBe(2)
  response = offer
  await tick(1)
  open(1).onclose()
  for (const pause of [1000, 2000, 2000]) {
    const before = offers
    await tick(pause - 1)
    expect(offers).toBe(before)
    await tick(1)
    expect(offers).toBe(before + 1)
    if (offers < 6) open(sockets.length - 1).onclose()
  }
  const stalled = open(4)
  await tick(24499)
  expect(receivers[0].dispose).not.toHaveBeenCalled()
  await tick(1)
  expect(stalled.readyState).toBe(3)
  expect(receivers[0].dispose).toHaveBeenCalledOnce()
  expect(document.querySelector('output')!.textContent).toMatch(/reconnect/i)
  expect(control('#action button').textContent).toBe('Try again')
  control('#action button').click()
  await tick()
  expect(open(5).sent[0]).toMatchObject({ playerId: 'assigned' })
})

it('waits for access to return and retries the same player without losing the picture', async () => {
  const first = await play()
  const refusal = { code: 'access-off', text: 'Access disabled.' }
  first.onclose()
  await tick()
  open(1).receive({ type: 'denied', ...refusal })
  response = { ...offer, autoSeat: false, refusal }
  await tick(3999)
  expect(offers).toBe(3)
  expect(document.querySelector('.reconnect')?.textContent).toContain(english['join.access_off'])
  expect(receivers[0].dispose).not.toHaveBeenCalled()
  response = offer
  await tick(1)
  expect(open(2).sent[0]).toMatchObject({ playerId: 'assigned' })
})

it('keeps the access retry interval across a failed offer with a retained picture', async () => {
  const first = await play()
  const refusal = { code: 'access-off', text: 'Access disabled.' }
  response = { ...offer, autoSeat: false, refusal }
  first.onclose()
  await tick()
  response = undefined
  await tick(2000)
  response = offer
  await tick(1999)
  expect(offers).toBe(3)
  expect(document.querySelector('.reconnect')?.textContent).toContain(english['join.access_off'])
  await tick(1)
  expect(open(1).sent[0]).toMatchObject({ playerId: 'assigned' })
})

it.each(['retry delay', 'pending picture'])('can leave during a %s without another automatic join', async phase => {
  const first = await play()
  if (phase === 'retry delay') response = undefined
  first.onclose()
  await tick()
  if (phase === 'pending picture') {
    open(1).stream()
    await tick(500)
    control('.reconnect .leave').click()
  } else {
    control('.reconnect .settings-button').click()
    await tick()
    expect(document.querySelector('#settings-panel')).not.toBeNull()
    expect(document.querySelector('.stats-strip, .connection-warning')).toBeNull()
    control('.panel-resume').click()
    await tick()
    expect(document.activeElement).toBe(control('.reconnect .settings-button'))
    control('.reconnect .settings-button').click()
    await tick()
    control('#settings-panel .leave').click()
  }
  await tick(31000)
  expect(offers).toBe(2)
  expect(document.querySelector('.reconnect')).toBeNull()
  expect(document.querySelector('output')!.textContent).toBe('Left session.')
  expect(receivers.every(client => client.dispose.mock.calls.length === 1)).toBe(true)
})

it('changes layer while playing and keeps the assigned player and picture until the new draw', async () => {
  const first = await play()
  choices.preferences.name = 'New name'
  choices.preferences.layer = 'B'
  await tick()
  expect(first.sent.at(-1)).toMatchObject({ type: 'leave' })
  expect(receivers[0].dispose).not.toHaveBeenCalled()
  const next = open(1)
  expect(next.sent[0]).toMatchObject({ playerId: 'assigned' })
  next.stream()
  options(1).onPresentation!([640, 360], 'second')
  expect(receivers[0].dispose).toHaveBeenCalledOnce()
})

it('shows progress over the held picture and gives a dropped attempt a fresh silence deadline', async () => {
  const first = await play()
  first.onclose()
  await tick(25000)
  const next = open(1)
  next.receive({ type: 'progress', text: 'Preparing the picture.' })
  await tick(10000)
  expect(document.querySelector('.reconnect strong')?.textContent).toBe('Preparing the picture.')
  expect(receivers[0].dispose).not.toHaveBeenCalled()
  next.onclose()
  response = undefined
  await tick(29999)
  expect(document.querySelector('.reconnect strong')?.textContent).toBe('Reconnecting…')
  await tick(1)
  expect(control('#action button').textContent).toBe('Try again')
})

it('limits repeated progress to 120 seconds from control start', async () => {
  const first = await play()
  first.onclose()
  await tick()
  const next = open(1)
  next.receive({ type: 'progress', text: 'Starting.' })
  await tick(500)
  expect(document.querySelector('.reconnect strong')?.textContent).toBe('Starting.')
  await tick(90000)
  next.receive({ type: 'progress', text: 'Still starting.' })
  await tick(29499)
  expect(next.readyState).toBe(Control.OPEN)
  await tick(1)
  expect(next.readyState).toBe(3)
  await tick(500)
  expect(open(2).sent[0]).toMatchObject({ playerId: 'assigned' })
})

it('gives a late stream 30 seconds for its first picture, then starts a fresh silence deadline', async () => {
  const first = await play()
  first.onclose()
  await tick(29000)
  const next = open(1)
  next.stream()
  await tick(29999)
  expect(next.readyState).toBe(Control.OPEN)
  await tick(1)
  expect(next.readyState).toBe(3)
  expect(receivers[1].dispose).toHaveBeenCalledOnce()
  response = undefined
  await tick(29999)
  expect(receivers[0].dispose).not.toHaveBeenCalled()
  await tick(1)
  expect(control('#action button').textContent).toBe('Try again')
})

it('uses the changed layer when the socket drops before the settings close', async () => {
  const start = vi.spyOn(SessionHost.prototype, 'start')
  const first = await play()
  control('.shell .settings-button').click()
  await tick()
  control('[data-setting-key="shell:join-extra"] [role=switch]').click()
  first.onclose()
  await tick()
  expect(start.mock.calls.map(call => call[3])).toEqual(['C', 'B'])
  expect(open(1).sent[0]).toMatchObject({ playerId: 'assigned' })
})

it('keeps the host settings place separate when the device panel opens between sessions', async () => {
  const memory = panelMemory(origin)
  const place = { tab: 'controls', row: 'shell:join-automatic', scroll: 10, extent: '400x300' }
  memory.left = { ...place }
  const join = createJoin(document.querySelector('form')!)
  join.openSettings()
  await tick()
  control('[data-tab=controls]').click()
  await tick()
  control('#settings-panel input[type=text]').focus()
  control('.panel-resume').click()
  await tick()
  expect(panelMemory(origin).left).toEqual(place)
})

it.each(['reconnecting', 'host-error', 'control'])('tries again by itself when the first picture is lost to %s', async loss => {
  await createJoin(document.querySelector('form')!).start(origin)
  const first = open(0)
  first.stream()
  if (loss === 'control') first.onclose()
  else options(0).onStatus!(loss === 'reconnecting' ? { kind: loss, attempt: 1, inMs: 1000 }
    : { kind: 'failed', reason: 'host-error', detail: 'send queue limit' })
  await tick()
  expect(control('.reconnect').textContent).toContain(english['session.reconnecting'])
  const second = open(1)
  expect(second.sent[0]).toMatchObject({ playerId: 'assigned' })
  // A second loss waits before the next try.
  second.stream()
  second.onclose()
  await tick(499)
  expect(sockets).toHaveLength(2)
  await tick(1)
  const third = open(2)
  expect(control('.reconnect').textContent).toContain(english['session.reconnecting'])
  third.stream()
  options(2).onPresentation!([640, 360], 'third')
  await tick()
  expect(document.querySelector('.reconnect')).toBeNull()
  expect(document.querySelector('form')!.parentElement!.hidden).toBe(true)
})

it.each([true, false])('ends the join when early losses go on (first picture late: %s)', async late => {
  await createJoin(document.querySelector('form')!).start(origin)
  const joins = late ? 2 : 6
  for (let i = 0; i < joins; i++) {
    const socket = open(i)
    socket.stream()
    if (late && i) await tick(30_000)
    else socket.onclose()
    await tick(i < joins - 1 ? 2000 : 0)
  }
  await tick(60_000)
  expect(sockets).toHaveLength(joins)
  expect(document.querySelector('.reconnect')).toBeNull()
  expect(document.querySelector('output')!.textContent).toBe(english['session.ended'])
})

it('returns to the host after 30 seconds without an answer to an early loss', async () => {
  await createJoin(document.querySelector('form')!).start(origin)
  const first = open(0)
  first.stream()
  response = undefined
  first.onclose()
  await tick(30_000)
  expect(sockets).toHaveLength(1)
  expect(document.querySelector('output')!.textContent).toBe(english['session.reconnect_failed'])
  expect(control('#action button').textContent).toBe('Try again')
})

it.each([true, false])('asks for local network access only if the host was never reached (reached %s)', async reached => {
  await createJoin(document.querySelector('form')!).start('http://192.168.1.5:13337')
  if (reached) open(0)
  sockets[0].onclose()
  await tick()
  expect(sockets).toHaveLength(1)
  expect(document.querySelector('output')!.textContent).toBe(english[reached ? 'session.ended' : 'join.local_help'])
})

it('ends an unanswered initial join 30 seconds after starting control', async () => {
  await createJoin(document.querySelector('form')!).start(origin)
  const first = open(0)
  await tick(29999)
  expect(first.readyState).toBe(Control.OPEN)
  await tick(1)
  expect(first.readyState).toBe(3)
  expect(control('#action button').textContent).toBe('Connect')
})

it('replaces the progress deadline with a full picture deadline and clears it on drawing', async () => {
  const first = await play()
  first.onclose()
  await tick()
  const next = open(1)
  next.receive({ type: 'progress', text: 'Starting.' })
  await tick(119000)
  next.stream()
  await tick(29999)
  expect(next.readyState).toBe(Control.OPEN)
  options(1).onPresentation!([640, 360], 'next')
  await tick(30000)
  expect(next.readyState).toBe(Control.OPEN)
  expect(receivers[0].dispose).toHaveBeenCalledOnce()
  expect(receivers[1].dispose).not.toHaveBeenCalled()
})

const olderPage = '/old/Player_1'
const olderButton = () => document.querySelector<HTMLButtonElement>('output + button.other-page')
const olderLink = () => document.querySelector<HTMLAnchorElement>('[data-group=advanced] .setting-row:last-child a')

it.each([undefined, olderPage])('keeps the picture and retries a missing seat with otherPage %s', async otherPage => {
  response = { ...offer, otherPage: '/previous' }
  const first = await play()
  response = { ...offer, autoSeat: false, otherPage }
  first.onclose()
  await tick(499)
  expect(offers).toBe(2)
  expect(receivers[0].dispose).not.toHaveBeenCalled()
  control('.reconnect .settings-button').click()
  await tick()
  document.querySelector<HTMLButtonElement>('[data-tab=advanced]')?.click()
  await tick()
  expect(olderLink()?.href).toBe(otherPage && origin + otherPage)
  control('.panel-resume').click()
  response = offer
  await tick(1)
  expect(open(1).sent[0]).toMatchObject({ playerId: 'assigned' })
  expect(receivers[0].dispose).not.toHaveBeenCalled()
})

it.each([undefined, olderPage])('keeps polling for access through a missing seat with otherPage %s', async otherPage => {
  const refusal = { code: 'access-off', text: 'Access disabled.' }
  response = { ...offer, autoSeat: false, refusal }
  await createJoin(document.querySelector('form')!).start(origin)
  response = { ...offer, autoSeat: false, otherPage }
  await tick(3999)
  expect(offers).toBe(2)
  expect(document.querySelector('output')!.textContent).toBe(english['join.access_off'])
  response = offer
  await tick(1)
  open(0)
})

it('stops recovery on host refusal text even for an unknown code', async () => {
  const first = await play()
  const refusal = { code: 'unknown-reason', text: 'Cannot join now.' }
  response = { ...offer, autoSeat: false, otherPage: olderPage, refusal }
  first.onclose()
  await tick(3000)
  expect(offers).toBe(2)
  expect(document.querySelector('output')!.textContent).toBe(refusal.text)
  expect(receivers[0].dispose).toHaveBeenCalledOnce()
})

it('opens the older page only on request from Advanced before and during play', async () => {
  response = { ...offer, otherPage: olderPage }
  choices.preferences.automatic = false
  const join = createJoin(document.querySelector('form')!)
  await join.start(origin)
  for (const gear of ['.entry-gear', '.shell .settings-button']) {
    control(gear).click()
    await tick()
    document.querySelector<HTMLButtonElement>('[data-tab=advanced]')?.click()
    await tick()
    expect(olderLink()?.textContent).toBe('Open the older page')
    expect(olderLink()?.href).toBe(origin + olderPage)
    expect(olderLink()?.target).toBe('_self')
    expect(olderButton()).toBeNull()
    control('.panel-resume').click()
    await tick()
    if (!sockets.length) {
      control('#action button').click()
      open(0).stream()
      options(0).onPresentation!([640, 360], 'first')
      await tick()
    }
  }
})

it.each(['offer', 'denied', 'timeout', 'no-webgl2'])('offers the host path when the picture fails at %s', async failure => {
  const refusal = { code: 'picture-unsupported', text: 'Cannot stream.' }
  const assign = vi.spyOn(location, 'assign').mockImplementation(() => {})
  response = { ...offer, otherPage: olderPage, ...failure === 'offer' ? { autoSeat: false, refusal } : {} }
  const join = createJoin(document.querySelector('form')!)
  await join.start(origin)
  if (failure === 'denied') open(0).receive({ type: 'denied', ...refusal })
  if (failure === 'timeout' || failure === 'no-webgl2') {
    open(0).stream()
    if (failure === 'timeout') {
      await tick(29999)
      expect(olderButton()).toBeNull()
      await tick(1)
    } else {
      options(0).onStatus!({ kind: 'failed', reason: 'no-webgl2', detail: '' })
      await tick()
    }
  }
  expect(document.querySelector('output')!.textContent).toContain(
    failure === 'timeout' ? 'picture' : failure === 'no-webgl2' ? 'WebGL 2' : english['join.picture_unsupported'])
  expect(olderButton()?.textContent).toBe('Open the older page')
  await tick(31000)
  expect(offers).toBe(1)
  expect(assign).not.toHaveBeenCalled()
  olderButton()!.click()
  expect(assign).toHaveBeenCalledExactlyOnceWith(origin + olderPage)
  join.reset()
  expect(olderButton()).toBeNull()
  join.openSettings()
  await tick()
  expect(olderLink()).toBeNull()
})

it.each([undefined, '//elsewhere', olderPage])('stops recovery on no-webgl2 with otherPage %s', async otherPage => {
  response = { ...offer, otherPage: olderPage }
  const first = await play()
  response = { ...offer, otherPage }
  first.onclose()
  await tick()
  open(1).stream()
  options(1).onStatus!({ kind: 'failed', reason: 'no-webgl2', detail: '' })
  await tick(31000)
  expect(offers).toBe(2)
  expect(document.querySelector('output')!.textContent).toContain('WebGL 2')
  expect(Boolean(olderButton())).toBe(otherPage === olderPage)
  expect(receivers.every(client => client.dispose.mock.calls.length === 1)).toBe(true)
})

it('keeps the link in Advanced on a seat refusal without a picture failure', async () => {
  response = { ...offer, autoSeat: false, otherPage: olderPage }
  const join = createJoin(document.querySelector('form')!)
  await join.start(origin)
  expect(document.querySelector('output')!.textContent).toContain('seat choice')
  expect(olderButton()).toBeNull()
  join.openSettings()
  await tick()
  expect(olderLink()?.href).toBe(origin + olderPage)
})
