import { choices, language, t } from './i18n'
import { hostLanguage } from './locale'
import { sha256 } from '@scenewire/render-stream-client/sha256'
import type { Core, CoreSession } from '../core'
import type { SessionMinor } from './core-api'
import type { SecureWays } from './secure-hint'

const routes = {
  offer: ['/client/session/offer.json', 16384],
  players: ['/client/session/players.json', 65536],
  profile: ['/client/session/profile.json', 65536],
  predictor: ['/client/session/predictor.wasm', 524288],
} as const
// Asks a host for what session minor 1 adds. A host that predates minors
// ignores the query and offers no minor.
const minorQuery = '?minor=1'

export function refusalText(code: string | undefined, text: string): string {
  switch (code) {
    case 'access-off': return t('join.access_off')
    case 'picture-unsupported': return t('join.picture_unsupported')
    default: return text
  }
}

export interface Player {
  id: string
  name: string
  devices: number
  joinable: boolean
  host?: boolean
  reason?: string
  icon?: string
}
export interface PlayerList { revision: number; nameEntry: boolean; players: Player[] }

export interface Artifact { bytes: number; sha256: string }
export interface Descriptor {
  url: string
  resourceBase: string
  protocol: 24
  presentation: [number, number]
  token: string
  inputEcho?: boolean
  audio?: { token: string }
}

/** A home network's address or loopback, the only kind that a link's list may hold. */
export function homeAddress(address: string) {
  const [a, b] = address.split('.').map(Number)
  return a === 10 || (a === 172 && b >= 16 && b <= 31) || (a === 192 && b === 168) ||
    (a === 169 && b === 254) || address === '127.0.0.1'
}

/** An address that plain HTTP is allowed to: also 100.64.0.0/10, which VPNs such as Tailscale hand out. */
export function httpAddress(address: string) {
  const [a, b] = address.split('.').map(Number)
  return homeAddress(address) || (a === 100 && b >= 64 && b <= 127)
}

// Text the player enters may be a whole join link. The address is what follows its
// first `#host=`, undecoded. The link's own site is neither contacted nor checked.
export function enteredAddress(text: string): string {
  const value = text.trim()
  const marker = value.indexOf('#host=')
  return marker >= 0 && /^https?:\/\//i.test(value) ? value.slice(marker + '#host='.length) : value
}

export function sessionOrigin(value: string): string {
  // Without HTTPS, `localhost` is 127.0.0.1.
  value = value.replace(/^(http:\/\/)?localhost(?=[:/]|$)/i, (_, scheme = '') => scheme + '127.0.0.1')
  const local = /^(http:\/\/)?(\d{1,3}(?:\.\d{1,3}){3})(?::(\d{1,5}))?\/?$/i.exec(value)
  if (local && !local[1]) value = 'http://' + local[2] + ':' + (local[3] ?? '13337')
  const https = /^https:\/\/(?:[a-z0-9.-]+|\[[a-f0-9:.]+\])(?::[0-9]{1,5})?\/?$/i.test(value)
  const invalid = t('hosts.invalid_address')
  if ((!local && !https) || !URL.canParse(value)) throw new Error(invalid)
  const url = new URL(value)
  // Compare the literal before accepting any normalization (including octal IPv4).
  if (local && (url.hostname !== local[2] || !httpAddress(url.hostname))) throw new Error(invalid)
  if (url.port === '0' || url.origin === location.origin)
    throw new Error(t('hosts.separate_port'))
  return url.origin
}

export function relay(host: string, descriptor: Descriptor): Omit<Descriptor, 'audio'> {
  const base = descriptor.resourceBase
  if (!/^\/render-stream\/[a-f0-9]{32}$/i.test(base) || descriptor.url !== base + '/ws')
    throw new Error(t('session.missing_relay'))
  // The picture receiver has no use for the sound track's credential.
  const { audio, ...picture } = descriptor
  return { ...picture, url: host.replace(/^http/, 'ws') + descriptor.url, resourceBase: host + base }
}

export function isLoopback(origin: string) {
  const { hostname } = new URL(origin)
  return hostname === 'localhost' || hostname === '[::1]' || hostname.startsWith('127.')
}

/** The permission that guards this host, where the browser knows one. */
export async function accessPermission(origin: string) {
  const loopback = isLoopback(origin)
  // Older Chromium versions have one permission for both kinds of address.
  for (const name of [loopback ? 'loopback-network' : 'local-network', 'local-network-access']) {
    try {
      return await navigator.permissions.query({ name: name as PermissionName })
    } catch {
      // This browser does not know the name.
    }
  }
  return undefined
}

/** The permission that guards this host while it is undecided. The first request may then wait for the player's answer. */
export async function undecidedAccess(origin: string) {
  const permission = await accessPermission(origin)
  return permission?.state === 'prompt' ? permission : undefined
}

/** Whether the browser says that it refuses the access this host needs. An unknown answer is no. */
export async function deniedAccess(origin: string) {
  return (await accessPermission(origin))?.state === 'denied'
}

const requestLimit = 15_000
export const promptLimit = 60_000
export const lateGrantLimit = 1000

/** Ends a request after the limit. Time the player spends on a permission prompt does not count against it. */
function deadline(permission?: PermissionStatus, since?: number) {
  const expired = new AbortController()
  const start = (ms: number) =>
    setTimeout(() => expired.abort(new DOMException(t('hosts.timeout'), 'TimeoutError')), ms)
  // A fallback request spends only the time left after probing the list.
  const elapsed = since === undefined ? 0 : performance.now() - since
  let timer = start(Math.ceil((permission ? promptLimit : requestLimit) - elapsed))
  const clear = () => {
    clearTimeout(timer)
    permission?.removeEventListener('change', settled)
  }
  // The prompt is over once the player answers or the host responds.
  const settled = () => {
    if (!permission) return
    clear()
    permission = undefined
    timer = start(requestLimit)
  }
  permission?.addEventListener('change', settled)
  return { signal: expired.signal, settled, clear }
}

/** Whether the player allowed access. The answer can arrive just after the request it failed. */
async function allowed(permission: PermissionStatus) {
  if (permission.state === 'prompt') await new Promise<void>(resolve => {
    const done = () => {
      clearTimeout(timer)
      permission.removeEventListener('change', done)
      resolve()
    }
    const timer = setTimeout(done, lateGrantLimit)
    permission.addEventListener('change', done)
  })
  return permission.state === 'granted'
}

export class SessionHost {
  /** Only a page served by the host itself can skip address entry. */
  static readonly page = Symbol('page origin')
  readonly origin: string
  readonly secure: boolean
  readonly control: string
  /** Set by the negotiated offer: the receiver runs the host's shaders. */
  hostShaders = false
  lang?: string
  /** The current offer's validated path, pinned to the host that answered. */
  otherPage?: string
  secureWays?: SecureWays
  /** Set once any request here got a response, however its body ends. */
  answered = false

  constructor(origin: string | typeof SessionHost.page) {
    this.origin = origin === SessionHost.page ? location.origin : sessionOrigin(origin)
    this.secure = this.origin.startsWith('https:')
    this.control = this.origin.replace(/^http/, 'ws') + '/client/session/control'
  }

  private async read(kind: keyof typeof routes, signal: AbortSignal, exact?: number, query = '', since?: number) {
    const [route, limit] = routes[kind]
    const path = route + query
    const max = exact ?? limit
    if (!Number.isInteger(max) || max < 1 || max > limit) throw new Error(t('download.invalid_size'))
    // Only the first request of a check can open the prompt.
    const permission = kind === 'offer' && this.origin !== location.origin ? await undecidedAccess(this.origin) : undefined
    const limited = deadline(permission, since)
    const either = AbortSignal.any([signal, limited.signal])
    try {
      signal.throwIfAborted()
      try {
        return await this.download(kind, path, max, either, limited.settled)
      } catch (error) {
        // Chromium can fail a request that waited at the prompt even though the player allowed it.
        if (!permission || !(error instanceof TypeError) || !await allowed(permission)) throw error
        either.throwIfAborted()
        return await this.download(kind, path, max, either, limited.settled)
      }
    } finally {
      limited.clear()
    }
  }

  private async download(kind: keyof typeof routes | 'icon', path: string, max: number, signal: AbortSignal, responded?: () => void) {
    const response = await fetch(this.origin + path, {
      redirect: 'error', credentials: 'omit', cache: 'no-store', referrerPolicy: 'no-referrer',
      signal,
    })
    this.answered = true
    responded?.()
    if (kind === 'offer' && [404, 410].includes(response.status)) {
      await response.body?.cancel()
      throw new Error(t('hosts.update_host'))
    }
    if (response.status !== 200 || !response.body) {
      await response.body?.cancel()
      throw new Error(t('hosts.request_rejected'))
    }
    const reader = response.body.getReader()
    const buffer = new Uint8Array(max)
    let used = 0
    try {
      while (true) {
        const { done, value } = await reader.read()
        if (done) break
        if (value.length > max - used) throw new Error(t('download.too_large'))
        buffer.set(value, used)
        used += value.length
      }
    } finally {
      await reader.cancel()
    }
    return buffer.slice(0, used)
  }

  receiverOptions(descriptor: Descriptor) {
    const receiver = import.meta.env.RECEIVER_BASE ?? '/receiver/'
    return {
      endpoint: relay(this.origin, descriptor),
      carrier: 'websocket' as const,
      ...(this.hostShaders ? {} : { shaderMode: 'parametersOnly' as const }),
      rejectResourceRedirects: true,
      // The browser's local network grant applies to window fetches. A page the host serves
      // itself needs no grant, and neither does an HTTPS host.
      fetchInWorker: this.secure || this.origin === location.origin,
      core: {
        glueUrl: receiver + 'rs_gsw_wasm_client.js',
        wasmUrl: receiver + 'rs_gsw_wasm_bg.wasm',
        buildUrl: receiver + (import.meta.env.MODE === 'hosted' ? 'build.txt' : 'build.json'),
      },
    }
  }

  private negotiate(core: CoreSession, bytes: Uint8Array, installed: string[], preference: string) {
    let offer: string
    try {
      offer = new TextDecoder('utf-8', { fatal: true, ignoreBOM: true }).decode(bytes)
    } catch {
      // The host did answer, so this is no `TypeError` of an unreachable one.
      throw new Error(t('hosts.offer_invalid'))
    }
    if (!this.secure) {
      installed = installed.filter(capability => capability !== 'prediction')
      if (preference === 'A') preference = 'B'
    }
    const result = JSON.parse(core.call('session_start', JSON.stringify({ offer, installed, preference })))
    // A seat choice prevents joining, but still identifies a game during a race.
    if (!result.ok && result.error !== 'seat_unavailable')
      throw new Error(t('hosts.offer_invalid'))
    return result
  }

  /** One offer, with the race controlling the deadline and any retry after a permission grant. */
  async probe(core: Core, signal: AbortSignal, installed: string[], preference: string) {
    const [path, max] = routes.offer
    const bytes = await this.download('offer', path + minorQuery + '&lang=' + language, max, signal)
    signal.throwIfAborted()
    const session = core.createSession()
    try {
      this.negotiate(session, bytes, installed, preference)
    } finally {
      session.free()
    }
  }

  async start(core: CoreSession, signal: AbortSignal, installed = ['stream'], preference = 'C', since?: number) {
    const ask = async (tag?: string) => {
      const query = tag ? minorQuery + '&lang=' + tag : minorQuery
      const bytes = await this.read('offer', signal, undefined, query, since)
      signal.throwIfAborted()
      return this.negotiate(core, bytes, installed, preference)
    }
    let result = await ask(language)
    let lang = hostLanguage(result.languages ?? [], choices)
    // English can be the UI fallback without being a device preference.
    if (lang !== language && (lang || result.languages?.includes(language))) {
      // Only the offer for this language describes the matching profile bytes.
      core.call('session_event', JSON.stringify({ viewGeneration: result.viewGeneration, event: { type: 'disconnect' } }))
      result = await ask(lang)
      if (!result.languages?.includes(lang)) lang = undefined
    }
    this.lang = lang
    this.otherPage = result.otherPage ? this.origin + result.otherPage : undefined
    this.secureWays = result.secure
    this.hostShaders = result.hostShaders === true
    return result
  }

  async players(core: Core, signal: AbortSignal): Promise<PlayerList> {
    const bytes = await this.read('players', signal, undefined, this.lang ? '?lang=' + this.lang : '')
    signal.throwIfAborted()
    let text: string
    try {
      text = new TextDecoder('utf-8', { fatal: true, ignoreBOM: true }).decode(bytes)
    } catch {
      throw new Error(t('join.invalid_player_list'))
    }
    const result = JSON.parse(core.call('session_players', JSON.stringify({ text })))
    if (result.error === 'invalid_players') throw new Error(t('join.invalid_player_list'))
    if (!result.ok) throw new Error(t('join.players_failed'))
    return result
  }

  /** The core has already checked the descriptor path. Only decode PNG and WebP. */
  async playerIcon(path: string, signal: AbortSignal) {
    const limited = deadline()
    try {
      const bytes = await this.download('icon', path, 256 * 1024, AbortSignal.any([signal, limited.signal]))
      const matches = (offset: number, signature: string) =>
        [...signature].every((c, i) => bytes[offset + i] === c.charCodeAt(0))
      if (matches(0, '\x89PNG\r\n\x1a\n')) return new Blob([bytes], { type: 'image/png' })
      if (matches(0, 'RIFF') && matches(8, 'WEBP')) return new Blob([bytes], { type: 'image/webp' })
    } finally {
      limited.clear()
    }
  }

  /** `minor` is the negotiated session minor: a host that has one describes its profile for the query. */
  async artifact(kind: 'profile' | 'predictor', spec: Artifact, signal: AbortSignal, minor?: SessionMinor) {
    if (kind === 'predictor' && !this.secure) throw new Error(t('download.https_prediction'))
    let query = kind === 'profile' && minor ? minorQuery : ''
    if (query && this.lang) query += '&lang=' + this.lang
    const bytes = await this.read(kind, signal, spec.bytes, query)
    const digest = globalThis.crypto?.subtle
      ? new Uint8Array(await crypto.subtle.digest('SHA-256', bytes))
      : sha256(bytes)
    if (bytes.length !== spec.bytes || Array.from(digest, b => b.toString(16).padStart(2, '0')).join('') !== spec.sha256)
      throw new Error(t('download.mismatch'))
    signal.throwIfAborted()
    return bytes
  }
}
