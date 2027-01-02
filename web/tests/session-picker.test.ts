import english from '../src/texts/texts-en'
import { readFileSync } from 'node:fs'
import { createHash, webcrypto } from 'node:crypto'
import { join } from 'node:path'
import { afterEach, beforeEach, expect, it, onTestFinished, vi } from 'vitest'
import { streamView } from '../src/stream-view'
import { CloseWatcherDouble } from './close-watcher-double'

let liveSessions = () => 0
vi.mock('../core', async importOriginal => {
  const { loadCore } = await importOriginal<typeof import('../core')>()
  liveSessions = (await import('../core/pkg/couch_client_core_wasm.js')).live_sessions
  return { loadCore: () => loadCore(readFileSync(join(import.meta.dirname, '../core/pkg/couch_client_core_wasm_bg.wasm'))) }
})
vi.mock('../src/stream-view', () => ({ streamView: vi.fn() }))

const origin = 'https://fixture.example'
const local = 'http://192.168.1.5:13337'
const profile = JSON.stringify({
  schema: 1, settings: [], presets: [], actions: [], seats: [], gestures: { peek: true, drag: true, scroll: true },
})
const predictor = Uint8Array.of(0, 97, 115, 109, 1, 0, 0, 0)
const digest = (bytes: string | Uint8Array) => createHash('sha256').update(bytes).digest('hex')
const layers = [
  { layer: 'C', fallback: 'Live view required', requires: ['stream'], features: [{ id: 'view', label: 'Live view' }] },
  { layer: 'B', fallback: 'Live view only', requires: ['profile', 'movement'], features: [{ id: 'controls', label: 'Controls' }],
    schema: 1, bytes: profile.length, sha256: digest(profile) },
  { layer: 'A', fallback: 'Extra controls only', requires: ['prediction'], features: [{ id: 'local', label: 'Prediction' }],
    abi: 1, bytes: predictor.length, sha256: digest(predictor) },
]
const offerPath = '/client/session/offer.json'
// The whole address the offer is asked at; the response fixture matches on the path.
const offerRequest = offerPath + '?minor=1&lang=en'
const playersPath = '/client/session/players.json'
let snapshot: object | string
const profilePath = '/client/session/profile.json'
const predictorPath = '/client/session/predictor.wasm'
const savedHostsKey = 'couch-client.saved-hosts'

function savedOrigins() {
  return [...document.querySelectorAll('#saved-hosts li button:first-child .host-address')].map(part => part.textContent)
}

class Control {
  static OPEN = 1
  static sockets: Control[] = []
  readonly readyState = Control.OPEN
  onopen!: () => void
  onclose!: () => void
  onmessage!: (event: { data: string }) => void
  sent: { type: string; layer?: string; viewGeneration: number }[] = []
  constructor(readonly url: string) { Control.sockets.push(this) }
  send(raw: string) { this.sent.push(JSON.parse(raw)) }
  close() {}
  receive(record: object) {
    this.onmessage({ data: JSON.stringify({ viewGeneration: this.sent[0].viewGeneration, ...record }) })
  }
}

let requests: string[]
let origins: string[]
let offered: number
let offeredLayers: typeof layers
// Top-level offer members beside the layers.
let offerExtra: object
let missing: string
const button = () => document.querySelector<HTMLButtonElement>('#action button')!
const setting = (name: string) => [...document.querySelectorAll('#settings-panel .setting-row')]
  .find(row => row.querySelector('.setting-label')?.textContent === name)?.querySelector<HTMLButtonElement>('[role=switch]')
const extra = () => setting('Extra controls')!
const prediction = () => setting('Local prediction')
async function openSettings() {
  document.querySelector<HTMLButtonElement>('#hosts .entry-gear')!.click()
  await vi.waitFor(() => expect(document.querySelector('#settings-panel')).not.toBeNull())
  document.querySelector<HTMLButtonElement>('[data-tab=controls]')!.click()
}

beforeEach(() => {
  vi.resetModules()
  vi.clearAllMocks()
  localStorage.clear()
  vi.stubEnv('VITE_COUCHCLIENT_SESSION_A', undefined)
  vi.stubEnv('VITE_COUCHCLIENT_SESSION_B', undefined)
  requests = []
  origins = []
  offered = layers.length
  offeredLayers = layers
  offerExtra = {}
  missing = ''
  Control.sockets = []
  // Use the real Wasm and artifact checks with a local response fixture.
  vi.stubGlobal('crypto', webcrypto)
  vi.stubGlobal('WebSocket', Control)
  vi.stubGlobal('fetch', async (url: string) => {
    const path = new URL(url).pathname
    requests.push(path)
    origins.push(new URL(url).origin)
    if (path === missing) return new Response(null, { status: 404 })
    if (path === playersPath) return new Response(typeof snapshot === 'string' ? snapshot : JSON.stringify(snapshot))
    if (path === profilePath) return new Response(profile)
    if (path === predictorPath) return new Response(predictor.slice().buffer)
    expect(path).toBe(offerPath)
    return new Response(JSON.stringify({
      sessionVersion: 1, gameId: 'fixture', streamVersions: [24], autoSeat: true, hostLobby: false,
      layers: offeredLayers.slice(0, offered), ...offerExtra,
    }))
  })
  vi.mocked(streamView).mockImplementation((...args) => {
    args[5]({ type: 'submitted', displayedRevision: args[4] })
    args[6]()
    return { hold: vi.fn(), access: vi.fn(), settings: vi.fn(), reload: vi.fn(), fallback: vi.fn(), dispose: vi.fn() } as ReturnType<typeof streamView>
  })
  const html = readFileSync(join(import.meta.dirname, '../index.html'), 'utf8')
  document.body.replaceChildren(...new DOMParser().parseFromString(html, 'text/html').querySelectorAll('main, dialog'))
  document.querySelector<HTMLInputElement>('#address')!.value = origin
})

afterEach(() => {
  window.dispatchEvent(new Event('pagehide'))
  vi.useRealTimers()
  vi.unstubAllEnvs()
  vi.unstubAllGlobals()
  expect(liveSessions()).toBe(0)
})

async function checkHost() {
  await import('../src/main')
  player().value = 'Alex'
  player().dispatchEvent(new Event('input'))
  button().click()
  await vi.waitFor(() => expect(button().textContent).toBe('Join'))
}

async function choose(input: HTMLButtonElement) {
  const count = requests.length
  input.click()
  await vi.waitFor(() => {
    expect(requests).toHaveLength(count + 1)
    expect(button().textContent).toBe('Join')
  })
}

async function socketAt(index: number, layer: string, generation = index + 1, described: object = {}, playerId?: string) {
  await vi.waitFor(() => expect(Control.sockets).toHaveLength(index + 1))
  const socket = Control.sockets[index]
  socket.onopen()
  expect(socket.sent[0]).toMatchObject({ type: 'join', layer, name: 'Alex', viewGeneration: generation })
  const resourceBase = '/render-stream/' + 'a'.repeat(32)
  socket.receive({ type: 'seat', seatId: 'one', playerId })
  socket.receive({ type: 'stream', presentationRevision: 7, descriptor: {
    protocol: 24, token: 'test', resourceBase, url: resourceBase + '/ws', presentation: [640, 360], ...described,
  } })
  return socket
}

it('preselects A and reconnects at each runtime downgrade', async () => {
  await checkHost()
  expect(document.querySelector('#hosts .setting-row')).toBeNull()
  await openSettings()
  expect(extra().getAttribute('aria-checked')).toBe('true')
  expect(prediction()!.getAttribute('aria-checked')).toBe('true')
  document.querySelector<HTMLButtonElement>('.panel-resume')!.click()
  expect(requests).toEqual([offerPath])
  button().click()
  const first = await socketAt(0, 'A')
  expect(requests).toEqual([offerPath, profilePath, predictorPath])
  vi.mocked(streamView).mock.lastCall![10]()
  expect(first.sent.at(-1)).toMatchObject({ type: 'fallback', layer: 'B' })
  expect((await import('../src/join/preferences')).preferences.layer).toBe('A')
  first.onclose()
  const second = await socketAt(1, 'B')
  expect(requests.slice(3)).toEqual([offerPath, profilePath])
  vi.mocked(streamView).mock.lastCall![9]()
  expect(second.sent.at(-1)).toMatchObject({ type: 'fallback', layer: 'C' })
  expect(document.querySelector('#hosts .setting-row')).toBeNull()
  second.onclose()
  await socketAt(2, 'C')
  expect(requests.slice(5)).toEqual([offerPath])
})

it('never asks a host for WebTransport and drops the endpoint it sends', async () => {
  offerExtra = { minor: 1, webTransport: true }
  await checkHost()
  button().click()
  const socket = await socketAt(0, 'A', 1, { webTransport: { port: 4433, certificateHashes: ['a'.repeat(64)] } })
  expect(socket.sent[0]).toMatchObject({ minor: 1 })
  expect(socket.sent[0]).not.toHaveProperty('webTransport')
  await vi.waitFor(() => expect(streamView).toHaveBeenCalledOnce())
  const descriptor = vi.mocked(streamView).mock.lastCall![3]
  expect(descriptor).toMatchObject({ protocol: 24, token: 'test' })
  expect(descriptor).not.toHaveProperty('webTransport')
})

it('never asks a host for sound and drops what it sends of it', async () => {
  offerExtra = { minor: 1, audio: true }
  await checkHost()
  button().click()
  const socket = await socketAt(0, 'A', 1, { audio: { token: 'a'.repeat(64) } })
  expect(socket.sent[0]).toMatchObject({ minor: 1 })
  expect(socket.sent[0]).not.toHaveProperty('audio')
  await vi.waitFor(() => expect(streamView).toHaveBeenCalledOnce())
  const descriptor = vi.mocked(streamView).mock.lastCall![3]
  expect(descriptor).toMatchObject({ protocol: 24, token: 'test' })
  expect(descriptor).not.toHaveProperty('audio')
  // Unasked, the host's record is one the attempt does not know.
  socket.receive({ type: 'audio', state: 'unavailable' })
  socket.receive({ type: 'access', allowed: true })
  expect(vi.mocked(streamView).mock.results[0].value.access).toHaveBeenLastCalledWith(true)
  expect(socket.sent.map(record => record.type)).not.toContain('audio')
  expect(Control.sockets).toHaveLength(1)
})

it.each(['B', 'C'])('respects explicit %s against A during the join and reconnect', async layer => {
  await checkHost()
  await openSettings()
  await choose(layer === 'B' ? prediction()! : extra())
  expect(requests).toEqual([offerPath, offerPath])
  button().click()
  const first = await socketAt(0, layer, 2)
  first.onclose()
  await socketAt(1, layer, 3)
  expect(requests.slice(2)).toEqual(layer === 'B' ? [profilePath, offerPath, profilePath] : [offerPath])
})

it.each(['B', 'C'])('keeps a %s-only offer when reconnect gains A', async layer => {
  offered = layer === 'B' ? 2 : 1
  await checkHost()
  expect(document.querySelectorAll('#hosts input[type=checkbox]')).toHaveLength(1)
  button().click()
  const first = await socketAt(0, layer)
  offered = 3
  first.onclose()
  await vi.waitFor(() => expect(Control.sockets).toHaveLength(2))
  expect(document.querySelector('#hosts .setting-row')).toBeNull()
  await socketAt(1, layer)
  expect(requests).toEqual(layer === 'B' ? [offerPath, profilePath, offerPath, profilePath] : [offerPath, offerPath])
})

it.each([
  [predictorPath, 'B', [profilePath, predictorPath, offerPath, profilePath]],
  [profilePath, 'C', [profilePath, offerPath]],
] as const)('falls back after %s fails and keeps the lower layer on reconnect', async (path, layer, artifacts) => {
  missing = path
  await checkHost()
  button().click()
  const first = await socketAt(0, layer)
  missing = ''
  first.onclose()
  await socketAt(1, layer)
  expect(requests).toEqual([offerPath, ...artifacts])
})

it.each([
  ['0', undefined, 'B', [offerPath, profilePath]],
  ['1', '0', 'C', [offerPath]],
] as const)('honors A=%s and B=%s', async (a, b, layer, expected) => {
  // A host may list only primitives the client still provides at the lower layer.
  offeredLayers = layers.map(row => ({ ...row, requires: [row.layer === 'A' && a === '0' ? 'movement' : 'stream'] }))
  vi.stubEnv('VITE_COUCHCLIENT_SESSION_A', a)
  vi.stubEnv('VITE_COUCHCLIENT_SESSION_B', b)
  await checkHost()
  await openSettings()
  expect(prediction()).toBeUndefined()
  expect(Boolean(extra())).toBe(layer === 'B')
  button().click()
  await socketAt(0, layer)
  expect(requests).toEqual(expected)
})

it.each(['prediction', 'movement'])('joins B without prediction on HTTP when A requires %s', async requirement => {
  offeredLayers = layers.map(row => row.layer === 'A' ? { ...row, requires: [requirement] } : row)
  const address = document.querySelector<HTMLInputElement>('#address')!
  address.value = local
  await checkHost()
  expect(document.querySelector('output')!.textContent).not.toContain('Prediction')
  const warning = document.querySelector<HTMLElement>('#unencrypted')!
  expect(warning.hidden).toBe(false)
  expect(warning.textContent).toContain('Unencrypted local connection')
  const name = document.querySelector<HTMLInputElement>('#player')!
  name.value = ''
  button().click()
  expect(button().textContent).toBe('Join')
  expect(warning.hidden).toBe(false)
  name.value = 'Alex'
  name.dispatchEvent(new Event('input'))
  button().click()
  const first = await socketAt(0, 'B')
  // An automatic recheck must keep the checked origin even if the field has changed.
  address.value = origin
  vi.mocked(streamView).mock.lastCall![9]()
  first.onclose()
  const second = await socketAt(1, 'C')
  expect(second.url).toBe('ws://192.168.1.5:13337/client/session/control')
  expect(requests).toEqual([offerPath, profilePath, offerPath])
})

it('pins HTTP seat changes and reconnects to the checked address', async () => {
  const address = document.querySelector<HTMLInputElement>('#address')!
  address.value = local
  await checkHost()
  button().click()
  const first = await socketAt(0, 'B')
  address.value = origin
  vi.mocked(streamView).mock.lastCall![11]!('two')
  const second = await socketAt(1, 'B')
  expect(second.sent[0]).toMatchObject({ seatId: 'two' })
  expect(first.sent.at(-1)).toMatchObject({ type: 'leave' })
  second.onclose()
  await socketAt(2, 'B')
  expect(Control.sockets.map(socket => socket.url)).toEqual(Array(3).fill('ws://192.168.1.5:13337/client/session/control'))
  expect(requests).toEqual([offerPath, profilePath, offerPath, profilePath, offerPath, profilePath])
})

it('explains a synchronous local WebSocket failure and returns to Connect', async () => {
  document.querySelector<HTMLInputElement>('#address')!.value = local
  await checkHost()
  vi.stubGlobal('WebSocket', class { constructor() { throw new DOMException('Unavailable', 'SecurityError') } })
  button().click()
  await vi.waitFor(() => expect(document.querySelector('output')!.textContent).toMatch(/local network access.*HTTPS/))
  expect(button().textContent).toBe('Connect')
  expect(requests).toEqual([offerPath, profilePath])
})

it('points the player to the permission prompt while it is undecided', async () => {
  vi.stubGlobal('fetch', () => new Promise(() => {}))
  vi.stubGlobal('navigator', { permissions: { query: async ({ name }: { name: string }) =>
    Object.assign(new EventTarget(), { state: name === 'local-network' ? 'prompt' : 'granted' }) } })
  document.querySelector<HTMLInputElement>('#address')!.value = local
  await import('../src/main')
  button().click()
  await vi.waitFor(() => expect(document.querySelector('output')!.textContent).toMatch(/allow local network access/))
})

it('does not retry failed HTTPS over HTTP', async () => {
  const fetch = vi.fn().mockRejectedValue(new TypeError('Failed to fetch'))
  vi.stubGlobal('fetch', fetch)
  const secure = local.replace('http:', 'https:')
  document.querySelector<HTMLInputElement>('#address')!.value = secure
  await import('../src/main')
  button().click()
  await vi.waitFor(() => expect(document.querySelector('output')!.textContent).toMatch(/may be out of reach.*same Wi-Fi/))
  expect(fetch).toHaveBeenCalledExactlyOnceWith(secure + offerRequest, expect.anything())
})

it('offers Try again and Copy report after a failed check, until the address changes', async () => {
  const written = vi.fn(async () => {})
  vi.stubGlobal('navigator', { clipboard: { writeText: written }, userAgent: 'Mozilla/5.0 (Linux; Android 15)' })
  const fetch = vi.fn().mockRejectedValue(new TypeError('Failed to fetch'))
  vi.stubGlobal('fetch', fetch)
  const address = document.querySelector<HTMLInputElement>('#address')!
  const copy = () => document.querySelector<HTMLButtonElement>('#copy-report')!
  const status = () => document.querySelector('output')!.textContent
  address.value = local
  await import('../src/main')
  player().value = 'Alex'
  player().dispatchEvent(new Event('input'))
  expect(copy().hidden).toBe(true)
  button().click()
  await vi.waitFor(() => expect(button().textContent).toBe('Try again'))
  expect(status()).toContain('You can also use the Couch Client app for Android.')
  copy().click()
  await vi.waitFor(() => expect(copy().textContent).toBe('Report copied'))
  expect(written).toHaveBeenCalledExactlyOnceWith(expect.stringContaining('Game: 192.168.1.5, port 13337, HTTP.'))
  expect(written).toHaveBeenCalledExactlyOnceWith(expect.not.stringContaining('Alex'))

  button().click()
  await vi.waitFor(() => expect(fetch).toHaveBeenCalledTimes(2))
  await vi.waitFor(() => expect(button().textContent).toBe('Try again'))
  expect(copy().textContent).toBe('Copy report')
  address.dispatchEvent(new Event('input'))
  expect([button().textContent, status(), copy().hidden]).toEqual(['Connect', '', true])
})

it('keeps the words of a host that answered with something else', async () => {
  vi.stubGlobal('fetch', async () => new Response(Uint8Array.of(0xff)))
  document.querySelector<HTMLInputElement>('#address')!.value = local
  await import('../src/main')
  button().click()
  await vi.waitFor(() => expect(document.querySelector('output')!.textContent).toMatch(/offer is invalid/))
  expect(document.querySelector<HTMLButtonElement>('#copy-report')!.hidden).toBe(true)
})

/** A device on another network than the local host, as its one scan would have found it. */
async function readAddresses(address: string) {
  vi.stubGlobal('RTCPeerConnection', class {
    onicecandidate: ((event: unknown) => void) | null = null
    createDataChannel() {}
    async createOffer() { return {} }
    async setLocalDescription() {
      this.onicecandidate?.({ candidate: { candidate: `candidate:1 1 udp 1 ${address} 5000 typ host` } })
      this.onicecandidate?.({ candidate: null })
    }
    close() {}
  })
  const { ownAddresses, readOwnAddresses } = await import('../src/address/own-address')
  readOwnAddresses()
  expect(await ownAddresses()).toEqual([address])
}

it.each([
  ['breaks off', 'The host\u2019s reply was incomplete.'],
  ['stalls', 'The host did not answer in time.'],
])('does not call a host unreached when its reply %s', async (how, message) => {
  const secure = local.replace('http:', 'https:')
  vi.stubGlobal('fetch', async (_: string, { signal }: RequestInit) => new Response(new ReadableStream({
    start: body => {
      body.enqueue(new TextEncoder().encode('{"sessionVersion":'))
      signal!.addEventListener('abort', () => body.error(signal!.reason))
    },
    pull: body => { if (how === 'breaks off') body.error(new TypeError('network error')) },
  })))
  document.querySelector<HTMLInputElement>('#address')!.value = secure
  await readAddresses('192.168.2.8')
  await import('../src/main')
  // Only the request's own deadline is faked.
  vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
  try {
    button().click()
    await vi.waitFor(async () => {
      await vi.advanceTimersByTimeAsync(20_000)
      expect(document.querySelector('output')!.textContent).toBe(message)
    })
  } finally { vi.useRealTimers() }
  expect(button().textContent).toBe('Connect')
  expect(document.querySelector('.failure-compare')).toBeNull()
  expect(document.querySelector<HTMLButtonElement>('#copy-report')!.hidden).toBe(true)
})

it.each([
  new TypeError('Failed to fetch'), new DOMException('The host did not answer in time.', 'TimeoutError'),
])('diagnoses a request that ends with no response: $name', async error => {
  vi.stubGlobal('fetch', async () => { throw error })
  document.querySelector<HTMLInputElement>('#address')!.value = local.replace('http:', 'https:')
  await readAddresses('192.168.2.8')
  await import('../src/main')
  button().click()
  await vi.waitFor(() => expect(button().textContent).toBe('Try again'))
  expect(document.querySelector('.failure-compare')).not.toBeNull()
  expect(document.querySelector<HTMLButtonElement>('#copy-report')!.hidden).toBe(false)
})

it.each([
  ['undecided', 'prompt', true], ['granted', 'granted', false], ['unsupported', undefined, false],
] as const)('mentions the browser\u2019s question only while access is undecided: %s', async (_, state, shown) => {
  vi.stubGlobal('navigator', { userAgent: 'Mozilla/5.0 (X11; Linux x86_64) Chrome/140.0', permissions: {
    query: async () => {
      if (!state) throw new TypeError('unknown name')
      return Object.assign(new EventTarget(), { state })
    },
  } })
  vi.stubGlobal('fetch', async () => { throw new TypeError('Failed to fetch') })
  document.querySelector<HTMLInputElement>('#address')!.value = local
  for (const [own, first] of [[undefined, /^Use the same Wi-Fi/], ['192.168.1.20', /firewall/]] as const) {
    vi.resetModules()
    if (own) await readAddresses(own)
    const html = readFileSync(join(import.meta.dirname, '../index.html'), 'utf8')
    document.body.replaceChildren(...new DOMParser().parseFromString(html, 'text/html').querySelectorAll('main, dialog'))
    document.querySelector<HTMLInputElement>('#address')!.value = local
    await import('../src/main')
    button().click()
    // An undecided permission is waited on for a second after the failed request.
    await vi.waitFor(() => expect(button().textContent).toBe('Try again'), { timeout: 3000 })
    const checks = [...document.querySelectorAll('[role=listitem]')].map(item => item.textContent)
    expect(checks[0]).toMatch(shown ? /^If your browser asks about your local network, allow it\.$/ : first)
    expect(checks[shown ? 1 : 0]).toMatch(first)
    window.dispatchEvent(new Event('pagehide'))
  }
})

it('keeps HTTP and HTTPS saved separately and clears the warning when switching hosts', async () => {
  const secure = local.replace('http:', 'https:')
  localStorage.setItem(savedHostsKey, JSON.stringify([{ origin: secure, lastUse: 1 }]))
  document.querySelector<HTMLInputElement>('#address')!.value = local
  await checkHost()
  expect(savedOrigins()).toEqual([local, secure])
  expect([...document.querySelectorAll('#saved-hosts li button:first-child')].map(choose => choose.textContent))
    .toEqual([local + ' Not encrypted', secure])
  expect(document.querySelector('#saved-hosts li button:last-child')!.getAttribute('aria-label')).toBe('Forget ' + local)
  window.dispatchEvent(new Event('storage'))
  expect(savedOrigins()).toEqual([local, secure])
  document.querySelector<HTMLButtonElement>('#saved-hosts li:last-child button')!.click()
  expect(document.querySelector<HTMLElement>('#unencrypted')!.hidden).toBe(true)
  expect(document.querySelector<HTMLInputElement>('#address')!.value).toBe(secure)
  await vi.waitFor(() => expect(button().textContent).toBe('Join'))
  expect(requests).toEqual([offerPath, offerPath])
  document.querySelector<HTMLButtonElement>('#saved-hosts li:last-child button:last-child')!.click()
  expect(savedOrigins()).toEqual([secure])
})

it.each([
  ['https://192-168-1-5.local-ip.co:13337', 'https://192-168-1-5.local-ip.co:13337'],
  [local, local], ['192.168.1.5', local],
])('prefills QR address %s without fetching or joining', async (host, expected) => {
  location.hash = '#host=' + host
  await import('../src/main')
  expect(document.querySelector<HTMLInputElement>('#address')!.value).toBe(expected)
  expect(location.hash).toBe('')
  expect(requests).toEqual([])
  expect(Control.sockets).toHaveLength(0)
  expect(localStorage.getItem(savedHostsKey)).toBeNull()
})

it('loads recent hosts in order, normalizes origins and keeps at most 20', async () => {
  const entries = Array.from({ length: 21 }, (_, i) => ({ origin: `https://host${i}.example`, lastUse: i }))
  entries.push({ origin: 'https://HOST20.example:443/', lastUse: 21 })
  localStorage.setItem(savedHostsKey, JSON.stringify(entries))
  await import('../src/main')
  expect(savedOrigins()).toEqual(entries.slice(1, 21).reverse().map(entry => entry.origin))
  expect(requests).toEqual([])
  expect(Control.sockets).toHaveLength(0)
})

it('remembers valid offers, moves returning hosts first and evicts the oldest', async () => {
  const entries = Array.from({ length: 20 }, (_, i) => ({ origin: `https://host${i}.example`, lastUse: i }))
  localStorage.setItem(savedHostsKey, JSON.stringify(entries))
  await checkHost()
  expect(savedOrigins()).toEqual([origin, ...entries.slice(1).reverse().map(entry => entry.origin)])
  const address = document.querySelector<HTMLInputElement>('#address')!
  address.value = 'https://host1.example/'
  address.dispatchEvent(new Event('input'))
  button().click()
  await vi.waitFor(() => expect(button().textContent).toBe('Join'))
  expect(savedOrigins()).toEqual(['https://host1.example', origin, ...entries.slice(2).reverse().map(entry => entry.origin)])
  const saved = JSON.parse(localStorage.getItem(savedHostsKey)!)
  expect(saved.map((entry: { origin: string }) => entry.origin)).toEqual(savedOrigins())
  expect(saved[0]).toEqual({ origin: 'https://host1.example', lastUse: expect.any(Number) })
  expect(saved[0].lastUse).toBeGreaterThanOrEqual(saved[1].lastUse)
  expect(saved).toHaveLength(20)
  expect(Control.sockets).toHaveLength(0)
})

it('does not remember an invalid offer', async () => {
  offered = 0
  await import('../src/main')
  button().click()
  await vi.waitFor(() => expect(document.querySelector('output')?.textContent).toMatch(/invalid or incompatible/))
  expect(localStorage.getItem(savedHostsKey)).toBeNull()
  expect(savedOrigins()).toEqual([])
})

it('connects to a saved address at once and forgets it persistently', async () => {
  const saved = { origin: 'https://second.example', lastUse: 1 }
  localStorage.setItem(savedHostsKey, JSON.stringify([saved]))
  await checkHost()
  const rows = document.querySelectorAll('#saved-hosts li')
  expect(rows).toHaveLength(2)
  rows[1].querySelector('button')!.click()
  expect(document.querySelector<HTMLInputElement>('#address')!.value).toBe(saved.origin)
  await vi.waitFor(() => expect(button().textContent).toBe('Join'))
  expect(requests).toEqual([offerPath, offerPath])
  expect(Control.sockets).toHaveLength(0)
  expect(savedOrigins()).toEqual([saved.origin, origin])
  document.querySelector<HTMLButtonElement>('.host-forget')!.click()
  expect(savedOrigins()).toEqual([origin])
  expect(JSON.parse(localStorage.getItem(savedHostsKey)!)).toEqual([{ origin, lastUse: expect.any(Number) }])
  expect(requests).toEqual([offerPath, offerPath])
  expect(Control.sockets).toHaveLength(0)
})

it('moves focus to a heading when a host is forgotten', async () => {
  localStorage.setItem(savedHostsKey, JSON.stringify([{ origin: 'https://second.example', lastUse: 1 }]))
  await checkHost()
  const forget = () => document.querySelector<HTMLButtonElement>('#saved-hosts li button:last-child')!
  forget().focus()
  forget().click()
  expect(document.activeElement).toBe(document.querySelector('#saved-hosts legend'))
  // The list is hidden with its last host, so the page heading takes focus.
  forget().focus()
  forget().click()
  expect(document.activeElement).toBe(document.querySelector('#hosts h1'))
})

it.each([
  ['extra controls', () => extra()],
  ['prediction', () => prediction()!],
])('keeps focus on the %s switch through the check it starts', async (_, choice) => {
  await checkHost()
  await openSettings()
  choice().focus()
  await choose(choice())
  expect(document.activeElement).toBe(choice())
})

it('keeps settings focused when the new offer is invalid', async () => {
  await checkHost()
  await openSettings()
  extra().focus()
  offered = 0
  extra().click()
  await vi.waitFor(() => expect(document.querySelector('output')!.textContent).toMatch(/invalid or incompatible/))
  expect(document.activeElement).toBe(extra())
})

it('leaves focus where the player moved it during the check a switch started', async () => {
  await checkHost()
  await openSettings()
  extra().focus()
  extra().click()
  document.querySelector<HTMLButtonElement>('.panel-resume')!.click()
  const name = document.querySelector<HTMLInputElement>('#player')!
  name.focus()
  await vi.waitFor(() => expect(button().textContent).toBe('Join'))
  expect(document.activeElement).toBe(name)
})

it('keeps focus in the saved list when it is redrawn', async () => {
  const hosts = ['https://first.example', 'https://second.example'].map((origin, i) => ({ origin, lastUse: 2 - i }))
  const redraw = (saved: typeof hosts) => {
    localStorage.setItem(savedHostsKey, JSON.stringify(saved))
    window.dispatchEvent(new Event('storage'))
  }
  localStorage.setItem(savedHostsKey, JSON.stringify(hosts))
  await import('../src/main')
  const row = (index: number, control: string) =>
    document.querySelectorAll('#saved-hosts li')[index]!.querySelector<HTMLButtonElement>(control)!
  for (const control of ['.host-choose', '.host-forget']) {
    row(1, control).focus()
    redraw([{ ...hosts[1]!, lastUse: 3 }, hosts[0]!])
    expect(document.activeElement).toBe(row(0, control))
    redraw(hosts)
    expect(document.activeElement).toBe(row(1, control))
  }
  redraw([hosts[0]!])
  expect(document.activeElement).toBe(document.querySelector('#saved-hosts legend'))
  // The heading of the list goes with its last host, so the page heading takes focus.
  redraw([])
  expect(document.activeElement).toBe(document.querySelector('#hosts h1'))
  redraw(hosts)
  row(0, '.host-choose').focus()
  redraw([])
  expect(document.activeElement).toBe(button())
})

it.each([
  '{', '{}', 'null', '[null]',
  JSON.stringify([{ origin: 'https://host.example', lastUse: 'yesterday' }]),
  JSON.stringify([{ origin: 'http://host.example', lastUse: 1 }]),
  JSON.stringify([{ origin: 'https://host.example/path', lastUse: 1 }]),
  JSON.stringify([{ origin: 'https://host.example/<img>', lastUse: 1 }]),
  JSON.stringify([{ origin: 'https://host.example', lastUse: -1 }]),
])('treats corrupt saved hosts as empty (%s)', async data => {
  localStorage.setItem(savedHostsKey, data)
  await import('../src/main')
  expect(savedOrigins()).toEqual([])
  expect(document.querySelector<HTMLElement>('#saved-hosts')?.hidden).toBe(true)
  expect(requests).toEqual([])
})

it('can still check and join when storage is unavailable', async () => {
  const denied = () => { throw new DOMException('Storage denied', 'SecurityError') }
  vi.stubGlobal('localStorage', { getItem: denied, setItem: denied })
  await checkHost()
  expect(savedOrigins()).toEqual([])
  expect(document.querySelector<HTMLElement>('#saved-hosts')?.hidden).toBe(true)
  button().click()
  await socketAt(0, 'A')
})

it('can still check when storage is absent or a write fails', async () => {
  vi.stubGlobal('localStorage', undefined)
  await import('../src/main')
  expect(savedOrigins()).toEqual([])
  const denied = () => { throw new DOMException('Storage full', 'QuotaExceededError') }
  vi.stubGlobal('localStorage', { getItem: () => '[]', setItem: denied })
  button().click()
  await vi.waitFor(() => expect(button().textContent).toBe('Join'))
  expect(savedOrigins()).toEqual([])
  expect(Control.sockets).toHaveLength(0)
})

it.each(['http://host', 'https://user@host', 'https://host/path', 'https://host?seat=1',
  'https://host#other', 'https://host&host=https://second', 'https://host:0', 'https://host%2fpath',
  'https://client.example/#host=192.168.1.5'])(
  'rejects a malformed QR address %s without connecting', async host => {
    location.hash = '#host=' + host
    await import('../src/main')
    expect(document.querySelector<HTMLInputElement>('#address')!.value).toBe('')
    expect(location.hash).toBe('')
    expect(requests).toEqual([])
    expect(Control.sockets).toHaveLength(0)
  },
)

it('checks the host a pasted link names, shows its address and waits for Join', async () => {
  const address = document.querySelector<HTMLInputElement>('#address')!
  address.value = '  https://site.example/play/#host=192.168.1.5  '
  const fetched = vi.spyOn(globalThis, 'fetch')
  await import('../src/main')
  expect(address.value).toContain('#host=')
  button().click()
  await vi.waitFor(() => expect(button().textContent).toBe('Join'))
  expect(address.value).toBe(local)
  expect(fetched.mock.calls.map(call => call[0])).toEqual([local + offerRequest])
  expect(savedOrigins()).toEqual([local])
  expect(Control.sockets).toHaveLength(0)
})

it('keeps a refused link in the box and explains it like a refused address', async () => {
  const address = document.querySelector<HTMLInputElement>('#address')!
  const link = 'https://site.example/#host=http://203.0.113.9:13337'
  address.value = link
  await import('../src/main')
  button().click()
  await vi.waitFor(() => expect(document.querySelector('output')!.textContent)
    .toBe('Enter HTTPS, localhost, or a home or Tailscale IPv4 address.'))
  expect(address.value).toBe(link)
  expect(button().textContent).toBe('Connect')
  expect(requests).toEqual([])
})

it('discards the previous offer when a new QR link opens in the same tab', async () => {
  await checkHost()
  location.hash = '#host=https://second.example'
  window.dispatchEvent(new Event('hashchange'))
  expect(document.querySelector<HTMLInputElement>('#address')!.value).toBe('https://second.example')
  expect(button().textContent).toBe('Connect')
  expect(location.hash).toBe('')
  expect(requests).toEqual([offerPath])
  expect(Control.sockets).toHaveLength(0)
})

it('keeps the selected host when scanning another code during join and play', async () => {
  await checkHost()
  button().click()
  function scan() {
    location.hash = '#host=https://second.example'
    window.dispatchEvent(new Event('hashchange'))
    expect(location.hash).toBe('')
    expect(document.querySelector<HTMLInputElement>('#address')!.value).toBe(origin)
  }
  scan()
  const socket = await socketAt(0, 'A')
  scan()
  expect(socket.sent.some(record => record.type === 'leave')).toBe(false)
  expect(requests).toEqual([offerPath, profilePath, predictorPath])
  expect(Control.sockets).toHaveLength(1)
})

const scanButton = () => document.querySelector<HTMLButtonElement>('#scan')!
const scanner = () => document.querySelector<HTMLDialogElement>('#scanner')!

// A camera that is never given, so only the request for it is seen.
function stubCamera() {
  const getUserMedia = vi.fn(() => new Promise<MediaStream>(() => {}))
  vi.stubGlobal('navigator', { mediaDevices: Object.assign(new EventTarget(), {
    getUserMedia, enumerateDevices: async () => [{ kind: 'videoinput' }],
  }) })
  return getUserMedia
}

// Joins, then drops the connection with the reconnect's offer held until released.
async function holdReconnect(timed = false) {
  await checkHost()
  button().click()
  const first = await socketAt(0, 'A')
  const served = globalThis.fetch
  let release!: () => void
  const held = new Promise<void>(resolve => { release = resolve })
  vi.stubGlobal('fetch', async (...args: Parameters<typeof fetch>) => {
    await held
    return served(...args)
  })
  if (timed) vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
  first.onclose()
  expect(document.querySelector('output')!.textContent).toBe('Reconnecting…')
  return release
}

it('cannot open the scanner over a session that is reconnecting', async () => {
  const getUserMedia = stubCamera()
  vi.stubGlobal('Worker', class { postMessage() {} terminate() {} })
  const release = await holdReconnect()
  await vi.waitFor(() => expect(scanButton().hidden).toBe(false))
  expect(scanButton().disabled).toBe(true)
  scanButton().click()
  release()
  await socketAt(1, 'A')
  expect(document.querySelector<HTMLElement>('#hosts')!.parentElement!.hidden).toBe(true)
  expect(scanButton().disabled).toBe(true)
  expect(scanner().open).toBe(false)
  expect(getUserMedia).not.toHaveBeenCalled()
})

it('offers scanning again when a reconnect fails', async () => {
  stubCamera()
  const release = await holdReconnect(true)
  missing = offerPath
  release()
  await vi.advanceTimersByTimeAsync(29_999)
  expect(scanButton().disabled).toBe(true)
  await vi.advanceTimersByTimeAsync(1)
  expect(statusText()).toContain('Could not reconnect')
  expect(button().textContent).toBe('Try again')
  expect(scanButton().disabled).toBe(false)
})

it('asks for no camera when the scanner\u2019s worker cannot be created', async () => {
  const getUserMedia = stubCamera()
  vi.stubGlobal('Worker', class { constructor() { throw new DOMException('Blocked', 'SecurityError') } })
  await import('../src/main')
  await vi.waitFor(() => expect(scanButton().hidden).toBe(false))
  scanButton().click()
  expect(scanner().open).toBe(true)
  expect(scanner().querySelector('.scan-notice')!.textContent).toBe('The scanner did not load. Enter the address instead.')
  expect(getUserMedia).not.toHaveBeenCalled()
})

it('joins and reconnects from an origin without the address page', async () => {
  const form = document.querySelector<HTMLFormElement>('#hosts')!
  const fields = form.querySelector('#identity')!
  const header = form.querySelector('header')!
  const action = form.querySelector('#action')!
  const status = form.querySelector('output')!
  form.replaceChildren(header, fields, action, status)
  document.querySelector('#scanner')!.remove()
  const { createJoin } = await import('../src/join')
  await createJoin(form).start(origin)
  expect(button().textContent).toBe('Join')
  player().value = 'Alex'
  player().dispatchEvent(new Event('input'))
  await openSettings()
  await choose(extra())
  button().click()
  const first = await socketAt(0, 'C', 2)
  first.onclose()
  const second = await socketAt(1, 'C', 3)
  expect(second.url).toBe(first.url)
  expect(requests).toEqual([offerPath, offerPath, offerPath])
  expect(localStorage.getItem(savedHostsKey)).toBeNull()
})
const joinKey = 'couch-client.join'
const player = () => document.querySelector<HTMLInputElement>('#player')!
const automatic = () => document.querySelector<HTMLInputElement>('#automatic')!
const saved = () => document.querySelector<HTMLButtonElement>('.host-choose')!
const rememberLocal = () => localStorage.setItem(savedHostsKey, JSON.stringify([{ origin: local, lastUse: 1 }]))

it('asks for a name only after Connect on first start, even with a host link', async () => {
  location.hash = '#host=' + origin
  await import('../src/main')
  expect(player().closest('[hidden]')).not.toBeNull()
  expect(button().textContent).toBe('Connect')
  expect(requests).toEqual([])
  button().click()
  await vi.waitFor(() => expect(button().textContent).toBe('Join'))
  expect(player().closest('[hidden]')).toBeNull()
  expect(player().value).toBe('')
  expect(automatic().checked).toBe(false)
  expect(Control.sockets).toHaveLength(0)
})

it('joins a picked saved host automatically with the edited name and keeps the HTTP warning', async () => {
  rememberLocal()
  localStorage.setItem(joinKey, JSON.stringify({ name: 'Bea', automatic: true, layer: 'A' }))
  location.hash = '#host=' + origin
  await import('../src/main')
  expect(requests).toEqual([])
  expect(player().value).toBe('Bea')
  expect(automatic().checked).toBe(true)
  player().value = 'Alex'
  player().dispatchEvent(new Event('input'))
  saved().click()
  const first = await socketAt(0, 'B')
  expect(document.querySelector<HTMLElement>('#unencrypted')!.hidden).toBe(false)
  expect(JSON.parse(localStorage.getItem(joinKey)!)).toMatchObject({ name: 'Alex', automatic: true, layer: 'A' })
  expect(first.url).toContain('192.168.1.5')
  expect(Control.sockets).toHaveLength(1)
})

it.each(['{', '[]', 'null', 'false', ...['   ', 'Sam\nLee', '🦀'.repeat(65), '\ud800', 1]
  .map(name => JSON.stringify({ name, automatic: true }))])('never joins with a broken saved name (%s)', async raw => {
  localStorage.setItem(joinKey, raw)
  await import('../src/main')
  expect(player().value).toBe('')
  button().click()
  await vi.waitFor(() => expect(button().textContent).toBe('Join'))
  expect(Control.sockets).toHaveLength(0)
  expect(document.querySelector('#identity')!.hasAttribute('hidden')).toBe(false)
})

it('shows a name on later starts without a saved host and ignores broken switches', async () => {
  localStorage.setItem(joinKey, JSON.stringify({ name: 'Alex', automatic: 'true', layer: 'D' }))
  await import('../src/main')
  expect(player().closest('[hidden]')).toBeNull()
  expect(automatic().checked).toBe(false)
  button().click()
  await vi.waitFor(() => expect(button().textContent).toBe('Join'))
  expect(Control.sockets).toHaveLength(0)
  button().click()
  await socketAt(0, 'A')
})

it('does not join again after leaving until the player picks a host', async () => {
  localStorage.setItem(joinKey, JSON.stringify({ name: 'Alex', automatic: true, layer: 'C' }))
  await import('../src/main')
  button().click()
  const first = await socketAt(0, 'C')
  const leave = vi.mocked(streamView).mock.lastCall![5]
  leave({ type: 'leave' })
  expect(first.sent.at(-1)).toMatchObject({ type: 'leave' })
  expect(button().textContent).toBe('Connect')
  expect(document.querySelector('output')!.textContent).toBe('Left session.')
  expect(requests).toEqual([offerPath])
  saved().click()
  await socketAt(1, 'C')
  expect(requests).toEqual([offerPath, offerPath])
})

it('changes layers in play through a new offer, keeping the current name and manual seat', async () => {
  await checkHost()
  button().click()
  await socketAt(0, 'A')
  vi.mocked(streamView).mock.lastCall![11]('two')
  const second = await socketAt(1, 'A')
  const { preferences } = await import('../src/join/preferences')
  preferences.name = 'Bea'
  preferences.layer = 'B'
  expect(second.sent.at(-1)).toMatchObject({ type: 'leave' })
  const third = await socketAt(2, 'B')
  expect(third.sent[0]).toMatchObject({ seatId: 'two' })
  expect(requests.slice(-2)).toEqual([offerPath, profilePath])
  expect(JSON.parse(localStorage.getItem(joinKey)!)).toMatchObject({ name: 'Bea', layer: 'B' })
})

it('does not join automatically after a failed offer', async () => {
  localStorage.setItem(joinKey, JSON.stringify({ name: 'Alex', automatic: true, layer: 'A' }))
  offered = 0
  await import('../src/main')
  button().click()
  await vi.waitFor(() => expect(document.querySelector('output')?.textContent).toMatch(/invalid or incompatible/))
  expect(Control.sockets).toHaveLength(0)
})

const alex = { id: 'one', name: 'Alex', devices: 1, joinable: true }
const bea = { id: 'two', name: 'Bea', devices: 2, joinable: true, host: true }
const list = { revision: 1, nameEntry: true, players: [alex, bea] }
const rows = () => [...document.querySelectorAll<HTMLButtonElement>('#players button')]
const statusText = () => document.querySelector('output')!.textContent
const hidden = (element: HTMLElement) => Boolean(element.closest('[hidden]'))

async function selectPlayer(data: object | string = list, extra: object = {}) {
  offered = 1
  offerExtra = { minor: 1, players: true, ...extra }
  snapshot = data
  const { createJoin } = await import('../src/join')
  const join = createJoin(document.querySelector<HTMLFormElement>('#hosts')!)
  vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
  await join.start(origin)
  return join
}

function openSocket(index = 0) {
  expect(Control.sockets).toHaveLength(index + 1)
  const socket = Control.sockets[index]
  socket.onopen()
  return socket
}

it('waits for a player choice without an automatic join control, even with a saved name and no rows', async () => {
  automatic().parentElement!.remove()
  localStorage.setItem(joinKey, JSON.stringify({ name: 'Sam', automatic: true }))
  await selectPlayer({ ...list, players: [] })
  expect(requests).toEqual([offerPath, playersPath])
  expect(Control.sockets).toHaveLength(0)
  expect(player().value).toBe('Sam')
  expect(document.activeElement).toBe(player())
  button().click()
  expect(openSocket().sent[0]).toMatchObject({ type: 'join', name: 'Sam' })
})

it.each(['cancel', 'leave'])('returns to hosted player selection after %s', async action => {
  automatic().parentElement!.remove()
  await selectPlayer()
  rows()[0].click()
  if (action === 'cancel') button().click()
  else {
    await socketAt(0, 'C', 1, {}, alex.id)
    vi.mocked(streamView).mock.lastCall![5]({ type: 'leave' })
  }
  await vi.advanceTimersByTimeAsync(0)
  expect(requests).toEqual([offerPath, playersPath, offerPath, playersPath])
  expect(rows()).toHaveLength(2)
  expect(Control.sockets).toHaveLength(1)
  expect(button().textContent).toBe('Join')
})

it.each([true, false])('moves focus when the last hosted row goes away (name entry %s)', async canType => {
  automatic().parentElement!.remove()
  await selectPlayer({ ...list, nameEntry: false })
  expect(document.activeElement).toBe(rows()[0])
  snapshot = { revision: 2, nameEntry: canType, players: [{ ...bea, joinable: false, reason: 'Away' }] }
  await vi.advanceTimersByTimeAsync(1000)
  expect(document.activeElement).toBe(canType ? player() : document.querySelector('.entry-gear'))
})

it.each([
  ['', 'Sam'], ['?name=Mary+Jane', 'Mary Jane'], ['?name=%0A', 'Sam'],
])('starts the hosted picker on its own origin with the name from storage or the link (%s)', async (query, name) => {
  vi.stubEnv('MODE', 'hosted')
  vi.stubGlobal('location', new URL('http://game.local:1234/' + query + '#host=https://other.example'))
  localStorage.setItem(joinKey, JSON.stringify({ name: 'Sam', automatic: true }))
  offered = 1
  offerExtra = { minor: 1, players: true }
  snapshot = { ...list, nameEntry: false }
  const html = readFileSync(join(import.meta.dirname, '../hosted.html'), 'utf8')
  document.body.replaceChildren(new DOMParser().parseFromString(html, 'text/html').querySelector('main')!)
  await import('../src/hosted')
  await vi.waitFor(() => expect(rows()).toHaveLength(2))
  expect(origins).toEqual([location.origin, location.origin])
  expect(requests).toEqual([offerPath, playersPath])
  expect(player().value).toBe(name)
  expect(document.activeElement).toBe(rows()[0])
  expect(Control.sockets).toHaveLength(0)
  expect(document.querySelector('#automatic, #address, #scanner')).toBeNull()
  await openSettings()
  await vi.waitFor(() => expect(extra()).toBeDefined())
  expect(setting('Join automatically next time')).toBeUndefined()
})

it('lists players, including shared screens and a disabled reason, and joins a row by ID', async () => {
  localStorage.setItem(joinKey, JSON.stringify({ name: 'Sam' }))
  await selectPlayer({ ...list, players: [...list.players, { ...alex, id: 'three', joinable: false, reason: 'Away' }] })
  expect(requests).toEqual([offerPath, playersPath])
  expect(player().value).toBe('Sam')
  expect(hidden(player())).toBe(false)
  expect(button().textContent).toBe('Join')
  expect(rows()[0].textContent).toBe('Alex')
  expect(rows()[1].textContent).toMatch(/Bea.*Host.*2 devices/)
  expect(rows()[2].disabled).toBe(true)
  expect(rows()[2].textContent).toContain('Away')
  automatic().click()
  rows()[1].click()
  const socket = openSocket()
  expect(socket.sent[0]).toMatchObject({ name: 'Bea', playerId: 'two', layer: 'C' })
  expect(socket.sent[0]).not.toHaveProperty('seatId')
  expect(JSON.parse(localStorage.getItem(joinKey)!)).toMatchObject({ name: 'Bea', automatic: true })
  await vi.advanceTimersByTimeAsync(3000)
  expect(requests).toHaveLength(2)
})

it('keeps the player list, hides name entry and moves the checkbox below it when required', async () => {
  const join = await selectPlayer({ ...list, nameEntry: false })
  expect(hidden(player())).toBe(true)
  expect(hidden(button())).toBe(true)
  expect(hidden(automatic())).toBe(false)
  expect(rows()[1].compareDocumentPosition(automatic()) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy()
  document.querySelector('form')!.requestSubmit()
  expect(Control.sockets).toHaveLength(0)
  expect(statusText()).not.toContain('Enter a player name')
  join.reset()
  expect(rows()).toHaveLength(0)
  expect(automatic().closest('#identity')).not.toBeNull()
  expect(hidden(button())).toBe(false)
})

it('refreshes the player list each second without losing focus or editing the name', async () => {
  const join = await selectPlayer()
  player().value = 'Jo '
  player().dispatchEvent(new Event('input'))
  const focused = rows()[1]
  focused.focus()
  snapshot = { ...list, revision: 2, players: [{ ...bea, devices: 5 }, alex] }
  await vi.advanceTimersByTimeAsync(999)
  expect(requests).toHaveLength(2)
  await vi.advanceTimersByTimeAsync(1)
  expect(requests).toHaveLength(3)
  expect(document.activeElement).toBe(focused)
  expect(rows()[0]).toBe(focused)
  expect(focused.textContent).toContain('5 devices')
  snapshot = { ...list, revision: 3, players: [alex] }
  await vi.advanceTimersByTimeAsync(1000)
  expect(document.activeElement).toBe(rows()[0])
  expect(player().value).toBe('Jo ')
  join.reset()
  await vi.advanceTimersByTimeAsync(2000)
  expect(requests).toHaveLength(4)
})

it.each([true, false])('uses a name form for an empty player list with nameEntry=%s and no saved name', async nameEntry => {
  await selectPlayer({ ...list, nameEntry, players: [] })
  expect(requests).toEqual([offerPath, playersPath])
  expect(hidden(player())).toBe(false)
  expect(player().value).toBe('')
  button().click()
  expect(Control.sockets).toHaveLength(0)
  player().value = 'Jo'
  player().dispatchEvent(new Event('input'))
  await vi.advanceTimersByTimeAsync(1000)
  expect(Control.sockets).toHaveLength(0)
  button().click()
  expect(openSocket().sent[0]).toMatchObject({ name: 'Jo' })
})

it.each([true, false])('joins by saved name with automatic=%s and an empty player list', async automatic => {
  localStorage.setItem(joinKey, JSON.stringify({ name: 'Alex', automatic }))
  await selectPlayer({ ...list, players: [] })
  expect(requests).toEqual(automatic ? [offerPath] : [offerPath, playersPath])
  const socket = openSocket()
  expect(socket.sent[0]).toMatchObject({ name: 'Alex' })
  expect(socket.sent[0]).not.toHaveProperty('playerId')
})

it('uses the existing name form without the players switch even with a saved name', async () => {
  localStorage.setItem(joinKey, JSON.stringify({ name: 'Alex' }))
  await selectPlayer(list, { players: undefined })
  expect(requests).toEqual([offerPath])
  expect(hidden(player())).toBe(false)
  expect(Control.sockets).toHaveLength(0)
  button().click()
  expect(openSocket().sent[0]).toMatchObject({ name: 'Alex' })
})

it.each([
  [['en', 'ja'], 'en'], [['ja'], undefined], [undefined, undefined],
] as const)('sends a language on join only for a match in %j', async (languages, lang) => {
  await selectPlayer(list, { languages })
  rows()[0].click()
  const join = openSocket().sent[0]
  if (lang) expect(join).toMatchObject({ lang, playerId: 'one', minor: 1 })
  else expect(join).not.toHaveProperty('lang')
})

it('shows the local catalogue text for a malformed list returned by the core', async () => {
  const catalogue = { 'join.invalid_player_list': 'Ungültige Spielerliste.' }
  vi.doMock('../src/i18n', async () => {
    const original = await vi.importActual<typeof import('../src/i18n')>('../src/i18n')
    return { ...original, language: 'de', choices: ['de'], t: (key: Parameters<typeof original.t>[0]) =>
      key === 'join.invalid_player_list' ? catalogue[key] : original.t(key) }
  })
  try {
    const request = vi.spyOn(globalThis, 'fetch')
    await selectPlayer('{"revision":1,"revision":2,"nameEntry":true,"players":[]}')
    expect(request.mock.calls[0][0]).toBe(origin + offerPath + '?minor=1&lang=de')
    expect(statusText()).toBe('Ungültige Spielerliste.')
    expect(rows()).toHaveLength(0)
  } finally {
    vi.doUnmock('../src/i18n')
  }
})

it('refuses a malformed player list in full, then retries without making another offer', async () => {
  await selectPlayer('{"revision":1,"revision":2,"nameEntry":true,"players":[]}')
  expect(statusText()).toBe('Invalid player list.')
  expect(button().textContent).toBe('Try again')
  expect(rows()).toHaveLength(0)
  snapshot = list
  await vi.advanceTimersByTimeAsync(2000)
  expect(requests).toHaveLength(2)
  button().click()
  await vi.advanceTimersByTimeAsync(0)
  expect(rows()).toHaveLength(2)
  expect(requests).toEqual([offerPath, playersPath, playersPath])
})

it.each(['place-taken', 'name-unknown'])('retries a missing picked player once by name, then handles %s', async code => {
  await selectPlayer()
  rows()[1].click()
  snapshot = { ...list, revision: 2, players: [alex] }
  openSocket().receive({ type: 'denied', code: 'place-taken', text: 'That place is taken.' })
  await vi.advanceTimersByTimeAsync(0)
  expect(document.body.textContent).not.toContain('That place is taken.')
  const second = openSocket(1)
  expect(second.sent[0]).toMatchObject({ name: 'Bea', viewGeneration: 2 })
  expect(second.sent[0]).not.toHaveProperty('playerId')
  second.receive({ type: 'seat', seatId: 'seat', playerId: 'assigned' })
  second.receive({ type: 'denied', code, text: 'Host refusal.' })
  await vi.advanceTimersByTimeAsync(3000)
  expect(Control.sockets).toHaveLength(2)
  expect(rows()).toHaveLength(1)
  expect(rows()[0].textContent).toBe('Alex')
  expect(document.querySelector('.join-notice')).toBeNull()
  expect(document.body.textContent).not.toContain('Host refusal.')
})

it('does not retry a typed name after seat and place-taken', async () => {
  await selectPlayer()
  player().value = 'Charlie'
  player().dispatchEvent(new Event('input'))
  button().click()
  const socket = openSocket()
  expect(socket.sent[0]).not.toHaveProperty('playerId')
  socket.receive({ type: 'seat', seatId: 'seat', playerId: 'assigned' })
  socket.receive({ type: 'denied', code: 'place-taken', text: 'That place is taken.' })
  await vi.advanceTimersByTimeAsync(0)
  expect(Control.sockets).toHaveLength(1)
  expect(rows()).toHaveLength(2)
  expect(document.body.textContent).not.toContain('That place is taken.')
})

it('returns from name-unknown to a fresh player list, silently and without repeating the join', async () => {
  const code = 'name-unknown'
  localStorage.setItem(joinKey, JSON.stringify({ name: 'Sam', automatic: true }))
  await selectPlayer()
  snapshot = { ...list, revision: 2, players: [alex] }
  openSocket().receive({ type: 'denied', code, text: 'Choose another player.' })
  await vi.advanceTimersByTimeAsync(0)
  expect(rows()).toHaveLength(1)
  expect(rows()[0].textContent).toBe('Alex')
  expect(document.querySelector('.join-notice')).toBeNull()
  expect(document.body.textContent).not.toContain('Choose another player.')
  expect(Control.sockets).toHaveLength(1)
  rows()[0].click()
  expect(openSocket(1).sent[0]).toMatchObject({ playerId: 'one', viewGeneration: 2 })
})

const refused = (code: string) => ({ autoSeat: false, refusal: { code, text: 'Cannot join now.' } })

it.each(['offer', 'denied'])('waits for access after an %s refusal and continues when allowed', async from => {
  localStorage.setItem(joinKey, JSON.stringify({ name: 'Alex', automatic: true }))
  const off = refused('access-off')
  const joined = from === 'denied'
  await selectPlayer(list, joined ? {} : off)
  if (joined) {
    offerExtra = { minor: 1, ...off }
    openSocket().receive({ type: 'denied', ...off.refusal })
  }
  expect(statusText()).toBe(english['join.access_off'])
  await vi.advanceTimersByTimeAsync(1999)
  expect(requests).toHaveLength(1)
  await vi.advanceTimersByTimeAsync(1)
  expect(requests).toHaveLength(2)
  expect(statusText()).toBe(english['join.access_off'])
  offerExtra = { minor: 1, players: true }
  await vi.advanceTimersByTimeAsync(2000)
  expect(requests).toEqual([offerPath, offerPath, offerPath])
  expect(openSocket(Number(joined)).sent[0]).toMatchObject({ name: 'Alex', viewGeneration: joined ? 2 : 1 })
})

it.each([
  ['direct', 'offer'], ['direct', 'denial'],
  ['address', 'offer'], ['address', 'denial'],
])('keeps waiting through a failed access check (%s, %s)', async (page, from) => {
  const off = refused('access-off')
  const picked = from === 'denial'
  if (!picked) localStorage.setItem(joinKey, JSON.stringify({ name: 'Alex', automatic: true }))
  const initial = picked ? {} : off
  if (page === 'direct') await selectPlayer(list, initial)
  else {
    offered = 1
    snapshot = list
    offerExtra = { minor: 1, players: true, ...initial }
    await import('../src/main')
    vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
    button().click()
    await vi.advanceTimersByTimeAsync(0)
  }
  if (picked) {
    rows()[1].click()
    openSocket().receive({ type: 'denied', ...off.refusal })
  }
  expect(statusText()).toBe(english['join.access_off'])
  const fetchOffer = fetch
  const failed = vi.fn().mockRejectedValue(new TypeError('Network error'))
  vi.stubGlobal('fetch', failed)
  await vi.advanceTimersByTimeAsync(2000)
  expect(failed).toHaveBeenCalledOnce()
  expect(statusText()).toBe(english['join.access_off'])
  expect(document.querySelector<HTMLButtonElement>('#copy-report')!.hidden).toBe(true)
  vi.stubGlobal('fetch', fetchOffer)
  offerExtra = { minor: 1, players: true }
  await vi.advanceTimersByTimeAsync(1999)
  expect(requests.filter(path => path === offerPath)).toHaveLength(1)
  await vi.advanceTimersByTimeAsync(1)
  expect(openSocket(Number(picked)).sent[0]).toMatchObject(picked ? { name: 'Bea', playerId: 'two' } : { name: 'Alex' })
})

it('keeps the picked player when the layer changes while waiting for access', async () => {
  await selectPlayer()
  rows()[1].click()
  openSocket().receive({ type: 'denied', ...refused('access-off').refusal })
  offered = layers.length
  await openSettings()
  extra().click()
  await vi.advanceTimersByTimeAsync(2000)
  expect(openSocket(1).sent[0]).toMatchObject({ name: 'Bea', playerId: 'two', layer: 'C' })
})

it('cancels the access retry when the player changes host', async () => {
  const join = await selectPlayer(list, refused('access-off'))
  join.reset()
  await vi.advanceTimersByTimeAsync(4000)
  expect(requests).toHaveLength(1)
})

it('stops waiting after a failed access check when the address changes', async () => {
  offerExtra = { minor: 1, ...refused('access-off') }
  await import('../src/main')
  vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
  button().click()
  await vi.advanceTimersByTimeAsync(0)
  missing = offerPath
  await vi.advanceTimersByTimeAsync(2000)
  missing = ''
  offerExtra = { minor: 1 }
  const address = document.querySelector<HTMLInputElement>('#address')!
  address.value = local
  address.dispatchEvent(new Event('input'))
  await vi.advanceTimersByTimeAsync(4000)
  expect(requests).toEqual([offerPath, offerPath])
  expect(statusText()).toBe('')
})

it.each(['picture-unsupported', 'future-code'])('shows the text for %s from both offer and denial', async code => {
  const problem = refused(code)
  const join = await selectPlayer(list, problem)
  expect(statusText()).toBe(code === 'picture-unsupported' ? english['join.picture_unsupported'] : problem.refusal.text)
  const retry = code === 'picture-unsupported'
  expect(button().textContent).toBe(retry ? 'Try again' : 'Connect')
  offerExtra = { minor: 1, players: true }
  if (retry) button().click()
  else await join.start(origin)
  await vi.advanceTimersByTimeAsync(0)
  rows()[0].click()
  openSocket().receive({ type: 'denied', ...problem.refusal })
  expect(statusText()).toBe(code === 'picture-unsupported' ? english['join.picture_unsupported'] : problem.refusal.text)
  expect(button().textContent).toBe(retry ? 'Try again' : 'Connect')
  await vi.advanceTimersByTimeAsync(3000)
  expect(requests).toHaveLength(3)
})

it.each(['name-unknown', 'place-taken'])('shows a name form after a refused %s offer without assuming a switch', async code => {
  const join = await selectPlayer(list, refused(code))
  expect(document.querySelector('.join-notice')).toBeNull()
  expect(document.body.textContent).not.toContain('Cannot join now.')
  expect(requests).toEqual([offerPath])
  expect(hidden(player())).toBe(false)
  expect(button().textContent).toBe('Join')
  offerExtra = { minor: 1 }
  player().value = 'Jo'
  player().dispatchEvent(new Event('input'))
  button().click()
  await vi.advanceTimersByTimeAsync(0)
  expect(openSocket().sent[0]).toMatchObject({ name: 'Jo', viewGeneration: 1 })
  join.reset()
})

it('keeps the chosen ID after access is restored even when automatic join is off', async () => {
  await selectPlayer()
  rows()[1].click()
  openSocket().receive({ type: 'denied', ...refused('access-off').refusal })
  await vi.advanceTimersByTimeAsync(2000)
  expect(openSocket(1).sent[0]).toMatchObject({ name: 'Bea', playerId: 'two' })
})

it('stays on the name form after an automatic refusal even when the list is empty', async () => {
  localStorage.setItem(joinKey, JSON.stringify({ name: 'Alex', automatic: true }))
  await selectPlayer({ ...list, players: [] })
  openSocket().receive({ type: 'denied', ...refused('name-unknown').refusal })
  await vi.advanceTimersByTimeAsync(3000)
  expect(Control.sockets).toHaveLength(1)
  expect(button().textContent).toBe('Join')
  expect(document.querySelector('.join-notice')).toBeNull()
})

it('moves focus clear of disabled and unreadable rows and back to the retried list', async () => {
  await selectPlayer({ ...list, nameEntry: false })
  rows()[0].focus()
  snapshot = { ...list, nameEntry: false, revision: 2, players: [{ ...alex, joinable: false }, bea] }
  await vi.advanceTimersByTimeAsync(1000)
  expect(document.activeElement).toBe(rows()[1])
  snapshot = 'unreadable'
  await vi.advanceTimersByTimeAsync(1000)
  expect(document.activeElement === button()).toBe(true)
  expect(button().textContent).toBe('Try again')
  snapshot = { ...list, nameEntry: false }
  button().click()
  await vi.advanceTimersByTimeAsync(0)
  expect(document.activeElement).toBe(rows()[0])
})

it('keeps typed text and checkbox focus as name entry changes', async () => {
  await selectPlayer()
  player().value = 'Typing'
  player().dispatchEvent(new Event('input'))
  automatic().focus()
  snapshot = { ...list, nameEntry: false, revision: 2 }
  await vi.advanceTimersByTimeAsync(1000)
  expect(hidden(player())).toBe(true)
  expect(document.activeElement).toBe(automatic())
  snapshot = { ...list, revision: 3 }
  await vi.advanceTimersByTimeAsync(1000)
  expect(hidden(player())).toBe(false)
  expect(player().value).toBe('Typing')
  expect(document.activeElement).toBe(automatic())
})

it.each(['A', 'B', 'C'])('joins layer %s with the chosen player and the current picture box', async layer => {
  offered = layer === 'A' ? 3 : layer === 'B' ? 2 : 1
  offerExtra = { minor: 1, players: true, aspect: true }
  snapshot = list
  await import('../src/main')
  button().click()
  await vi.waitFor(() => expect(rows()).toHaveLength(2))
  rows()[0].click()
  await vi.waitFor(() => expect(Control.sockets).toHaveLength(1))
  vi.stubGlobal('innerWidth', 2400)
  vi.stubGlobal('innerHeight', 1080)
  const socket = openSocket()
  expect(socket.sent[0]).toMatchObject({ name: 'Alex', playerId: 'one', layer })
  expect(socket.sent[0]).toHaveProperty('aspect', 2400 / 1080)
  socket.receive({ type: 'seat', seatId: 'seat', playerId: 'one' })
  socket.receive({ type: 'progress', text: 'Preparing the picture.' })
  // A host that names no stage: its text is the label of the running step.
  expect(document.querySelector('.step.running .step-name')!.textContent).toBe('Preparing the picture.')
})

it('joins with a typed name without picking a row when automatic joining had no saved name', async () => {
  localStorage.setItem(joinKey, JSON.stringify({ automatic: true }))
  await selectPlayer()
  expect(rows()).toHaveLength(2)
  expect(player().value).toBe('')
  expect(automatic().checked).toBe(true)
  player().value = 'Sam'
  player().dispatchEvent(new Event('input'))
  button().click()
  const socket = openSocket()
  expect(socket.sent[0]).toMatchObject({ name: 'Sam' })
  expect(socket.sent[0]).not.toHaveProperty('playerId')
})

it.each(['denied', 'unknown name', 'C offer', 'profile missing', 'runtime downgrade', 'lost before drawing'])(
  'keeps a manual seat separate from player and name recovery on %s', async failure => {
    offered = 2
    offerExtra = { minor: 1, players: true }
    snapshot = list
    localStorage.setItem(joinKey, JSON.stringify({ name: 'Alex', automatic: true }))
    await import('../src/main')
    button().click()
    await vi.waitFor(() => expect(Control.sockets).toHaveLength(1))
    const first = openSocket()
    const draw = (socket: Control) => {
      socket.receive({ type: 'seat', seatId: 'one', playerId: 'assigned' })
      const resourceBase = '/render-stream/' + 'a'.repeat(32)
      socket.receive({ type: 'stream', presentationRevision: 7, descriptor: {
        protocol: 24, token: 'test', resourceBase, url: resourceBase + '/ws', presentation: [640, 360],
      } })
    }
    draw(first)
    if (failure === 'C offer') offered = 1
    if (failure === 'profile missing') missing = profilePath
    vi.mocked(streamView).mock.lastCall![11]('two')
    if (offered === 2 && !missing) {
      await vi.waitFor(() => expect(Control.sockets).toHaveLength(2))
      const next = openSocket(1)
      if (failure === 'denied') next.receive({ type: 'denied', code: 'place-taken', text: 'That seat is taken.' })
      else if (failure === 'unknown name') next.receive({ type: 'denied', code: 'name-unknown', text: 'Nobody.' })
      else if (failure === 'runtime downgrade') {
        draw(next)
        vi.mocked(streamView).mock.lastCall![9]()
      } else {
        next.onclose()
        await vi.waitFor(() => expect(Control.sockets).toHaveLength(3))
        const last = openSocket(2)
        last.receive({ type: 'denied', text: 'That seat is taken.' })
      }
    }
    await vi.waitFor(() => expect(rows()).toHaveLength(2))
    expect(document.querySelector('.join-notice')?.textContent).toBe(failure === 'lost before drawing'
      ? 'That seat is taken.' : 'The selected seat is unavailable. Choose a player.')
    for (const socket of Control.sockets.slice(1)) {
      expect(socket.sent[0]).toMatchObject({ name: 'Alex', seatId: 'two', layer: 'B' })
      expect(socket.sent[0]).not.toHaveProperty('playerId')
      expect(socket.sent.some(message => message.type === 'fallback')).toBe(false)
    }
    expect(Control.sockets).toHaveLength(failure === 'lost before drawing' ? 3 : missing || offered === 1 ? 1 : 2)
  })

it.each(['place-taken', 'name-unknown'])('explains a %s offer for a manual seat without retrying by name', async code => {
  offered = 2
  offerExtra = { minor: 1 }
  localStorage.setItem(joinKey, JSON.stringify({ name: 'Alex', automatic: true }))
  await import('../src/main')
  button().click()
  await socketAt(0, 'B')
  offerExtra = { minor: 1, ...refused(code) }
  vi.mocked(streamView).mock.lastCall![11]('two')
  await vi.waitFor(() => expect(hidden(player())).toBe(false))
  expect(document.querySelector('.join-notice')?.textContent).toBe('The selected seat is unavailable. Choose a player.')
  expect(Control.sockets).toHaveLength(1)
  expect(requests.filter(path => path === offerPath)).toHaveLength(2)
})

it('retries the timed-out manual seat even with automatic join enabled', async () => {
  offered = 2
  localStorage.setItem(joinKey, JSON.stringify({ name: 'Alex', automatic: true }))
  await import('../src/main')
  button().click()
  await socketAt(0, 'B')
  vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
  vi.mocked(streamView).mock.lastCall![11]('two')
  await vi.waitFor(() => expect(Control.sockets).toHaveLength(2))
  expect(openSocket(1).sent[0]).toMatchObject({ seatId: 'two' })
  await vi.advanceTimersByTimeAsync(30_000)
  expect(button().textContent).toBe('Try again')
  button().click()
  await vi.waitFor(() => expect(Control.sockets).toHaveLength(3))
  const retry = openSocket(2)
  expect(retry.sent[0]).toMatchObject({ seatId: 'two', layer: 'B' })
  expect(retry.sent[0]).not.toHaveProperty('playerId')
})

it('restarts a confirmed join on the new layer before the first picture', async () => {
  offerExtra = { minor: 1, players: true }
  snapshot = list
  await checkHost()
  button().click()
  await vi.waitFor(() => expect(Control.sockets).toHaveLength(1))
  const first = openSocket()
  first.receive({ type: 'seat', seatId: 'seat', playerId: 'assigned' })
  await openSettings()
  prediction()!.click()
  await vi.waitFor(() => expect(Control.sockets).toHaveLength(2))
  expect(first.sent.at(-1)).toMatchObject({ type: 'leave' })
  expect(openSocket(1).sent[0]).toMatchObject({ name: 'Alex', playerId: 'assigned', layer: 'B' })
})

it('keeps player selection after enabling automatic join and changing the layer', async () => {
  offerExtra = { minor: 1, players: true }
  snapshot = list
  await checkHost()
  automatic().click()
  expect(automatic().checked).toBe(true)
  await openSettings()
  extra().click()
  await vi.waitFor(() => expect(requests).toEqual([offerPath, playersPath, offerPath, playersPath]))
  await vi.waitFor(() => expect(rows()).toHaveLength(2))
  document.querySelector<HTMLButtonElement>('.panel-resume')!.click()
  expect(Control.sockets).toHaveLength(0)
  rows()[1].click()
  expect(openSocket().sent[0]).toMatchObject({ layer: 'C', playerId: 'two' })
})

it.each([true, false])('checks a profile on a plain HTTP page without SubtleCrypto (matches %s)', async matches => {
  const site = 'http://game.local:1234'
  vi.stubGlobal('location', new URL(site + '/?host=https://elsewhere'))
  vi.stubGlobal('isSecureContext', false)
  vi.stubGlobal('crypto', {})
  offerExtra = { minor: 1 }
  if (!matches) {
    offeredLayers = structuredClone(layers)
    offeredLayers[1].sha256 = '0'.repeat(64)
  }
  const { createJoin } = await import('../src/join')
  const join = createJoin(document.querySelector('form')!)
  await join.start(location.origin)
  expect(button().textContent).toBe('Join')
  player().value = 'Alex'
  player().dispatchEvent(new Event('input'))
  button().click()
  const socket = await socketAt(0, matches ? 'B' : 'C')
  expect(socket.url).toBe('ws://game.local:1234/client/session/control')
  expect(requests).toEqual([offerPath, profilePath])
})

// The submit button is also Connect, Cancel and Retry: only Join waits for a name.
it('waits for a name before Join, on the address page', async () => {
  await import('../src/main')
  expect(button().textContent).toBe('Connect')
  expect(button().disabled).toBe(false)
  button().click()
  await vi.waitFor(() => expect(button().textContent).toBe('Join'))
  await expectJoinWaitsForName()
})

it('waits for a name before Join, on the host’s page', async () => {
  vi.stubEnv('MODE', 'hosted')
  vi.stubGlobal('location', new URL('http://game.local:1234/'))
  const html = readFileSync(join(import.meta.dirname, '../hosted.html'), 'utf8')
  document.body.replaceChildren(new DOMParser().parseFromString(html, 'text/html').querySelector('main')!)
  await import('../src/hosted')
  await vi.waitFor(() => expect(button().textContent).toBe('Join'))
  await expectJoinWaitsForName()
})

async function expectJoinWaitsForName() {
  const form = document.querySelector<HTMLFormElement>('#hosts')!
  const write = (value: string) => {
    player().value = value
    player().dispatchEvent(new Event('input'))
  }
  const before = document.querySelector('output')!.textContent
  expect(button().disabled).toBe(true)
  for (const value of ['', '   ']) {
    write(value)
    expect(button().disabled).toBe(true)
    // Enter in the field: no browser submits past a disabled button, and the form starts nothing either.
    form.requestSubmit()
    expect(document.querySelector('output')!.textContent).toBe(before)
    expect(Control.sockets).toHaveLength(0)
  }
  // Join trims the name, so a pasted tab at its edge does not stop it.
  for (const value of ['Alex\t', '\tAlex', 'Alex']) {
    write(value)
    expect(button().disabled).toBe(false)
  }
  write('')
  expect(button().disabled).toBe(true)
  write('Alex')
  button().click()
  expect(button().textContent).toBe('Cancel')
  expect(button().disabled).toBe(false)
}

it('leaves Try again enabled without a name when the player list fails', async () => {
  await selectPlayer('unreadable')
  expect(button().textContent).toBe('Try again')
  expect(player().value).toBe('')
  expect(button().disabled).toBe(false)
})

// The list of join steps, which takes the form's place while a join runs.
const stepRows = () => [...document.querySelectorAll('.step')].map(row => [row.className.slice('step '.length),
  row.querySelector('.step-name')!.textContent, row.querySelector('.step-time')!.textContent].filter(Boolean).join('|'))
const stepTitle = () => document.querySelector('.steps-title')?.textContent
const stepCancel = () => document.querySelector<HTMLButtonElement>('.steps-cancel')
const stepNote = () => document.querySelector('.steps-note')?.textContent
const stepSpoken = () => document.querySelector('.steps-spoken')?.textContent
const pass = (ms: number) => vi.advanceTimersByTimeAsync(ms)

/** The page with every request of one kind held until it is let go, and a clock of its own. */
async function heldSteps(path: string, data: object = list, extra: object = {}) {
  offered = 1
  offerExtra = { minor: 1, players: true, ...extra }
  snapshot = data
  const answer = window.fetch
  let release!: () => void
  const gate = new Promise<void>(resolve => { release = resolve })
  vi.stubGlobal('fetch', async (url: string, init?: RequestInit) => {
    if (new URL(url).pathname === path) await gate
    return answer(url, init)
  })
  const core = await import('../core')
  await core.loadCore()
  await import('../src/main')
  vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout', 'performance'] })
  return release
}

it('shows the two steps before the form after half a second, and ends them with the list', async () => {
  const release = await heldSteps(playersPath)
  button().click()
  await pass(400)
  expect(requests).toEqual([offerPath])
  expect(stepTitle()).toBeUndefined()
  expect(document.querySelector('#hosts')!.classList.contains('stepping')).toBe(false)
  await pass(100)
  expect(stepTitle()).toBe('Connecting to ' + origin + '…')
  expect(stepRows()).toEqual(['done|Reach the host|0 s', 'running|Load the players|0 s'])
  expect(stepSpoken()).toBe('Load the players')
  expect(statusText()).toBe('')
  await pass(2000)
  expect(stepRows()[1]).toBe('running|Load the players|2 s')
  expect(stepNote()).toBe('')
  await pass(8000)
  expect(stepNote()).toBe('This can take up to a minute. Keep this page open.')
  release()
  await vi.waitFor(() => expect(rows()).toHaveLength(2))
  expect(stepTitle()).toBeUndefined()
  expect(stepCancel()).toBeNull()
  expect(button().textContent).toBe('Join')
})

it('reaches the host in the first step, without a second one for a join that follows by itself', async () => {
  localStorage.setItem(joinKey, JSON.stringify({ name: 'Alex', automatic: true }))
  const release = await heldSteps(offerPath)
  button().click()
  await pass(600)
  expect(stepRows()).toEqual(['running|Reach the host|0 s'])
  release()
  await vi.waitFor(() => expect(stepTitle()).toBe('Joining as Alex'))
  expect(stepRows()).toEqual(['running|Ask the host for a seat|0 s', 'waiting|Start your game on the host',
    'waiting|Enter the lobby', 'waiting|Load the picture'])
})

it.each(['button', 'Escape'])('leaves the steps before the form by %s', async how => {
  await heldSteps(offerPath)
  button().focus()
  button().click()
  await pass(600)
  expect(document.activeElement).toBe(stepCancel())
  if (how === 'button') stepCancel()!.click()
  else window.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', cancelable: true }))
  expect(stepTitle()).toBeUndefined()
  expect(statusText()).toBe('')
  expect(button().textContent).toBe('Connect')
  await pass(2000)
  expect(stepTitle()).toBeUndefined()
})

it('closes the settings by Back before it leaves the steps', async () => {
  CloseWatcherDouble.install()
  await heldSteps(offerPath)
  button().click()
  await pass(600)
  document.querySelector<HTMLButtonElement>('#hosts .entry-gear')!.click()
  await vi.waitFor(() => expect(document.querySelector('#settings-panel')).not.toBeNull())
  // The panel's own watcher is over the list's.
  expect(CloseWatcherDouble.back()).toBe(true)
  await vi.waitFor(() => expect(document.querySelector('#settings-panel')).toBeNull())
  expect(stepTitle()).toBe('Connecting to ' + origin + '…')
  expect(CloseWatcherDouble.back()).toBe(true)
  expect(stepTitle()).toBeUndefined()
  expect(button().textContent).toBe('Connect')
  // Nothing is left to take another press.
  expect(CloseWatcherDouble.back()).toBe(false)
})

it('leaves the steps by gamepad B', async () => {
  const buttons = Array.from({ length: 16 }, () => ({ pressed: false }))
  const frames: FrameRequestCallback[] = []
  vi.spyOn(document, 'hasFocus').mockReturnValue(true)
  vi.stubGlobal('requestAnimationFrame', (frame: FrameRequestCallback) => frames.push(frame))
  vi.stubGlobal('cancelAnimationFrame', () => {})
  Object.defineProperty(navigator, 'getGamepads', { configurable: true,
    value: () => [{ mapping: 'standard', buttons, axes: [] }] })
  onTestFinished(() => {
    Reflect.deleteProperty(navigator, 'getGamepads')
    document.body.classList.remove('pad-focus')
    vi.restoreAllMocks()
  })
  await heldSteps(offerPath)
  button().click()
  await pass(600)
  expect(stepTitle()).toBeDefined()
  buttons[1].pressed = true
  for (const frame of frames.splice(0)) frame(0)
  expect(stepTitle()).toBeUndefined()
  expect(button().textContent).toBe('Connect')
})

async function joinedSteps() {
  offered = 1
  offerExtra = { minor: 1, players: true }
  snapshot = list
  // The picture is shown only when the test says so.
  let shown!: () => void
  vi.mocked(streamView).mockImplementation((...args) => {
    shown = () => { args[5]({ type: 'submitted', displayedRevision: args[4] }); args[6]() }
    return { hold: vi.fn(), access: vi.fn(), settings: vi.fn(), reload: vi.fn(), fallback: vi.fn(), dispose: vi.fn() } as ReturnType<typeof streamView>
  })
  await import('../src/main')
  button().click()
  await vi.waitFor(() => expect(rows()).toHaveLength(2))
  vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout', 'performance'] })
  rows()[0].click()
  const socket = openSocket()
  socket.receive({ type: 'seat', seatId: 'seat', playerId: 'one' })
  return { socket, picture: () => shown() }
}

const resourceBase = '/render-stream/' + 'a'.repeat(32)
const stream = { type: 'stream', presentationRevision: 7, descriptor: {
  protocol: 24, token: 'test', resourceBase, url: resourceBase + '/ws', presentation: [640, 360] } }

it('follows the stages of the host after Join, and ends with the first picture', async () => {
  const { socket, picture } = await joinedSteps()
  expect(stepTitle()).toBe('Joining as Alex')
  await pass(1000)
  socket.receive({ type: 'progress', text: 'Starting', stage: 'starting' })
  await pass(6000)
  expect(stepRows()).toEqual(['done|Ask the host for a seat|1 s', 'running|Start your game on the host|6 s',
    'waiting|Enter the lobby', 'waiting|Load the picture'])
  socket.receive(stream)
  expect(stepRows()).toEqual(['done|Ask the host for a seat|1 s', 'done|Start your game on the host|6 s',
    'done|Enter the lobby', 'running|Load the picture|0 s'])
  picture()
  expect(stepTitle()).toBeUndefined()
  expect(document.querySelector<HTMLElement>('.entry')!.hidden).toBe(true)
})

it('keeps the host\'s text in the first of two rows when it names no stage', async () => {
  const { socket } = await joinedSteps()
  expect(stepRows()).toHaveLength(4)
  socket.receive({ type: 'progress', text: 'Starting your game.' })
  socket.receive({ type: 'progress', text: 'Still starting.', stage: 'joining' })
  expect(stepRows()).toEqual(['running|Still starting.|0 s', 'waiting|Load the picture'])
})

it('shows a refusal on the form, without the steps', async () => {
  const { socket } = await joinedSteps()
  socket.receive({ type: 'denied', text: 'No room.' })
  expect(stepTitle()).toBeUndefined()
  await vi.waitFor(() => expect(statusText() + document.querySelector('.join-notice')?.textContent).toContain('No room.'))
})

it('keeps the quiet cover for a lost connection, without the steps', async () => {
  const { socket, picture } = await joinedSteps()
  socket.receive(stream)
  picture()
  socket.onclose()
  await pass(2000)
  await vi.waitFor(() => expect(Control.sockets).toHaveLength(2))
  openSocket(1)
  expect(stepTitle()).toBeUndefined()
  expect(document.querySelector('.steps')).toBeNull()
})

/** Holds the offers from now on until they are let go. With `taken` the first one is
 * answered at once, as a refusal of the picked place. */
function holdOffers(taken = false) {
  const answer = window.fetch
  let release!: () => void
  const gate = new Promise<void>(resolve => { release = resolve })
  let refusals = taken ? 1 : 0
  vi.stubGlobal('fetch', async (url: string, init?: RequestInit) => {
    if (new URL(url).pathname !== offerPath) return answer(url, init)
    if (refusals-- > 0) {
      const kept = offerExtra
      offerExtra = { ...kept, ...refused('place-taken') }
      const refusal = answer(url, init)
      offerExtra = kept
      return refusal
    }
    await gate
    return answer(url, init)
  })
  return release
}

/** A change in Settings that needs a new offer. */
async function changeLayer() {
  (await import('../src/join/preferences')).preferences.layer = 'C'
}

/** A join for the picked player with one finished row and one that has run for 6 s. */
async function startedJoin() {
  const joined = await joinedSteps()
  await pass(1000)
  joined.socket.receive({ type: 'progress', text: 'Starting', stage: 'starting' })
  await pass(6000)
  return joined
}

const startedRows = (seconds: number) => ['done|Ask the host for a seat|1 s',
  `running|Start your game on the host|${seconds} s`, 'waiting|Enter the lobby', 'waiting|Load the picture']
const warningShown = () => !document.querySelector<HTMLElement>('#unencrypted')!.hidden

it.each([
  ['a change of layer', origin], ['a change of layer', local], ['a taken place', origin],
  ['a refused offer for a taken place', origin],
])('keeps the list and its times through a restart after %s at %s', async (how, host) => {
  document.querySelector<HTMLInputElement>('#address')!.value = host
  const { socket, picture } = await startedJoin()
  const warned = warningShown()
  expect(warned).toBe(host === local)
  const release = holdOffers(how === 'a refused offer for a taken place')
  if (how === 'a taken place') socket.receive({ type: 'denied', code: 'place-taken', text: 'Taken.' })
  else await changeLayer()
  for (const [ms, seconds] of [[0, 6], [700, 6], [2000, 8]]) {
    await pass(ms)
    expect(stepTitle()).toBe('Joining as Alex')
    expect(stepRows()).toEqual(startedRows(seconds))
    expect(statusText()).toBe('')
    expect(warningShown()).toBe(warned)
  }
  expect(Control.sockets).toHaveLength(1)
  release()
  await vi.waitFor(() => expect(Control.sockets).toHaveLength(2))
  const second = openSocket(1)
  expect(second.sent[0]).toMatchObject({ type: 'join', name: 'Alex' })
  if (how === 'a change of layer') expect(second.sent[0]).toMatchObject({ playerId: 'one' })
  else expect(second.sent[0]).not.toHaveProperty('playerId')
  expect(stepRows().map(row => row.split('|')[0])).toEqual(['done', 'running', 'waiting', 'waiting'])
  second.receive({ type: 'seat', seatId: 'seat', playerId: 'one' })
  second.receive(stream)
  expect(stepTitle()).toBe('Joining as Alex')
  expect(stepRows()[3]).toBe('running|Load the picture|0 s')
  picture()
  expect(stepTitle()).toBeUndefined()
})

it('leaves a join whose new offer is still on its way by Cancel', async () => {
  await startedJoin()
  const release = holdOffers()
  await changeLayer()
  await pass(700)
  stepCancel()!.click()
  expect(stepTitle()).toBeUndefined()
  expect(statusText()).toBe('')
  expect(button().textContent).toBe('Connect')
  release()
  await pass(2000)
  await new Promise(resolve => setImmediate(resolve))
  expect(stepTitle()).toBeUndefined()
  expect(Control.sockets).toHaveLength(1)
})

it('goes back to the name from a join on the host’s page whose new offer is still on its way', async () => {
  vi.stubEnv('MODE', 'hosted')
  vi.stubGlobal('location', new URL('http://game.local:1234/'))
  const html = readFileSync(join(import.meta.dirname, '../hosted.html'), 'utf8')
  document.body.replaceChildren(new DOMParser().parseFromString(html, 'text/html').querySelector('main')!)
  offered = 1
  offerExtra = { minor: 1 }
  const core = await import('../core')
  await core.loadCore()
  await import('../src/hosted')
  await vi.waitFor(() => expect(button().textContent).toBe('Join'))
  vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout', 'performance'] })
  player().value = 'Alex'
  player().dispatchEvent(new Event('input'))
  button().click()
  expect(stepTitle()).toBe('Joining as Alex')
  await vi.waitFor(() => expect(Control.sockets).toHaveLength(1))
  const release = holdOffers()
  await changeLayer()
  await pass(700)
  expect(stepTitle()).toBe('Joining as Alex')
  stepCancel()!.click()
  release()
  await vi.waitFor(() => expect(button().textContent).toBe('Join'))
  expect(stepTitle()).toBeUndefined()
  expect(Control.sockets).toHaveLength(1)
})

it.each(['unreachable', 'answering', 'refusing'])('shows a failed second check of a join on the form, without the steps, from an %s host', async how => {
  document.querySelector<HTMLInputElement>('#address')!.value = local
  await startedJoin()
  const answer = window.fetch
  if (how === 'unreachable') vi.stubGlobal('fetch', async () => { throw new TypeError('Failed to fetch') })
  else if (how === 'answering') missing = offerPath
  else offerExtra = { minor: 1, players: true, ...refused('future-code') }
  await changeLayer()
  await vi.waitFor(() => expect(stepTitle()).toBeUndefined())
  await vi.waitFor(() => expect(statusText()).not.toBe(''))
  expect(warningShown()).toBe(false)
  expect(Control.sockets).toHaveLength(1)
  vi.stubGlobal('fetch', answer)
})

it.each([false, true])('keeps the list until a failed check is explained on the form (cancelled %s)', async cancelled => {
  let unreachable = false
  let release!: () => void
  const gate = new Promise<void>(resolve => { release = resolve })
  let asked = 0
  vi.stubGlobal('navigator', { userAgent: navigator.userAgent, permissions: { query: async () => {
    if (unreachable) {
      asked++
      await gate
    }
    return Object.assign(new EventTarget(), { state: 'granted' })
  } } })
  let fail!: () => void
  vi.stubGlobal('fetch', () => new Promise((_resolve, reject) => {
    fail = () => { unreachable = true; reject(new TypeError('Failed to fetch')) }
  }))
  document.querySelector<HTMLInputElement>('#address')!.value = local
  const core = await import('../core')
  await core.loadCore()
  await import('../src/main')
  vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout', 'performance'] })
  button().click()
  await pass(600)
  expect(stepRows()).toEqual(['running|Reach the host|0 s', 'waiting|Load the players'])
  fail()
  await vi.waitFor(() => expect(asked).toBeGreaterThan(0))
  await pass(200)
  // The list stays while the reason is still being read.
  expect(stepTitle()).toBe('Connecting to ' + local + '…')
  if (cancelled) stepCancel()!.click()
  release()
  if (cancelled) {
    await pass(2000)
    await new Promise(resolve => setImmediate(resolve))
    expect(statusText()).toBe('')
    expect(button().textContent).toBe('Connect')
  } else {
    await vi.waitFor(() => expect(button().textContent).toBe('Try again'))
    expect(statusText()).not.toBe('')
  }
  expect(stepTitle()).toBeUndefined()
})

it.each(['name-unknown', 'place-taken'].flatMap(code => ['joins', 'is cancelled', 'fails its check'].map(end => [code, end])))(
  'runs the join list from Join on the form of a refused %s offer that %s', async (code, end) => {
    const join = await selectPlayer(list, refused(code))
    vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout', 'performance'] })
    offerExtra = { minor: 1 }
    const release = holdOffers()
    player().value = 'Alex'
    player().dispatchEvent(new Event('input'))
    button().click()
    for (const ms of [0, 700]) {
      await pass(ms)
      expect(stepTitle()).toBe('Joining as Alex')
      expect(stepRows().map(row => row.split('|')[0])).toEqual(['running', 'waiting', 'waiting', 'waiting'])
      expect(statusText()).toBe('')
    }
    expect(Control.sockets).toHaveLength(0)
    if (end === 'is cancelled') stepCancel()!.click()
    else if (end === 'fails its check') missing = offerPath
    release()
    if (end === 'joins') {
      await vi.waitFor(() => expect(Control.sockets).toHaveLength(1))
      expect(openSocket().sent[0]).toMatchObject({ type: 'join', name: 'Alex' })
      await pass(3000)
      expect(Control.sockets).toHaveLength(1)
    } else {
      if (end === 'fails its check') await vi.waitFor(() => expect(statusText()).not.toBe(''))
      await pass(2000)
      await new Promise(resolve => setImmediate(resolve))
      expect(stepTitle()).toBeUndefined()
      expect(document.querySelector('.steps')).toBeNull()
      expect(Control.sockets).toHaveLength(0)
      if (end === 'is cancelled') expect(button().textContent).toBe('Connect')
    }
    join.reset()
  })

const memory = (view: number) => vi.mocked(streamView).mock.calls[view][18]!
const disposed = (view: number) => vi.mocked(vi.mocked(streamView).mock.results[view].value.dispose)

/** A join that plays with controls, with a watch on the resource memory its receiver got. */
async function playing() {
  offered = 2
  await checkHost()
  button().click()
  const socket = await socketAt(0, 'B')
  const clear = vi.spyOn(memory(0), 'clear')
  return { socket, clear }
}

it('keeps the resource memory through a turn of the phone and a seat change', async () => {
  const { clear } = await playing()
  vi.mocked(streamView).mock.lastCall![5]({ type: 'presentation' })
  await socketAt(1, 'B')
  vi.mocked(streamView).mock.lastCall![11]!('two')
  await socketAt(2, 'B')
  expect(streamView).toHaveBeenCalledTimes(3)
  expect(memory(1)).toBe(memory(0))
  expect(memory(2)).toBe(memory(0))
  expect(clear).not.toHaveBeenCalled()
})

it.each(['Leave in play', 'Leave on the way back', 'Cancel on the way back'])(
  'clears the resource memory after its receiver is disposed on %s', async way => {
    const { socket, clear } = await playing()
    if (way === 'Leave in play') vi.mocked(streamView).mock.lastCall![5]({ type: 'leave' })
    else {
      const served = globalThis.fetch
      vi.stubGlobal('fetch', () => new Promise<Response>(() => {}))
      socket.onclose()
      if (way === 'Cancel on the way back') button().click()
      else {
        await vi.waitFor(() => expect(document.querySelector('.reconnect .leave')).not.toBeNull(), 2000)
        document.querySelector<HTMLButtonElement>('.reconnect .leave')!.click()
      }
      vi.stubGlobal('fetch', served)
    }
    await vi.waitFor(() => expect(clear).toHaveBeenCalledOnce())
    expect(disposed(0)).toHaveBeenCalledOnce()
    expect(clear.mock.invocationCallOrder[0]).toBeGreaterThan(disposed(0).mock.invocationCallOrder[0])
  })

it.each(['the host refuses the way back', 'the way back gives up'])(
  'clears the resource memory when the session ends because %s', async end => {
    const { socket, clear } = await playing()
    if (end === 'the way back gives up') {
      vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] })
      vi.stubGlobal('fetch', () => new Promise<Response>(() => {}))
      socket.onclose()
      await vi.advanceTimersByTimeAsync(30_000)
      expect(statusText()).toBe(english['session.reconnect_failed'])
    } else {
      offerExtra = { minor: 1, refusal: { code: 'unknown-reason', text: 'Cannot join now.' }, autoSeat: false }
      socket.onclose()
      await vi.waitFor(() => expect(statusText()).toBe('Cannot join now.'))
    }
    await vi.waitFor(() => expect(clear).toHaveBeenCalledOnce())
    expect(clear.mock.invocationCallOrder[0]).toBeGreaterThan(disposed(0).mock.invocationCallOrder[0])
  })

it('keeps the resource memory for another choice on the same host and clears it for another host', async () => {
  const { socket, clear } = await playing()
  // Refusal codes need a minor version.
  offerExtra = { minor: 1 }
  socket.onclose()
  await vi.waitFor(() => expect(Control.sockets).toHaveLength(2))
  openSocket(1).receive({ type: 'denied', code: 'name-unknown', text: 'Choose another player.' })
  // Player selection on the same host again.
  await vi.waitFor(() => expect(button().textContent).toBe('Join'))
  expect(clear).not.toHaveBeenCalled()
  const address = document.querySelector<HTMLInputElement>('#address')!
  address.value = 'https://other.example'
  address.dispatchEvent(new Event('input'))
  expect(clear).not.toHaveBeenCalled()
  button().click()
  await vi.waitFor(() => expect(button().textContent).toBe('Join'))
  await vi.waitFor(() => expect(clear).toHaveBeenCalledOnce())
  button().click()
  await socketAt(2, 'B', expect.any(Number))
  expect(memory(1)).not.toBe(memory(0))
})

/** An upright phone that grants full screen, and landscape when `turn` is called. Its window never follows. */
function phone() {
  let full: Element | null = null
  const change = (element: Element | null) => {
    full = element
    document.dispatchEvent(new Event('fullscreenchange'))
  }
  const ask = vi.fn(async () => {
    await null
    full = document.documentElement
    // Chrome on Android answers the request before it sends the event.
    setTimeout(() => change(full))
  })
  const end = vi.fn(async () => change(null))
  let turn = () => {}
  const orientation = { lock: vi.fn(() => new Promise<void>(resolve => { turn = resolve })), unlock: vi.fn() }
  const properties = { fullscreenEnabled: { value: true, configurable: true }, exitFullscreen: { value: end, configurable: true },
    fullscreenElement: { get: () => full, configurable: true } }
  Object.defineProperties(document, properties)
  Object.defineProperty(document.documentElement, 'requestFullscreen', { value: ask, configurable: true })
  vi.stubGlobal('innerWidth', 400)
  vi.stubGlobal('innerHeight', 700)
  window.dispatchEvent(new Event('resize'))
  vi.stubGlobal('screen', { orientation, width: 400, height: 800 })
  vi.stubGlobal('matchMedia', (query: string) => ({ matches: query.includes('coarse'), addEventListener() {}, removeEventListener() {} }))
  onTestFinished(() => {
    for (const name of Object.keys(properties)) Reflect.deleteProperty(document, name)
    Reflect.deleteProperty(document.documentElement, 'requestFullscreen')
  })
  return { ask, end, lock: orientation.lock, unlock: orientation.unlock, drop: () => change(null),
    turn: () => turn() }
}

it('asks for full screen in the press on Join, joins in the shape of the turned screen and ends both on leaving', async () => {
  const screen = phone()
  // Live view alone: no file to load delays the join.
  offered = 1
  offerExtra = { minor: 1, aspect: true }
  await checkHost()
  expect(screen.ask).not.toHaveBeenCalled()
  button().click()
  expect(screen.ask).toHaveBeenCalledOnce()
  await vi.waitFor(() => expect(screen.lock).toHaveBeenCalledWith('landscape'))
  await new Promise(resolve => setTimeout(resolve, 50))
  expect(Control.sockets).toHaveLength(0)
  screen.turn()
  await vi.waitFor(() => expect(Control.sockets).toHaveLength(1))
  openSocket()
  expect(Control.sockets[0].sent[0]).toMatchObject({ type: 'join', aspect: 2 })
  button().click()
  await vi.waitFor(() => expect(screen.end).toHaveBeenCalledOnce())
  expect(screen.unlock).toHaveBeenCalled()
})

it('asks in the press on a host only when the join follows by itself, and gives up with a failed check', async () => {
  const screen = phone()
  localStorage.setItem(savedHostsKey, JSON.stringify([{ origin, lastUse: 1 }]))
  localStorage.setItem('couch-client.join', JSON.stringify({ name: 'Alex', automatic: true }))
  await import('../src/main')
  missing = offerPath
  const host = document.querySelector<HTMLButtonElement>('#saved-hosts li .host-choose')!
  host.click()
  expect(screen.ask).toHaveBeenCalledOnce()
  await vi.waitFor(() => expect(screen.end).toHaveBeenCalledOnce())
  expect(screen.lock).not.toHaveBeenCalled()

  document.querySelector<HTMLInputElement>('#automatic')!.click()
  missing = ''
  host.click()
  await vi.waitFor(() => expect(button().textContent).toBe('Join'))
  expect(screen.ask).toHaveBeenCalledOnce()
})

it('leaves full screen ended in the game to the button, also through a reconnect', async () => {
  const screen = phone()
  offered = 1
  await checkHost()
  button().click()
  await vi.waitFor(() => expect(screen.lock).toHaveBeenCalledOnce())
  screen.turn()
  const socket = await socketAt(0, 'C')
  screen.drop()
  socket.onclose()
  await socketAt(1, 'C')
  expect(screen.ask).toHaveBeenCalledOnce()
  // The button.
  await document.documentElement.requestFullscreen()
  await vi.waitFor(() => expect(screen.lock).toHaveBeenCalledTimes(2))
})
