// @vitest-environment node
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { core } from './test-core'
import { relay, SessionHost, sessionOrigin, type Descriptor } from '../src/session-host'

const origin = 'https://host.example:13337'
const address = '/render-stream/' + 'a'.repeat(32)
const descriptor: Descriptor = {
  protocol: 24, presentation: [640, 360], token: 'example', resourceBase: address, url: address + '/ws',
}
const offer = JSON.stringify({
  sessionVersion: 1, gameId: 'example', autoSeat: true, hostLobby: false, streamVersions: [24],
  layers: [{ layer: 'C', features: [{ id: 'stream', label: 'Stream' }], fallback: 'Stream required', requires: ['stream'] }],
})
const signal = new AbortController().signal

beforeEach(() => vi.stubGlobal('location', new URL('https://client.example')))
afterEach(() => {
  vi.unstubAllGlobals()
  vi.unstubAllEnvs()
})

describe('installed session host', () => {
  it('pins control and both relay paths to the selected authority', () => {
    const receiver = '/receiver/' + 'a'.repeat(64) + '/'
    vi.stubEnv('RECEIVER_BASE', receiver)
    expect(new SessionHost(origin).control).toBe('wss://host.example:13337/client/session/control')
    expect(new SessionHost(origin).receiverOptions(descriptor)).toMatchObject({
      shaderMode: 'parametersOnly', rejectResourceRedirects: true, carrier: 'websocket',
      core: {
        buildUrl: receiver + 'build.json',
        wasmUrl: receiver + 'rs_gsw_wasm_bg.wasm',
        glueUrl: receiver + 'rs_gsw_wasm_client.js',
      },
    })
    expect(relay(origin, descriptor)).toEqual({
      ...descriptor, resourceBase: origin + address, url: 'wss://host.example:13337' + address + '/ws',
    })
    for (const bad of ['http://host', 'https://client.example', origin + '/path', 'https://other@host', origin + '?q', origin + '#f'])
      expect(() => sessionOrigin(bad)).toThrow()
    for (const base of ['https://host.example:8080', '//other', address + '/..', address + '?foo', address + '/'])
      expect(() => relay(origin, { ...descriptor, resourceBase: base, url: base + '/ws' })).toThrow()
    expect(() => relay(origin, { ...descriptor, url: '/other/ws' })).toThrow()
  })

  it('loads only the bounded offer and preserves the session for control', async () => {
    const request = vi.fn(async () => new Response(offer))
    vi.stubGlobal('fetch', request)
    const handle = core.createSession()
    try {
      expect(await new SessionHost(origin).start(handle, signal)).toMatchObject({ selected: 'C', viewGeneration: 1 })
      expect(request).toHaveBeenCalledExactlyOnceWith(origin + '/client/session/offer.json', expect.objectContaining({
        credentials: 'omit', redirect: 'error', cache: 'no-store', referrerPolicy: 'no-referrer',
      }))
    } finally { handle.free() }
  })

  it('rejects a leading BOM without altering the offer', async () => {
    const handle = core.createSession()
    vi.stubGlobal('fetch', async () => new Response('\ufeff' + offer))
    try {
      await expect(new SessionHost(origin).start(handle, signal)).rejects.toThrow(/invalid/)
    } finally { handle.free() }
  })

  it.each([404, 410, 403, 307, 200])('never falls back to legacy code on HTTP %i', async status => {
    const handle = core.createSession()
    const request = vi.fn(async () => new Response('<script>throw 1</script>', { status }))
    vi.stubGlobal('fetch', request)
    try {
      await expect(new SessionHost(origin).start(handle, signal)).rejects.toThrow(
        [404, 410].includes(status) ? /previous client/ : status === 200 ? /invalid/ : /accept/,
      )
      expect(request).toHaveBeenCalledOnce()
    } finally { handle.free() }
  })

  it('enforces byte limits on the body and rechecks size and digest', async () => {
    const host = new SessionHost(origin)
    const spec = { bytes: 3, sha256: '0'.repeat(64) }
    vi.stubGlobal('fetch', async () => new Response('abc'))
    await expect(host.artifact('profile', spec, signal)).rejects.toThrow(/match/)
    spec.sha256 = 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad'
    expect(await host.artifact('profile', spec, signal)).toEqual(new TextEncoder().encode('abc'))
    await expect(host.artifact('profile', { ...spec, bytes: 4 }, signal)).rejects.toThrow(/match/)
    await expect(host.artifact('profile', { ...spec, bytes: 2 }, signal)).rejects.toThrow(/too large/)
    await expect(host.artifact('profile', { ...spec, bytes: 65537 }, signal)).rejects.toThrow(/size/)
  })
})
