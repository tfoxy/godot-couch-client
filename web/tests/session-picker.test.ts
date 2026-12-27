import { readFileSync } from 'node:fs'
import { createHash, webcrypto } from 'node:crypto'
import { join } from 'node:path'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { streamView } from '../src/stream-view'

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
const offerRequest = offerPath + '?minor=1'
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
let offered: number
let offeredLayers: typeof layers
// Top-level offer members beside the layers.
let offerExtra: object
let missing: string
const button = () => document.querySelector<HTMLButtonElement>('#action button')!
const extra = () => document.querySelector<HTMLInputElement>('.extra-controls input')!
const prediction = () => [...document.querySelectorAll<HTMLInputElement>('.extra-controls input')].at(1)

beforeEach(() => {
  vi.resetModules()
  vi.clearAllMocks()
  localStorage.clear()
  vi.stubEnv('VITE_COUCHCLIENT_SESSION_A', undefined)
  vi.stubEnv('VITE_COUCHCLIENT_SESSION_B', undefined)
  requests = []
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
    if (path === missing) return new Response(null, { status: 404 })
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
    return { access: vi.fn(), settings: vi.fn(), reload: vi.fn(), fallback: vi.fn(), dispose: vi.fn() } as ReturnType<typeof streamView>
  })
  const html = readFileSync(join(import.meta.dirname, '../index.html'), 'utf8')
  document.body.replaceChildren(...new DOMParser().parseFromString(html, 'text/html').querySelectorAll('main, dialog'))
  document.querySelector<HTMLInputElement>('#address')!.value = origin
  document.querySelector<HTMLInputElement>('#player')!.value = 'Alex'
})

afterEach(() => {
  window.dispatchEvent(new Event('pagehide'))
  vi.unstubAllEnvs()
  vi.unstubAllGlobals()
  expect(liveSessions()).toBe(0)
})

async function checkHost() {
  await import('../src/main')
  button().click()
  await vi.waitFor(() => expect(button().textContent).toBe('Join'))
}

async function choose(input: HTMLInputElement) {
  const count = requests.length
  input.click()
  await vi.waitFor(() => {
    expect(requests).toHaveLength(count + 1)
    expect(button().textContent).toBe('Join')
  })
}

async function socketAt(index: number, layer: string, generation = index + 1, described: object = {}) {
  await vi.waitFor(() => expect(Control.sockets).toHaveLength(index + 1))
  const socket = Control.sockets[index]
  socket.onopen()
  expect(socket.sent[0]).toMatchObject({ type: 'join', layer, name: 'Alex', viewGeneration: generation })
  const resourceBase = '/render-stream/' + 'a'.repeat(32)
  socket.receive({ type: 'seat', seatId: 'one' })
  socket.receive({ type: 'stream', presentationRevision: 7, descriptor: {
    protocol: 24, token: 'test', resourceBase, url: resourceBase + '/ws', presentation: [640, 360], ...described,
  } })
  return socket
}

it('preselects A and reconnects at each runtime downgrade', async () => {
  await checkHost()
  expect(extra().checked).toBe(true)
  expect(prediction()?.checked).toBe(true)
  expect(requests).toEqual([offerPath])
  button().click()
  const first = await socketAt(0, 'A')
  expect(requests).toEqual([offerPath, profilePath, predictorPath])
  vi.mocked(streamView).mock.lastCall![10]()
  expect(first.sent.at(-1)).toMatchObject({ type: 'fallback', layer: 'B' })
  expect(extra().checked).toBe(true)
  expect(prediction()?.checked).toBe(false)
  first.onclose()
  const second = await socketAt(1, 'B')
  expect(requests.slice(3)).toEqual([offerPath, profilePath])
  vi.mocked(streamView).mock.lastCall![9]()
  expect(second.sent.at(-1)).toMatchObject({ type: 'fallback', layer: 'C' })
  expect(document.querySelectorAll('.extra-controls')).toHaveLength(0)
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
  if (layer === 'B') expect(extra().checked).toBe(true)
  else expect(extra()).toBeNull()
  expect(prediction()).toBeUndefined()
  button().click()
  const first = await socketAt(0, layer)
  offered = 3
  first.onclose()
  await vi.waitFor(() => expect(Control.sockets).toHaveLength(2))
  expect(document.querySelectorAll('.extra-controls')).toHaveLength(0)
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
  expect(prediction()).toBeUndefined()
  expect(document.querySelectorAll('.extra-controls')).toHaveLength(layer === 'B' ? 1 : 0)
  button().click()
  await socketAt(0, layer)
  expect(requests).toEqual(expected)
})

it.each(['prediction', 'movement'])('joins B without prediction on HTTP when A requires %s', async requirement => {
  offeredLayers = layers.map(row => row.layer === 'A' ? { ...row, requires: [requirement] } : row)
  const address = document.querySelector<HTMLInputElement>('#address')!
  address.value = local
  await checkHost()
  expect(prediction()).toBeUndefined()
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

it('explains a synchronous local WebSocket failure and returns to Check host', async () => {
  document.querySelector<HTMLInputElement>('#address')!.value = local
  await checkHost()
  vi.stubGlobal('WebSocket', class { constructor() { throw new DOMException('Unavailable', 'SecurityError') } })
  button().click()
  await vi.waitFor(() => expect(document.querySelector('output')!.textContent).toMatch(/local network access.*HTTPS/))
  expect(button().textContent).toBe('Check host')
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
  document.querySelector<HTMLInputElement>('#player')!.value = 'Alex'
  address.value = local
  await import('../src/main')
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
  expect([button().textContent, status(), copy().hidden]).toEqual(['Check host', '', true])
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
  const { ownAddresses, readOwnAddresses } = await import('../src/own-address')
  readOwnAddresses()
  expect(await ownAddresses()).toEqual([address])
}

it.each([
  ['breaks off', 'The host\u2019s reply was incomplete.'],
  ['stalls', 'The host took too long.'],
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
  expect(button().textContent).toBe('Check host')
  expect(document.querySelector('.failure-compare')).toBeNull()
  expect(document.querySelector<HTMLButtonElement>('#copy-report')!.hidden).toBe(true)
})

it.each([
  new TypeError('Failed to fetch'), new DOMException('The host took too long.', 'TimeoutError'),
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
  expect(requests).toEqual([offerPath])
  document.querySelector<HTMLButtonElement>('#saved-hosts li:first-child button:last-child')!.click()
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

it('chooses a saved address without contacting it and forgets it persistently', async () => {
  const saved = { origin: 'https://second.example', lastUse: 1 }
  localStorage.setItem(savedHostsKey, JSON.stringify([saved]))
  await checkHost()
  const rows = document.querySelectorAll('#saved-hosts li')
  expect(rows).toHaveLength(2)
  rows[1].querySelector('button')!.click()
  expect(document.querySelector<HTMLInputElement>('#address')!.value).toBe(saved.origin)
  expect(button().textContent).toBe('Check host')
  expect(document.querySelector('output')?.textContent).toBe('')
  expect(requests).toEqual([offerPath])
  expect(Control.sockets).toHaveLength(0)
  expect(JSON.parse(localStorage.getItem(savedHostsKey)!)[1]).toEqual(saved)
  rows[1].querySelector<HTMLButtonElement>('button:last-child')!.click()
  expect(savedOrigins()).toEqual([origin])
  expect(JSON.parse(localStorage.getItem(savedHostsKey)!)).toEqual([{ origin, lastUse: expect.any(Number) }])
  expect(requests).toEqual([offerPath])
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
])('keeps focus on the %s checkbox through the check it starts', async (_, choice) => {
  await checkHost()
  choice().focus()
  await choose(choice())
  expect(document.activeElement).toBe(choice())
})

it('moves focus to the form button when a toggled checkbox does not come back', async () => {
  await checkHost()
  extra().focus()
  offered = 0
  extra().click()
  await vi.waitFor(() => expect(document.querySelector('output')!.textContent).toMatch(/invalid or incompatible/))
  await vi.waitFor(() => expect(document.activeElement).toBe(button()))
})

it('leaves focus where the player moved it during the check a checkbox started', async () => {
  await checkHost()
  extra().focus()
  extra().click()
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
    .toBe('Enter an HTTPS address or a private IPv4 address.'))
  expect(address.value).toBe(link)
  expect(button().textContent).toBe('Check host')
  expect(requests).toEqual([])
})

it('discards the previous offer when a new QR link opens in the same tab', async () => {
  await checkHost()
  location.hash = '#host=https://second.example'
  window.dispatchEvent(new Event('hashchange'))
  expect(document.querySelector<HTMLInputElement>('#address')!.value).toBe('https://second.example')
  expect(button().textContent).toBe('Check host')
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
async function holdReconnect() {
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
  const release = await holdReconnect()
  missing = offerPath
  release()
  await vi.waitFor(() => expect(document.querySelector('output')!.textContent).not.toBe('Reconnecting…'))
  expect(button().textContent).toBe('Check host')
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
