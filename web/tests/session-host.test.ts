// @vitest-environment node
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import links from '../../docs/vectors/session/links.json'
import vectors from '../../docs/vectors/session/origins.json'
import { core } from './test-core'
import { enteredAddress, relay, SessionHost, sessionOrigin, type Descriptor } from '../src/session-host'

const origin = 'https://host.example:13337'
const local = 'http://192.168.1.5:13337'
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
  it.each(vectors.cases)('checks the entered address $input', ({ input, origin, secure }) => {
    if (origin === null) return expect(() => sessionOrigin(input)).toThrow()
    expect(sessionOrigin(input)).toBe(origin)
    expect(new SessionHost(input).secure).toBe(secure)
  })

  it.each(links.cases)('reads the address box text $input', ({ input, origin }) => {
    if (origin === null) return expect(() => sessionOrigin(enteredAddress(input))).toThrow()
    expect(sessionOrigin(enteredAddress(input))).toBe(origin)
  })

  it('uses the session port only when the address omits the scheme and port', () => {
    expect(sessionOrigin('10.0.0.1')).toBe('http://10.0.0.1:13337')
    expect(sessionOrigin('http://10.0.0.1')).toBe('http://10.0.0.1')
    expect(sessionOrigin('http://10.0.0.1:80/')).toBe('http://10.0.0.1')
  })

  it.each(['127.0.0.2', '10.0.0.1.', '10.0.0.1:0', '10.0.0.1:65536', '10.0.00.1', '10.0.0.1/path',
    '10.0.0.1@10.0.0.2', '10.0.0.1?x', '10.0.0.%31'])('refuses local address %s with or without a scheme', value => {
    expect(() => sessionOrigin(value)).toThrow()
    expect(() => sessionOrigin('http://' + value)).toThrow()
  })

  it('refuses the client origin even in bare form', () => {
    vi.stubGlobal('location', new URL(local))
    expect(() => sessionOrigin(local)).toThrow()
    expect(() => sessionOrigin('192.168.1.5')).toThrow()
  })

  it.each([
    [origin, 'wss://host.example:13337', true],
    [local, 'ws://192.168.1.5:13337', false],
  ] as const)('pins control and both relay paths to %s', (origin, socket, fetchInWorker) => {
    const receiver = '/receiver/' + 'a'.repeat(64) + '/'
    vi.stubEnv('RECEIVER_BASE', receiver)
    expect(new SessionHost(origin).control).toBe(socket + '/client/session/control')
    expect(new SessionHost(origin).receiverOptions(descriptor)).toMatchObject({
      shaderMode: 'parametersOnly', rejectResourceRedirects: true, carrier: 'websocket', fetchInWorker,
      core: {
        buildUrl: receiver + 'build.json',
        wasmUrl: receiver + 'rs_gsw_wasm_bg.wasm',
        glueUrl: receiver + 'rs_gsw_wasm_client.js',
      },
    })
    expect(relay(origin, descriptor)).toEqual({
      ...descriptor, resourceBase: origin + address, url: socket + address + '/ws',
    })
    for (const bad of ['http://host', 'https://client.example', origin + '/path', 'https://other@host', origin + '?q', origin + '#f'])
      expect(() => sessionOrigin(bad)).toThrow()
    for (const base of ['https://host.example:8080', '//other', address + '/..', address + '?foo', address + '/'])
      expect(() => relay(origin, { ...descriptor, resourceBase: base, url: base + '/ws' })).toThrow()
    expect(() => relay(origin, { ...descriptor, url: '/other/ws' })).toThrow()
    expect(() => relay(origin, { ...descriptor, url: 'ws://10.0.0.2' + address + '/ws' })).toThrow()
    expect(() => relay(origin, { ...descriptor, resourceBase: 'http://10.0.0.2' + address })).toThrow()
  })

  it('never advertises or downloads prediction over HTTP', async () => {
    const host = new SessionHost(local)
    const request = vi.fn(async () => new Response(offer))
    vi.stubGlobal('fetch', request)
    const handle = core.createSession()
    const call = vi.spyOn(handle, 'call')
    try {
      await host.start(handle, signal, ['stream', 'prediction'], 'A')
      expect(JSON.parse(call.mock.calls[0][1])).toMatchObject({ installed: ['stream'], preference: 'B' })
      await expect(host.artifact('predictor', { bytes: 3, sha256: '0'.repeat(64) }, signal)).rejects.toThrow(/HTTPS/)
      expect(request).toHaveBeenCalledOnce()
    } finally { handle.free() }
  })

  it.each([origin, local])('loads only the bounded offer from %s and preserves the session for control', async origin => {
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

  it.each([origin, local])('enforces byte limits on the body and rechecks size and digest on %s', async origin => {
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
