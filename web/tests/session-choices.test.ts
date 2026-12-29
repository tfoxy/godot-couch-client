// The player's choices of a session profile: kept on the device per game, and
// sent to a host with a session minor.
import { nextTick } from 'vue'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { createRenderStreamClient, type RenderStreamClient } from '@scenewire/render-stream-client'
import { HeldSettings } from '../src/held-settings'
import { loadChoices, rememberChoices } from '../src/player-choices'
import { play } from '../src/session'
import { SessionHost } from '../src/session-host'
import { playerDevice, SessionProfile } from '../src/session-profile'
import { WasmSession } from '../src/wasm-session'
import { core, live_sessions } from './test-core'
import { WasmCoreAdapter } from '../src/wasm-core'
import { IntersectionDouble } from './intersection-double'

vi.mock('@scenewire/render-stream-client', async importOriginal => ({
  ...await importOriginal<typeof import('@scenewire/render-stream-client')>(),
  createRenderStreamClient: vi.fn(),
}))

const storageKey = 'couch-client.choices'
const definition = JSON.stringify({
  schema: 1, gestures: { peek: true, drag: true, scroll: true }, actions: [], seats: [],
  settings: [
    { key: 'refresh_rate', label: 'Frame limit', type: 'range', min: 15, max: 60, step: 5, default: 60,
      scope: 'seat', applies: 'live', deviceDefaults: { phone: 30 } },
    { key: 'freeze', label: 'Freeze animations', type: 'bool', default: false, scope: 'seat', applies: 'live' },
    { key: 'outlines', label: 'Outlines', type: 'bool', default: false, group: 'display', applies: 'live' },
    { key: 'shared', label: 'Shared', type: 'bool', default: false, scope: 'host', applies: 'live' },
    { key: 'native_flag', label: 'Native only', type: 'bool', default: false, scope: 'seat', applies: 'live',
      platforms: ['native'] },
  ],
  presets: [
    { id: 'all', label: 'All', values: { refresh_rate: 60, freeze: true, outlines: true, shared: true, native_flag: true } },
  ],
})
const hostValues = { refresh_rate: 60, freeze: false, shared: false }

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
  receive(record: object) { this.onmessage({ data: JSON.stringify({ viewGeneration: 1, ...record }) }) }
  close() { this.readyState = 3 }
}

let attempts: { leave(): void }[] = []
let sessions: { free(): void }[] = []

function endAttempts() {
  for (const attempt of attempts) attempt.leave()
  for (const session of sessions) session.free()
  attempts = []
  sessions = []
}

beforeEach(() => {
  localStorage.clear()
  vi.stubGlobal('WebSocket', Control)
  vi.stubGlobal('requestAnimationFrame', () => 1)
  vi.spyOn(document, 'hasFocus').mockReturnValue(true)
  IntersectionDouble.install()
})
afterEach(() => {
  endAttempts()
  Reflect.deleteProperty(navigator, 'userAgentData')
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
  expect(live_sessions()).toBe(0)
})

function onPhone(phone = true) {
  Object.defineProperty(navigator, 'userAgentData', { configurable: true, value: { mobile: phone } })
}

const element = <T extends HTMLElement = HTMLButtonElement>(selector: string) => document.querySelector<T>(selector)!
const row = (key: string) => document.querySelector<HTMLElement>(`[data-setting-key="${key}"]`)
const toggle = (key: string) => element(`[data-setting-key="${key}"] [role="switch"]`)
const on = (key: string) => toggle(key).getAttribute('aria-checked')
const rate = () => element('[data-setting-key="refresh_rate"] .range-control output').textContent
const sharedLine = () => document.querySelector('.shared-screen')?.textContent
const stored = (game = 'example') => loadChoices(game)
function store(values: object, game = 'example') {
  localStorage.setItem(storageKey, JSON.stringify([{ game, values: Object.entries(values) }]))
}

async function click(selector: string) {
  element(selector).click()
  await nextTick()
}
async function toggled(key: string) {
  toggle(key).click()
  await nextTick()
}
async function slide(value: number) {
  const slider = element<HTMLInputElement>('input[type="range"]')
  slider.value = String(value)
  slider.dispatchEvent(new Event('change'))
  await nextTick()
}

interface Join { minor?: number; game?: string; allowed?: boolean; data?: string }

function join({ minor = 1, game = 'example', allowed = true, data = definition }: Join = {}) {
  // A new join replaces the view before it.
  endAttempts()
  const session = core.createSession()
  sessions.push(session)
  const offer = JSON.stringify({
    sessionVersion: 1, gameId: game, streamVersions: [24], autoSeat: true, hostLobby: false,
    minor: minor || undefined,
    layers: [
      { layer: 'C', fallback: 'Required', requires: ['stream'], features: [{ id: 'view', label: 'Live view' }] },
      { layer: 'B', schema: 1, bytes: data.length, sha256: 'a'.repeat(64), fallback: 'Live view only',
        requires: ['profile', 'movement'], features: [{ id: 'controls', label: 'Controls' }] },
    ],
  })
  const negotiated = JSON.parse(session.call('session_start',
    JSON.stringify({ offer, installed: ['stream', 'profile', 'movement'] })))
  const profile = new SessionProfile(core, 1, data, false, negotiated.minor, negotiated.gameId)
  const receiver = { connect: vi.fn(), dispose: vi.fn(), cssToPresentation: (x: number, y: number) => ({ x, y }) }
  vi.mocked(createRenderStreamClient).mockReturnValue(receiver as unknown as RenderStreamClient)
  const attempt = play(core, session, new SessionHost('https://host.example'), 1, 'top-center',
    vi.fn(), vi.fn(), vi.fn())
  attempts.push(attempt)
  attempt.join('Alex', profile)
  const socket = Control.current
  socket.onopen()
  socket.receive({ type: 'seat', seatId: 'one' })
  if (allowed) socket.receive({ type: 'access', allowed: true })
  const resourceBase = '/render-stream/' + 'a'.repeat(32)
  return {
    socket, profile, attempt,
    records: () => socket.sent.filter(m => m.type === 'settings').map(m => m.values),
    async host(values: object, extra: object = {}) {
      socket.receive({ type: 'settings', values, ...extra })
      await nextTick()
    },
    async access(value: boolean) {
      socket.receive({ type: 'access', allowed: value })
      await nextTick()
    },
    async open() {
      socket.receive({ type: 'stream', presentationRevision: 7, descriptor: {
        protocol: 24, token: 'a'.repeat(64), resourceBase, url: resourceBase + '/ws', presentation: [1280, 720],
      } })
      vi.mocked(createRenderStreamClient).mock.lastCall![0].onPresentation!([1280, 720], 'view')
      await click('.settings-button')
      // The panel settles its page and focus over a few ticks.
      for (let turn = 0; turn < 3; turn++) await nextTick()
    },
  }
}

it('takes a finger for a phone, also on a tablet', () => {
  const coarse = (queries: Record<string, boolean>) => vi.stubGlobal('matchMedia',
    (query: string) => ({ matches: queries[query] === true }))
  const agent = vi.spyOn(navigator, 'userAgent', 'get')
  const is = (userAgent: string, pointers: Record<string, boolean>, mobile?: unknown) => {
    agent.mockReturnValue(userAgent)
    coarse(pointers)
    Object.defineProperty(navigator, 'userAgentData', { configurable: true, value: mobile === undefined ? undefined : { mobile } })
    return playerDevice()
  }
  const mouse = { '(any-pointer: fine)': true }
  const finger = { '(any-pointer: coarse)': true }
  expect(is('Desktop', mouse)).toBe('computer')
  expect(is('Desktop', { ...mouse, ...finger })).toBe('computer')
  expect(is('Desktop', finger)).toBe('phone')
  expect(is('Desktop', finger, false)).toBe('phone')
  expect(is('Desktop', mouse, true)).toBe('phone')
  expect(is('Mozilla (Android) Mobi', mouse, false)).toBe('computer')
  for (const name of ['Mobi', 'Android', 'iPhone', 'iPad', 'iPod'])
    expect(is(`Mozilla (${name})`, mouse), name).toBe('phone')
})

it('shows a record that arrives before the stream', async () => {
  const run = join()
  await run.host({ refresh_rate: 25, freeze: true, shared: true }, { unavailable: ['outlines'], sharedScreen: true })
  await run.open()
  expect([rate(), on('freeze'), on('shared'), row('outlines')]).toEqual(['25', 'true', 'true', null])
  expect(sharedLine()).toBe('Your settings also change the shared screen.')
})

it('sends a phone default once, and nothing from a computer', async () => {
  onPhone()
  const phone = join()
  await phone.host(hostValues)
  await phone.host(hostValues)
  expect(phone.records()).toEqual([{ refresh_rate: 30 }])
  await phone.open()
  // The later record is the host's word.
  expect(rate()).toBe('60')
  expect(stored()).toBeNull()

  onPhone(false)
  const computer = join()
  await computer.host(hostValues)
  expect(computer.records()).toEqual([])
})

it('sends a stored choice once, over the phone default', async () => {
  onPhone()
  store({ refresh_rate: 45 })
  const run = join()
  await run.host(hostValues)
  await run.host(hostValues)
  expect(run.records()).toEqual([{ refresh_rate: 45 }])
})

it('takes the settings of a screen in use and keeps the device’s choices for the next join', async () => {
  onPhone()
  store({ refresh_rate: 45 })
  const before = localStorage.getItem(storageKey)
  const run = join({ allowed: false })
  await run.host(hostValues, { inUse: true, sharedScreen: true })
  await run.access(true)
  await run.open()
  expect(run.records()).toEqual([])
  expect([rate(), on('freeze')]).toEqual(['60', 'false'])
  expect(localStorage.getItem(storageKey)).toBe(before)

  await slide(25)
  expect(run.records()).toEqual([{ refresh_rate: 25 }])
  expect(rate()).toBe('25')
  expect(stored()).toEqual({ refresh_rate: 25 })
  await run.host({ refresh_rate: 25 })
  await run.host({ refresh_rate: 50 })
  expect(rate()).toBe('50')
  expect(run.records()).toEqual([{ refresh_rate: 25 }])
  expect(stored()).toEqual({ refresh_rate: 25 })

  const next = join()
  await next.host(hostValues)
  expect(next.records()).toEqual([{ refresh_rate: 25 }])
})

it('holds what the host is to receive until the player has control, and refuses edits before that', async () => {
  store({ refresh_rate: 45, freeze: true })
  const run = join({ allowed: false })
  await run.host(hostValues)
  await run.open()
  expect(run.records()).toEqual([])
  expect([rate(), on('freeze')]).toEqual(['45', 'true'])
  expect(toggle('freeze').disabled).toBe(true)
  await toggled('freeze')
  expect(on('freeze')).toBe('true')
  await run.access(true)
  expect(run.records()).toEqual([{ refresh_rate: 45, freeze: true }])
  await run.access(false)
  await run.access(true)
  expect(run.records()).toHaveLength(1)
  expect(stored()).toEqual({ refresh_rate: 45, freeze: true })
})

it('lets a value the player changes meanwhile replace the held one', () => {
  const held = new HeldSettings()
  expect(held.take()).toBeUndefined()
  held.hold({ refresh_rate: 45 })
  held.hold({ freeze: true })
  held.change({ refresh_rate: 20, shared: true })
  expect(held.take()).toEqual({ refresh_rate: 20, freeze: true })
  expect(held.take()).toBeUndefined()
})

const picture = (...chosen: string[]) => ({ chosen })

it('keeps what the player chose in the picture for the next join, and sends nothing for it', async () => {
  const run = join()
  await run.host(hostValues)
  await run.open()
  await run.host({ refresh_rate: 25, freeze: true }, picture('refresh_rate', 'freeze'))
  expect([rate(), on('freeze')]).toEqual(['25', 'true'])
  expect(run.records()).toEqual([])
  expect(stored()).toEqual({ refresh_rate: 25, freeze: true })

  const next = join()
  await next.host(hostValues)
  expect(next.records()).toEqual([{ refresh_rate: 25, freeze: true }])
})

it('lets a choice in the picture take the place of a held wish, and keeps the others', async () => {
  store({ refresh_rate: 45, freeze: true })
  const run = join({ allowed: false })
  await run.host(hostValues)
  await run.host({ freeze: false }, picture('freeze'))
  await run.access(true)
  expect(run.records()).toEqual([{ refresh_rate: 45 }])
  expect(stored()).toEqual({ refresh_rate: 45, freeze: false })
})

it('takes a choice on the first record over the stored wish', async () => {
  store({ refresh_rate: 45, freeze: true })
  const run = join()
  await run.host({ ...hostValues, refresh_rate: 20 }, picture('refresh_rate'))
  expect(run.records()).toEqual([{ freeze: true }])
  expect(stored()).toEqual({ refresh_rate: 20, freeze: true })
})

it('lets a choice take the place of a wish that was sent and not answered', async () => {
  store({ refresh_rate: 45 })
  const run = join()
  await run.host(hostValues)
  await run.host({ refresh_rate: 20 }, picture('refresh_rate'))
  expect(stored()).toEqual({ refresh_rate: 20 })
})

it('changes nothing held or stored for a value the core refuses', async () => {
  store({ refresh_rate: 45 })
  const run = join({ allowed: false })
  // Out of the range, and then unavailable.
  await run.host({ refresh_rate: 999 }, picture('refresh_rate'))
  expect(stored()).toEqual({ refresh_rate: 45 })
  await run.host({ ...hostValues, refresh_rate: 20 }, { unavailable: ['refresh_rate'], ...picture('refresh_rate') })
  expect(stored()).toEqual({ refresh_rate: 45 })
  await run.host(hostValues, { unavailable: [] })
  await run.access(true)
  expect(run.records()).toEqual([{ refresh_rate: 45 }])
})

it('ignores a chosen key of another scope or platform, and an unknown one', async () => {
  const run = join()
  await run.host(hostValues)
  await run.host({ outlines: true, shared: true, native_flag: true, retired: true },
    picture('outlines', 'shared', 'native_flag', 'retired'))
  expect(stored()).toBeNull()
  expect(run.records()).toEqual([])
})

it('lets a newer change in the panel win over a record on its way, until the host has answered it', async () => {
  const run = join()
  await run.host(hostValues)
  await run.open()
  await slide(20)
  await slide(30)
  expect(run.records()).toEqual([{ refresh_rate: 20 }, { refresh_rate: 30 }])
  // The record was written before the host took either change.
  await run.host({ refresh_rate: 45, freeze: true }, picture('refresh_rate', 'freeze'))
  expect(stored()).toEqual({ refresh_rate: 30, freeze: true })
  await run.host({ refresh_rate: 20 })
  // One answer is still due.
  await run.host({ refresh_rate: 45 }, picture('refresh_rate'))
  expect(stored()).toEqual({ refresh_rate: 30, freeze: true })
  await run.host({ refresh_rate: 30 })
  expect([rate(), stored()]).toEqual(['30', { refresh_rate: 30, freeze: true }])

  const next = join()
  await next.host(hostValues)
  expect(next.records()).toEqual([{ refresh_rate: 30, freeze: true }])
})

it('takes a record that answers one change for that one only', () => {
  const held = new HeldSettings()
  held.change({ freeze: true, refresh_rate: 30 })
  held.sent({ freeze: true })
  held.sent({ refresh_rate: 30 })
  // The host may tell everything it has, and settings unknown here.
  held.record({ freeze: true, refresh_rate: 60, retired: true })
  expect(held.record({ refresh_rate: 45 }, ['refresh_rate'])).toEqual([])
  held.record({ refresh_rate: 30 })
  expect(held.record({ refresh_rate: 45 }, ['refresh_rate'])).toEqual(['refresh_rate'])
})

it('takes no record that tells everything unasked for an answer', () => {
  const held = new HeldSettings()
  held.lost()
  held.change({ refresh_rate: 30 })
  held.sent({ refresh_rate: 30 })
  // Written as access came back, before the host read of the change.
  held.record({ freeze: true, refresh_rate: 60 }, undefined, true)
  expect(held.record({ refresh_rate: 45 }, ['refresh_rate'])).toEqual([])
})

it('counts a choice in the picture again once the host has answered', async () => {
  const run = join()
  await run.host(hostValues)
  await run.open()
  await slide(20)
  await run.host({ refresh_rate: 20 })
  await run.host({ refresh_rate: 45 }, picture('refresh_rate'))
  expect(stored()).toEqual({ refresh_rate: 45 })
})

it('ignores a choice for a change in the panel that is still to be sent', async () => {
  store({ refresh_rate: 45, freeze: true })
  // Picked again before the first record: the core still holds the value.
  const early = join()
  early.profile.session.require('change', { patch: { refresh_rate: 45 }, confirm_host: true })
  early.profile.chosen({ refresh_rate: 45 })
  // A refused value is no report.
  await early.host({ refresh_rate: 999 }, picture('refresh_rate'))
  await early.host({ ...hostValues, refresh_rate: 20 }, picture('refresh_rate'))
  expect(early.records()).toEqual([{ refresh_rate: 45, freeze: true }])
  expect(stored()).toEqual({ refresh_rate: 45, freeze: true })

  // Picked again while it waits for access.
  const held = join({ allowed: false })
  await held.host(hostValues)
  held.profile.chosen({ freeze: true })
  await held.host({ freeze: false }, picture('freeze'))
  await held.access(true)
  expect(held.records()).toEqual([{ refresh_rate: 45, freeze: true }])
  expect(stored()).toEqual({ refresh_rate: 45, freeze: true })
})

it('counts a choice again after a change that left before the first report was refused or lost', async () => {
  const change = async (run: ReturnType<typeof join>) => {
    run.profile.session.require('change', { patch: { freeze: true }, confirm_host: true })
    run.profile.chosen({ freeze: true })
    run.profile.sentSettings({ freeze: true })
  }
  const refused = join()
  await change(refused)
  await refused.host({ freeze: false }, { unavailable: ['freeze'] })
  // That told everything unasked. This is the answer.
  await refused.host({ freeze: false }, picture('freeze'))
  expect(stored()).toEqual({ freeze: true })
  await refused.host({ freeze: false })
  await refused.host({ freeze: false }, { unavailable: [], ...picture('freeze') })
  expect(stored()).toEqual({ freeze: false })

  store({})
  const lost = join()
  await change(lost)
  await lost.access(false)
  await lost.access(true)
  await lost.host({ freeze: false }, picture('freeze'))
  expect(stored()).toEqual({ freeze: false })
})

it('waits for no answer after a loss of access', async () => {
  const run = join()
  await run.host(hostValues)
  await run.open()
  await slide(20)
  await run.access(false)
  await run.access(true)
  await run.host({ refresh_rate: 45 }, picture('refresh_rate'))
  expect(stored()).toEqual({ refresh_rate: 45 })
})

it('shows a choice in the picture when it cannot be stored', async () => {
  vi.stubGlobal('localStorage', { getItem: () => null, setItem: () => { throw new DOMException('full') } })
  const run = join()
  await run.host(hostValues)
  await run.open()
  await run.host({ freeze: true }, picture('freeze'))
  expect(on('freeze')).toBe('true')
  expect(run.records()).toEqual([])
})

it('stores nothing of a choice after a fallback to the live view', async () => {
  const run = join()
  await run.host(hostValues)
  run.attempt.fallback()
  await run.host({ freeze: true }, picture('freeze'))
  expect(stored()).toBeNull()
  expect(run.records()).toEqual([])
})

it('forgets what is held with a fallback to the live view, and stores nothing there', async () => {
  store({ refresh_rate: 45 })
  const run = join({ allowed: false })
  await run.host(hostValues)
  run.attempt.fallback()
  await run.access(true)
  expect(run.records()).toEqual([])
  await run.open()
  // What the host says about its screen holds for this panel too.
  await run.host({}, { sharedScreen: true })
  expect(sharedLine()).toBeDefined()
  await slide(20)
  // The live view's own rate control, as before there were profiles.
  expect(run.records()).toEqual([{ refreshRate: 20 }])
  expect(stored()).toEqual({ refresh_rate: 45 })
})

it('stores what the player chooses, never what the host reports or a host setting', async () => {
  const run = join()
  await run.host({ refresh_rate: 25, freeze: true, shared: false })
  await run.open()
  expect(localStorage.getItem(storageKey)).toBeNull()
  await toggled('shared')
  await click('.confirm-primary')
  expect(run.records()).toEqual([{ shared: true }])
  expect(localStorage.getItem(storageKey)).toBeNull()
  await toggled('outlines')
  await toggled('freeze')
  expect(stored()).toEqual({ outlines: true, freeze: false })
  await run.host({ freeze: true })
  expect(stored()).toEqual({ outlines: true, freeze: false })
})

it('stores every value a preset sets for this player, and brings them to the next join', async () => {
  const run = join()
  await run.host(hostValues, { unavailable: ['freeze'] })
  await run.open()
  await click('[data-preset-id="all"]')
  // Only what the host can act on is asked about.
  expect([...element('[role="alertdialog"]').querySelectorAll('li')].map(line => line.textContent))
    .toEqual(['Shared: Off → On'])
  await click('.confirm-primary')
  expect(run.records()).toEqual([{ shared: true }])
  // The frame limit was 60 already.
  expect(stored()).toEqual({ refresh_rate: 60, outlines: true })

  const next = join()
  await next.host({ refresh_rate: 25, freeze: false, shared: false })
  await next.open()
  expect(next.records()).toEqual([{ refresh_rate: 60 }])
  expect([rate(), on('freeze'), on('outlines'), on('shared')]).toEqual(['60', 'false', 'true', 'false'])
})

it('makes room for a new choice by dropping keys the profile does not know, the longest stored first', async () => {
  const unknown = Array.from({ length: 62 }, (_, i) => [`old_${i}`, i])
  store({ refresh_rate: 45, ...Object.fromEntries(unknown), outlines: true })
  const run = join()
  await run.host(hostValues)
  await run.open()
  await toggled('freeze')
  const values = stored()!
  expect(Object.keys(values)).toHaveLength(64)
  expect(values).toMatchObject({ refresh_rate: 45, outlines: true, freeze: true, old_1: 1, old_61: 61 })
  expect(values).not.toHaveProperty('old_0')
})

it('keeps the order of first storing also for keys of digits only', () => {
  const known = new Set(['freeze'])
  rememberChoices('example', { older: 1 }, known)
  rememberChoices('example', { 7: 2 }, known)
  for (let i = 0; i < 62; i++) rememberChoices('example', { [`later_${i}`]: i }, known)
  expect(Object.keys(stored()!)).toHaveLength(64)
  rememberChoices('example', { freeze: true }, known)
  expect(stored()).toMatchObject({ 7: 2, freeze: true, later_61: 61 })
  expect(stored()).not.toHaveProperty('older')
})

it('keeps text with paired surrogates', () => {
  rememberChoices('\u{1F3B2}', { '\u{1F3B2}': '\u{1F3B2}' }, new Set())
  expect(stored('\u{1F3B2}')).toEqual({ '\u{1F3B2}': '\u{1F3B2}' })
})

it('keeps the games apart, and at most 20 of them', async () => {
  const first = join()
  await first.host(hostValues)
  await first.open()
  await toggled('freeze')
  const second = join({ game: 'other' })
  await second.host(hostValues)
  await second.open()
  expect(on('freeze')).toBe('false')
  await toggled('outlines')
  expect([stored(), stored('other')]).toEqual([{ freeze: true }, { outlines: true }])

  const known = new Set(['freeze'])
  for (let i = 0; i < 18; i++) rememberChoices(`game-${i}`, { freeze: true }, known)
  rememberChoices('example', { freeze: false }, known)
  rememberChoices('new', { freeze: true }, known)
  expect(JSON.parse(localStorage.getItem(storageKey)!)).toHaveLength(20)
  expect([stored(), stored('other'), stored('new')]).toEqual([{ freeze: false }, null, { freeze: true }])
})

it.each([
  'not json', '{"game":"example"}', '[null]', '[{"game":"example","values":[1]}]',
  '[{"game":"example","values":{"refresh_rate":45}}]',
  '[{"game":"example","values":[["refresh_rate",45],["freeze",{}]]}]',
  '[{"game":"example","values":[["refresh_rate",1e999]]}]',
  '[{"game":"example","values":[["refresh_rate",45],["refresh_rate",50]]}]',
  // Unpaired surrogates, which the core takes in no text.
  JSON.stringify([{ game: 'example', values: [['refresh_rate', 45], ['freeze', '\ud800']] }]),
  JSON.stringify([{ game: 'example', values: [['refresh_rate', 45], ['\udc00', true]] }]),
  JSON.stringify([{ game: 'example', values: [['refresh_rate', 45]] }, { game: 'a\ud800', values: [] }]),
  '[{"game":"example","values":[["refresh_rate",45]]},{"game":"example","values":[["refresh_rate",30]]}]',
  JSON.stringify(Array.from({ length: 21 }, (_, i) => ({ game: i ? `game-${i}` : 'example', values: [['refresh_rate', 45]] }))),
])('counts foreign content %s as nothing stored', async content => {
  onPhone()
  localStorage.setItem(storageKey, content)
  const run = join()
  await run.host(hostValues)
  expect(run.records()).toEqual([{ refresh_rate: 30 }])
  await run.open()
  await toggled('freeze')
  expect(stored()).toEqual({ freeze: true })
})

it.each([
  ['refuses every call', () => {
    const denied = () => { throw new DOMException('denied', 'SecurityError') }
    vi.stubGlobal('localStorage', { getItem: denied, setItem: denied })
  }],
  ['is absent', () => { vi.stubGlobal('localStorage', undefined) }],
  ['is full', () => {
    vi.stubGlobal('localStorage', { getItem: () => null, setItem: () => { throw new DOMException('full') } })
  }],
])('still acts on a change when storage %s', async (_, broken) => {
  broken()
  const run = join()
  await run.host(hostValues)
  await run.open()
  await toggled('freeze')
  expect([on('freeze'), run.records()]).toEqual(['true', [{ freeze: true }]])
})

it('takes an unavailable setting off an open panel, and puts it back', async () => {
  const run = join()
  await run.host(hostValues)
  await run.open()
  toggle('freeze').focus()
  await run.host(hostValues, { unavailable: ['freeze'] })
  await nextTick()
  expect(row('freeze')).toBeNull()
  // The row took focus with it, which stays in the panel.
  expect(element('.settings-panel').contains(document.activeElement)).toBe(true)
  // A record without the list leaves it in place.
  await run.host(hostValues)
  expect(row('freeze')).toBeNull()
  await run.host(hostValues, { unavailable: [] })
  expect(row('freeze')).not.toBeNull()
})

it('asks again when a setting of an open confirmation becomes unavailable', async () => {
  const host = (key: string, label: string) => ({ key, label, type: 'bool', default: false, scope: 'host', applies: 'live' })
  const run = join({ data: JSON.stringify({
    ...JSON.parse(definition), settings: [host('first', 'First'), host('second', 'Second')],
    presets: [{ id: 'both', label: 'Both', values: { first: true, second: true } }],
  }) })
  const listed = () => [...element('[role="alertdialog"]').querySelectorAll('li')].map(line => line.textContent)
  await run.host({ first: false, second: false })
  await run.open()
  await click('[data-preset-id="both"]')
  expect(listed()).toEqual(['First: Off → On', 'Second: Off → On'])
  await run.host({ first: false, second: false }, { unavailable: ['second'] })
  await click('.confirm-primary')
  expect([listed(), run.records()]).toEqual([['First: Off → On'], []])
  await click('.confirm-primary')
  expect(run.records()).toEqual([{ first: true }])
})

it('does not act on a confirmation whose setting became unavailable', async () => {
  const run = join()
  await run.host(hostValues)
  await run.open()
  await toggled('shared')
  await run.host(hostValues, { unavailable: ['shared'] })
  await click('.confirm-primary')
  expect(run.records()).toEqual([])
  expect(stored()).toBeNull()
  // Nothing is left to ask about, and nothing has failed.
  expect(document.querySelector('[role="alertdialog"], .settings-error')).toBeNull()
})

// One preset of this device and all seats, and one of all seats alone.
const reaching = JSON.stringify({
  ...JSON.parse(definition),
  settings: [
    { key: 'outlines', label: 'Outlines', type: 'bool', default: false, group: 'display', applies: 'live' },
    { key: 'shared', label: 'Shared', type: 'bool', default: false, scope: 'host', applies: 'reconnect' },
  ],
  presets: [
    { id: 'both', label: 'Both', values: { outlines: true, shared: true } },
    { id: 'far', label: 'Far', values: { shared: true } },
  ],
})

it('counts only what a preset does now, for access, the kind it shows and its timing', async () => {
  const run = join({ data: reaching })
  await run.host({ shared: false })
  await run.open()
  const disabled = () => ['both', 'far'].map(id => element(`[data-preset-id="${id}"]`).disabled)
  const mark = () => document.querySelector('.preset-row .kind-mark')?.textContent
  const help = () => element('.panel-help').textContent!.trim()
  element('[data-preset-id="both"]').focus()
  await nextTick()
  expect([mark(), help()]).toEqual(['All seats', 'All seats. Reconnects the stream.'])
  // The focused preset is read again when the record changes only what is available.
  await run.host({ shared: false }, { unavailable: ['shared'] })
  expect([mark(), help()]).toEqual([undefined, 'This device. Takes effect now.'])
  await run.host({ shared: false }, { unavailable: [] })
  expect([mark(), help()]).toEqual(['All seats', 'All seats. Reconnects the stream.'])

  await run.access(false)
  expect(disabled()).toEqual([true, true])
  await run.host({ shared: false }, { unavailable: ['shared'] })
  // Nothing is left of the second one.
  expect(disabled()).toEqual([false, true])
  await click('[data-preset-id="both"]')
  expect([on('outlines'), run.records()]).toEqual(['true', []])
  await run.host({ shared: false }, { unavailable: [] })
  expect(disabled()).toEqual([true, true])
  expect(mark()).toBe('All seats')
})

it('steps over a preset with nothing left to do, both ways', async () => {
  const run = join({ data: JSON.stringify({
    ...JSON.parse(definition),
    settings: [
      { key: 'rate', label: 'Rate', type: 'range', default: 1, min: 1, max: 3, step: 1, applies: 'live' },
      { key: 'freeze', label: 'Freeze', type: 'bool', default: false, scope: 'host', applies: 'live' },
    ],
    presets: [
      { id: 'one', label: 'One', values: { rate: 1 } }, { id: 'still', label: 'Still', values: { freeze: true } },
      { id: 'two', label: 'Two', values: { rate: 2 } }, { id: 'three', label: 'Three', values: { rate: 3 } },
    ],
  }) })
  await run.host({ freeze: false }, { unavailable: ['freeze'] })
  await run.open()
  const shown = () => ['One', 'Still', 'Two', 'Three'].filter(label => element('.preset-row').textContent!.includes(label))
  const disabled = (name: string) => element(`.preset-row [aria-label="${name}"]`).getAttribute('aria-disabled')
  await click('.preset-row [aria-label="Next"]')
  expect(shown()).toEqual(['Two'])
  await click('.preset-row [aria-label="Next"]')
  expect([shown(), disabled('Next')]).toEqual([['Three'], 'true'])
  await click('.preset-row [aria-label="Previous"]')
  await click('.preset-row [aria-label="Previous"]')
  expect([shown(), disabled('Previous')]).toEqual([['One'], 'true'])
})

it('applies such a preset in the adapter too, by name and as a health fix', async () => {
  const run = join({ data: reaching })
  const api = new WasmCoreAdapter(core, run.profile.definition, {}, undefined, undefined,
    { hostAccess: () => false, inputEcho: false, profile: run.profile.session, player: run.profile })
  const refused = { ok: false, error: expect.stringContaining('view-only') }
  await run.host({ shared: false })
  expect([api.apply_preset('both'), api.apply_health_fix('both')]).toEqual([refused, refused])
  await run.host({ shared: false }, { unavailable: ['shared'] })
  expect(api.apply_health_fix('both')).toMatchObject({ ok: true })
  expect(api.apply_preset('both')).toMatchObject({ ok: true })
  expect(stored()).toEqual({ outlines: true })
  api.dispose()
})

it('says that the settings change the shared screen for as long as the host does', async () => {
  const run = join()
  await run.host(hostValues)
  await run.open()
  expect(sharedLine()).toBeUndefined()
  await run.host(hostValues, { sharedScreen: true })
  expect(sharedLine()).toBe('Your settings also change the shared screen.')
  // A seat row keeps its name.
  await click('[data-setting-key="refresh_rate"]')
  expect(row('refresh_rate')!.textContent).not.toContain('All seats')
  expect(element('.panel-help').textContent).toContain('This seat.')
  await run.host(hostValues)
  expect(sharedLine()).toBeDefined()
  await run.host(hostValues, { sharedScreen: false })
  expect(sharedLine()).toBeUndefined()
})

it('reads and writes nothing for a host without a minor', async () => {
  onPhone()
  store({ refresh_rate: 45 })
  const before = localStorage.getItem(storageKey)
  const read = vi.spyOn(localStorage, 'getItem')
  const write = vi.spyOn(localStorage, 'setItem')
  const calls = vi.spyOn(WasmSession.prototype, 'call')
  const sent = vi.spyOn(HeldSettings.prototype, 'sent')
  const run = join({ minor: 0, data: JSON.stringify({
    ...JSON.parse(definition), presets: [], settings: [
      { key: 'freeze', label: 'Freeze animations', type: 'bool', default: false, scope: 'host', applies: 'live' },
      { key: 'outlines', label: 'Outlines', type: 'bool', default: false, applies: 'live' },
    ],
  }) })
  expect(calls.mock.calls[0]).toEqual(['profile_start', expect.objectContaining({ saved: null, minor: undefined })])
  await run.open()
  await run.host({ freeze: true })
  expect(on('freeze')).toBe('true')
  await toggled('outlines')
  expect(run.records()).toEqual([])
  // Nothing would ever answer it there.
  run.profile.sentSettings({ freeze: false })
  expect(sent).not.toHaveBeenCalled()
  expect(calls.mock.calls.map(([method]) => method)).not.toContain('host_settings')
  expect([read.mock.calls, write.mock.calls]).toEqual([[], []])
  expect(localStorage.getItem(storageKey)).toBe(before)
})
