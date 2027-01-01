// @vitest-environment node
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import links from '../../docs/vectors/session/links.json'
import vectors from '../../docs/vectors/session/origins.json'
import { core } from './test-core'
import { deniedAccess, enteredAddress, SessionHost, sessionOrigin, type Descriptor } from '../src/session-host'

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
const offerBody = offer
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

  it.each(links.names)('takes no name that the app alone can look up: $input', ({ input }) => {
    expect(() => sessionOrigin(enteredAddress(input))).toThrow()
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

  it.each([
    ['a secure host', origin, 'https://website.example', true],
    ['a plain host on the page it serves', SessionHost.page, local, true],
    ['a plain host on the Website', local, 'https://website.example', false],
  ] as const)('chooses how to fetch the resources of %s', (_, host, page, fetchInWorker) => {
    vi.stubGlobal('location', new URL(page))
    expect(new SessionHost(host).receiverOptions(descriptor).fetchInWorker).toBe(fetchInWorker)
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
    const shaders = new SessionHost(origin)
    shaders.hostShaders = true
    expect(shaders.receiverOptions(descriptor)).not.toHaveProperty('shaderMode')
    const relay = (descriptor: Descriptor) => new SessionHost(origin).receiverOptions(descriptor).endpoint
    expect(relay(descriptor)).toEqual({
      ...descriptor, resourceBase: origin + address, url: socket + address + '/ws',
    })
    for (const bad of ['http://host', 'https://client.example', origin + '/path', 'https://other@host', origin + '?q', origin + '#f'])
      expect(() => sessionOrigin(bad)).toThrow()
    for (const base of ['https://host.example:8080', '//other', address + '/..', address + '?foo', address + '/'])
      expect(() => relay({ ...descriptor, resourceBase: base, url: base + '/ws' })).toThrow()
    expect(() => relay({ ...descriptor, url: '/other/ws' })).toThrow()
    expect(() => relay({ ...descriptor, url: 'ws://10.0.0.2' + address + '/ws' })).toThrow()
    expect(() => relay({ ...descriptor, resourceBase: 'http://10.0.0.2' + address })).toThrow()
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

  it.each([origin, local])('runs the shaders of a host at %s only after both sides agree', async origin => {
    const withShaders = JSON.stringify({ ...JSON.parse(offer), minor: 1, hostShaders: true })
    const cases = [[withShaders, ['stream', 'hostShaders'], true], [withShaders, ['stream'], false],
      [offer, ['stream', 'hostShaders'], false]] as const
    for (const [body, installed, expected] of cases) {
      vi.stubGlobal('fetch', vi.fn(async () => new Response(body)))
      const handle = core.createSession()
      const host = new SessionHost(origin)
      try {
        await host.start(handle, signal, [...installed])
        expect(host.hostShaders).toBe(expected)
      } finally { handle.free() }
    }
  })

  it.each([origin, local])('loads only the bounded offer from %s and preserves the session for control', async origin => {
    const request = vi.fn(async () => new Response(offer))
    vi.stubGlobal('fetch', request)
    const handle = core.createSession()
    try {
      expect(await new SessionHost(origin).start(handle, signal)).toMatchObject({ selected: 'C', viewGeneration: 1 })
      expect(request).toHaveBeenCalledExactlyOnceWith(origin + '/client/session/offer.json?minor=1&lang=en', expect.objectContaining({
        credentials: 'omit', redirect: 'error', cache: 'no-store', referrerPolicy: 'no-referrer',
      }))
    } finally { handle.free() }
  })

  it.each([
    ['a host from before minors', {}, undefined, '/client/session/profile.json'],
    ['this minor', { minor: 1 }, 1, '/client/session/profile.json?minor=1'],
    ['a later minor', { minor: 2 }, 1, '/client/session/profile.json?minor=1'],
  ])('asks %s for its profile', async (_, extra, minor, path) => {
    const request = vi.fn(async (url: string) => new Response(
      url.includes('offer') ? JSON.stringify({ ...JSON.parse(offer), ...extra }) : 'abc'))
    vi.stubGlobal('fetch', request)
    const host = new SessionHost(origin)
    const handle = core.createSession()
    try {
      const negotiated = await host.start(handle, signal)
      expect(negotiated.minor).toBe(minor)
      const spec = { bytes: 3, sha256: 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad' }
      await host.artifact('profile', spec, signal, negotiated.minor)
      await host.artifact('predictor', spec, signal, negotiated.minor)
      expect(request.mock.calls.map(call => call[0])).toEqual(
        ['/client/session/offer.json?minor=1&lang=en', path, '/client/session/predictor.wasm'].map(asked => origin + asked))
    } finally { handle.free() }
  })

  it.each([
    ['en', 'en', false], ['fr', 'fr', false], ['ja', undefined, false], ['en', undefined, true],
  ] as const)('pairs the profile and list with the offer for %s (match %s, fallback %s)',
    async (offered, lang, fallback) => {
      const spec = { bytes: 3, sha256: 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad' }
      const request = vi.fn(async (url: string) => {
        if (url.includes('players')) return Response.json({ revision: 1, nameEntry: true, players: [] })
        if (url.includes('profile')) return new Response('abc')
        const document = JSON.parse(offer)
        const first = url.endsWith('lang=en') && (fallback || lang === 'fr')
        document.layers.push({ layer: 'B', features: [{ id: 'controls', label: 'Controls' }],
          fallback: 'Stream only', requires: ['profile'], schema: 1, ...spec, bytes: first ? 4 : spec.bytes })
        return Response.json({ ...document, minor: 1, languages: [offered] })
      })
      vi.stubGlobal('fetch', request)
      const { choices } = await import('../src/i18n')
      const saved = choices.slice()
      if (fallback) choices.length = 0
      else choices.push('fr')
      const host = new SessionHost(origin)
      const handle = core.createSession()
      try {
        const negotiated = await host.start(handle, signal, ['stream', 'profile'], 'B')
        expect(host.lang).toBe(lang)
        expect(negotiated.selected).toBe('B')
        await host.artifact('profile', negotiated.available[1], signal, negotiated.minor)
        await host.players(core, signal)
        expect(request.mock.calls.map(call => call[0].slice(origin.length))).toEqual([
          '/client/session/offer.json?minor=1&lang=en',
          ...(fallback ? ['/client/session/offer.json?minor=1'] : []),
          ...(lang === 'fr' ? ['/client/session/offer.json?minor=1&lang=fr'] : []),
          '/client/session/profile.json?minor=1' + (lang ? '&lang=' + lang : ''),
          '/client/session/players.json' + (lang ? '?lang=' + lang : ''),
        ])
      } finally {
        choices.splice(0, choices.length, ...saved)
        handle.free()
      }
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

  it.each([
    ['denied', true], ['granted', false], ['prompt', false],
  ] as const)('reports a denial only where the browser says so: %s', async (state, denied) => {
    const asked: string[] = []
    vi.stubGlobal('navigator', { permissions: { query: async ({ name }: { name: string }) => {
      asked.push(name)
      return { state }
    } } })
    expect(await deniedAccess(local)).toBe(denied)
    expect(await deniedAccess('https://127.0.0.1:13337')).toBe(denied)
    expect(asked).toEqual(['local-network', 'loopback-network'])
  })

  it('reports no denial where the browser cannot tell', async () => {
    vi.stubGlobal('navigator', { permissions: { query: async () => { throw new TypeError('unknown name') } } })
    expect(await deniedAccess(local)).toBe(false)
    vi.stubGlobal('navigator', {})
    expect(await deniedAccess(local)).toBe(false)
  })

  describe('waiting for a silent host', () => {
    class Permission extends EventTarget { constructor(public state: PermissionState) { super() } }
    const loopback = 'https://127.0.0.1:13337'
    // Every other name exists and stays undecided, as the old one does in current Chromium.
    const begin = async (host: string, known: Record<string, Permission | undefined>, respond?: (signal: AbortSignal) => Response) => {
      vi.useFakeTimers()
      vi.stubGlobal('navigator', { permissions: { query: async ({ name }: { name: string }) => {
        if (name in known && !known[name]) throw new TypeError(name)
        return known[name] ?? new Permission('prompt')
      } } })
      vi.stubGlobal('fetch', (_: string, { signal }: RequestInit) => respond ? Promise.resolve(respond(signal!))
        : new Promise((_, reject) => signal!.addEventListener('abort', () => reject(signal!.reason))))
      const ended = vi.fn()
      const session = new SessionHost(host)
      return { ended, async offer(since?: number) {
        const handle = core.createSession()
        session.start(handle, signal, undefined, undefined, since)
          .finally(() => handle.free()).then(() => ended(), error => ended(error.name))
        await vi.advanceTimersByTimeAsync(0)
      }, async artifact() {
        session.artifact('profile', { bytes: 3, sha256: '0'.repeat(64) }, signal).catch(error => ended(error.name))
        await vi.advanceTimersByTimeAsync(0)
      } }
    }
    const endsAfter = async (ended: ReturnType<typeof vi.fn>, ms: number) => {
      await vi.advanceTimersByTimeAsync(ms - 100)
      expect(ended).not.toHaveBeenCalled()
      await vi.advanceTimersByTimeAsync(200)
      expect(ended).toHaveBeenCalledExactlyOnceWith('TimeoutError')
    }
    afterEach(() => vi.useRealTimers())

    it.each([['granted', 15_000], ['prompt', 60_000]] as const)(
      'counts the race against the fallback deadline with permission %s', async (state, limit) => {
        const { ended, offer } = await begin(local, { 'local-network': new Permission(state) })
        const since = performance.now()
        await vi.advanceTimersByTimeAsync(2000)
        await offer(since)
        await endsAfter(ended, limit - 2000)
      })

    it.each([
      [local, { 'local-network': new Permission('granted') }],
      [origin, { 'local-network': new Permission('denied') }],
      [loopback, { 'loopback-network': new Permission('granted') }],
      [local, { 'local-network': undefined, 'local-network-access': new Permission('granted') }],
      [local, { 'local-network': undefined, 'local-network-access': undefined }],
    ])('stops after 15 s on %s when no prompt can open', async (host, known) => {
      const { ended, offer } = await begin(host, known)
      await offer()
      await endsAfter(ended, 15_000)
    })

    it.each([
      [local, 'local-network', {}], [loopback, 'loopback-network', {}],
      [local, 'local-network-access', { 'local-network': undefined }],
    ])('gives %s its full 15 s once the player answers for %s', async (host, name, others) => {
      const permission = new Permission('prompt')
      const { ended, offer } = await begin(host, { ...others, [name]: permission })
      await offer()
      await vi.advanceTimersByTimeAsync(40_000)
      permission.state = 'granted'
      permission.dispatchEvent(new Event('change'))
      await endsAfter(ended, 15_000)
    })

    it('stops after 60 s without an answer', async () => {
      const { ended, offer } = await begin(local, {})
      await offer()
      await endsAfter(ended, 60_000)
    })

    it('limits later downloads to 15 s while the permission stays undecided', async () => {
      const { ended, artifact } = await begin(origin, {})
      await artifact()
      await endsAfter(ended, 15_000)
    })

    it('leaves the prompt behind once the host responds', async () => {
      const stalled = (signal: AbortSignal) => new Response(new ReadableStream({
        start: body => signal.addEventListener('abort', () => body.error(signal.reason)),
      }))
      const { ended, offer } = await begin(origin, {}, stalled)
      await offer()
      await endsAfter(ended, 15_000)
    })

    it.each([
      ['granted', 0, 2], ['granted', 500, 2], ['denied', 0, 1], ['denied', 500, 1], ['prompt', 0, 1],
    ] as const)('after a failed request, permission %s %i ms later makes %i requests', async (state, delay, requests) => {
      const permission = new Permission('prompt')
      const { ended, offer } = await begin(local, { 'local-network': permission })
      const request = vi.fn(async () => { throw new TypeError('Failed to fetch') })
      vi.stubGlobal('fetch', request)
      const answer = () => {
        permission.state = state
        if (state !== 'prompt') permission.dispatchEvent(new Event('change'))
      }
      if (delay) setTimeout(answer, delay)
      else request.mockImplementationOnce(async () => { answer(); throw new TypeError('Failed to fetch') })
      await offer()
      await vi.advanceTimersByTimeAsync(1100)
      expect(ended).toHaveBeenCalledExactlyOnceWith('TypeError')
      expect(request).toHaveBeenCalledTimes(requests)
    })

    it('completes the check when the second request succeeds', async () => {
      const permission = new Permission('prompt')
      const { ended, offer } = await begin(local, { 'local-network': permission })
      const request = vi.fn(async () => new Response(offerBody)).mockImplementationOnce(async () => {
        permission.state = 'granted'
        throw new TypeError('Failed to fetch')
      })
      vi.stubGlobal('fetch', request)
      await offer()
      expect(request).toHaveBeenCalledTimes(2)
      expect(ended).toHaveBeenCalledExactlyOnceWith()
    })
  })
})

describe('session player downloads', () => {
  const icon = '/client/session/icons/one'
  const host = () => new SessionHost(origin)

  it('checks the original list text, its encoding and the 64 KiB limit', async () => {
    const list = '{"revision":0,"nameEntry":true,"players":[]}'
    const request = vi.fn()
      .mockResolvedValueOnce(new Response(list.padEnd(65536)))
      .mockResolvedValueOnce(new Response(list.padEnd(65537)))
      .mockResolvedValueOnce(new Response('\ufeff' + list))
      .mockResolvedValueOnce(new Response(Uint8Array.of(255)))
    vi.stubGlobal('fetch', request)
    await expect(host().players(core, signal)).resolves.toMatchObject({ players: [] })
    await expect(host().players(core, signal)).rejects.toThrow(/large/)
    await expect(host().players(core, signal)).rejects.toThrow(/Invalid player list/)
    await expect(host().players(core, signal)).rejects.toThrow()
    expect(request).toHaveBeenCalledWith(origin + '/client/session/players.json', expect.objectContaining({
      credentials: 'omit', redirect: 'error', cache: 'no-store',
    }))
  })

  it('limits icons to 256 KiB and only passes PNG and WebP to the image decoder', async () => {
    const bytes = new Uint8Array(256 * 1024)
    bytes.set(new TextEncoder().encode('RIFF1234WEBP'))
    const request = vi.fn()
      .mockResolvedValueOnce(new Response(bytes))
      .mockResolvedValueOnce(new Response(new Uint8Array(bytes.length + 1)))
      .mockResolvedValueOnce(new Response('<svg/>', { headers: { 'content-type': 'image/png' } }))
    vi.stubGlobal('fetch', request)
    await expect(host().playerIcon(icon, signal)).resolves.toMatchObject({ type: 'image/webp', size: bytes.length })
    await expect(host().playerIcon(icon, signal)).rejects.toThrow(/large/)
    await expect(host().playerIcon(icon, signal)).resolves.toBeUndefined()
    expect(request).toHaveBeenCalledWith(origin + icon, expect.objectContaining({
      credentials: 'omit', redirect: 'error', referrerPolicy: 'no-referrer',
    }))
  })
})

it.each(['http://game.local:13337', 'http://lan', 'http://[fd00::1]', 'https://tunnel.example'])(
  'uses the page origin %s only in the hosted client', site => {
    vi.stubGlobal('location', new URL(site + '/?host=https://elsewhere'))
    expect(() => new SessionHost(site)).toThrow()
    const host = new SessionHost(SessionHost.page)
    const socket = site.replace(/^http/, 'ws')
    expect(host.origin).toBe(site)
    expect(host.secure).toBe(site.startsWith('https:'))
    expect(host.control).toBe(socket + '/client/session/control')
    expect(host.receiverOptions(descriptor).endpoint).toEqual({
      ...descriptor, resourceBase: site + address, url: socket + address + '/ws',
    })
    expect(() => host.receiverOptions({ ...descriptor, url: 'ws://elsewhere' })).toThrow()
  })

it('checks exact profile bytes without Web Crypto on a plain HTTP page', async () => {
  vi.stubGlobal('location', new URL('http://game.local'))
  vi.stubGlobal('crypto', {})
  vi.stubGlobal('fetch', async () => new Response('abc'))
  const host = new SessionHost(local)
  const spec = { bytes: 3, sha256: 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad' }
  await expect(host.artifact('profile', spec, signal)).resolves.toEqual(new TextEncoder().encode('abc'))
  await expect(host.artifact('profile', { ...spec, sha256: '0'.repeat(64) }, signal)).rejects.toThrow(/match/)
})
