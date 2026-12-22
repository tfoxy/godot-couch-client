import type { CoreSession } from '../core'

const routes = {
  offer: ['/client/session/offer.json', 16384],
  profile: ['/client/session/profile.json', 65536],
  predictor: ['/client/session/predictor.wasm', 524288],
} as const

export interface Artifact { bytes: number; sha256: string }
export interface Descriptor {
  url: string
  resourceBase: string
  protocol: 24
  presentation: [number, number]
  token: string
  inputEcho?: boolean
}

export function sessionOrigin(value: string): string {
  if (!/^https:\/\/(?:[a-z0-9.-]+|\[[a-f0-9:.]+\])(?::[0-9]{1,5})?\/?$/i.test(value))
    throw new Error('Enter an HTTPS host address.')
  const url = new URL(value)
  if (url.port === '0' || url.origin === location.origin)
    throw new Error('Choose a separate HTTPS host.')
  return url.origin
}

export function relay(origin: string, descriptor: Descriptor): Descriptor {
  const host = sessionOrigin(origin)
  const base = descriptor.resourceBase
  if (!/^\/render-stream\/[a-f0-9]{32}$/i.test(base) || descriptor.url !== base + '/ws')
    throw new Error('The host did not provide a seat relay.')
  return { ...descriptor, url: 'wss:' + host.slice(6) + descriptor.url, resourceBase: host + base }
}

export class SessionHost {
  readonly origin: string
  readonly control: string

  constructor(origin: string) {
    this.origin = sessionOrigin(origin)
    this.control = 'wss:' + this.origin.slice(6) + '/client/session/control'
  }

  private async read(kind: keyof typeof routes, signal: AbortSignal, exact?: number) {
    const [path, limit] = routes[kind]
    const max = exact ?? limit
    if (!Number.isInteger(max) || max < 1 || max > limit) throw new Error('Invalid download size.')
    const response = await fetch(this.origin + path, {
      redirect: 'error', credentials: 'omit', cache: 'no-store', referrerPolicy: 'no-referrer',
      signal: AbortSignal.any([signal, AbortSignal.timeout(15000)]),
    })
    if (kind === 'offer' && [404, 410].includes(response.status)) {
      await response.body?.cancel()
      throw new Error('Use the previous client or update the host.')
    }
    if (response.status !== 200 || !response.body) {
      await response.body?.cancel()
      throw new Error('The host did not accept the request.')
    }
    const reader = response.body.getReader()
    const buffer = new Uint8Array(max)
    let used = 0
    try {
      while (true) {
        const { done, value } = await reader.read()
        if (done) break
        if (value.length > max - used) throw new Error('Download too large.')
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
      shaderMode: 'parametersOnly' as const,
      rejectResourceRedirects: true,
      core: {
        glueUrl: receiver + 'rs_gsw_wasm_client.js',
        wasmUrl: receiver + 'rs_gsw_wasm_bg.wasm',
        buildUrl: receiver + 'build.json',
      },
    }
  }

  async start(core: CoreSession, signal: AbortSignal, installed = ['stream'], preference = 'C') {
    const bytes = await this.read('offer', signal)
    const offer = new TextDecoder('utf-8', { fatal: true, ignoreBOM: true }).decode(bytes)
    signal.throwIfAborted()
    const result = JSON.parse(core.call('session_start', JSON.stringify({ offer, installed, preference })))
    if (!result.ok) throw new Error(result.error === 'seat_unavailable'
      ? 'The host needs a seat choice before joining.' : 'The host offer is invalid or incompatible.')
    return result
  }

  async artifact(kind: 'profile' | 'predictor', spec: Artifact, signal: AbortSignal) {
    const bytes = await this.read(kind, signal, spec.bytes)
    const digest = new Uint8Array(await crypto.subtle.digest('SHA-256', bytes))
    if (bytes.length !== spec.bytes || Array.from(digest, b => b.toString(16).padStart(2, '0')).join('') !== spec.sha256)
      throw new Error('The download does not match the offer.')
    signal.throwIfAborted()
    return bytes
  }
}
