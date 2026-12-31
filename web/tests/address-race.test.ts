// @vitest-environment node
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { raceAddresses } from '../src/address/address-race'
import { core, live_sessions } from './test-core'

const front = 'http://192.168.1.5:13337'
const second = 'http://10.0.0.3:13337'
const third = 'http://172.16.0.4:13337'
const loopback = 'http://127.0.0.1:13337'
const offer = {
  sessionVersion: 1, gameId: 'example', autoSeat: true, hostLobby: false, streamVersions: [24],
  layers: [{ layer: 'C', features: [{ id: 'stream', label: 'Stream' }], fallback: 'Required', requires: ['stream'] }],
}

beforeEach(() => {
  vi.useFakeTimers()
  vi.stubGlobal('location', new URL('https://client.example'))
})
afterEach(() => {
  vi.useRealTimers()
  vi.unstubAllGlobals()
  expect(live_sessions()).toBe(0)
})

async function begin(state: PermissionState = 'granted', origins = [front, second], elapsed = 0) {
  const permission = Object.assign(new EventTarget(), { state })
  const query = vi.fn(async () => permission)
  vi.stubGlobal('navigator', { permissions: { query } })
  const requests: { url: string, options: RequestInit, signal: AbortSignal,
    open: (body?: string, status?: number) => void, close: () => void }[] = []
  vi.stubGlobal('fetch', (url: string, options: RequestInit) => new Promise<Response>((resolve, reject) => {
    const signal = options.signal!
    signal.addEventListener('abort', () => reject(signal.reason))
    requests.push({ url, options, signal,
      open: (body = JSON.stringify(offer), status = 200) => resolve(new Response(body, { status })),
      close: () => reject(new TypeError('Failed to fetch')),
    })
  }))
  const controller = new AbortController()
  const ended = vi.fn()
  const prompting = vi.fn()
  const [first, ...others] = origins
  const since = performance.now()
  await vi.advanceTimersByTimeAsync(elapsed)
  raceAddresses({ front: first, others }, {
    core, installed: ['stream', 'prediction', 'hostShaders'], preference: 'A',
    signal: controller.signal, since, prompting,
  }).then(ended, error => ended(error.name))
  await vi.advanceTimersByTimeAsync(0)
  return { requests, controller, ended, prompting, query, since, answer(state: PermissionState) {
    permission.state = state
    permission.dispatchEvent(new Event('change'))
  } }
}

it('starts every bounded offer together and lets the front address win within 300 ms', async () => {
  const { requests, ended } = await begin('granted', [front, second, third])
  expect(requests.map(r => r.url)).toEqual([front, second, third].map(o => o + '/client/session/offer.json?minor=1&lang=en'))
  for (const request of requests) expect(request.options).toMatchObject({
    credentials: 'omit', redirect: 'error', cache: 'no-store', referrerPolicy: 'no-referrer',
  })
  requests[1].open()
  await vi.advanceTimersByTimeAsync(300)
  expect(ended).not.toHaveBeenCalled()
  requests[0].open()
  await vi.advanceTimersByTimeAsync(0)
  expect(ended).toHaveBeenCalledExactlyOnceWith({ winner: front })
  expect(requests[2].signal.aborted).toBe(true)
})

it('gives the first answer the win after 300 ms from the choice, including setup time', async () => {
  const { requests, ended } = await begin('granted', [front, second, third], 120)
  requests[2].open()
  await vi.advanceTimersByTimeAsync(10)
  requests[1].open()
  await vi.advanceTimersByTimeAsync(169)
  expect(ended).not.toHaveBeenCalled()
  await vi.advanceTimersByTimeAsync(2)
  expect(ended).toHaveBeenCalledExactlyOnceWith({ winner: third })
  expect(requests[0].signal.aborted).toBe(true)
})

it.each([front, second])('accepts the first answer from %s immediately after 300 ms', async winner => {
  const { requests, ended } = await begin()
  await vi.advanceTimersByTimeAsync(600)
  requests[winner === front ? 0 : 1].open()
  await vi.advanceTimersByTimeAsync(0)
  expect(ended).toHaveBeenCalledExactlyOnceWith({ winner })
})

it.each([true, false])('ends as soon as the front is closed and another has opened (closed first: %s)', async closed => {
  const { requests, ended } = await begin()
  if (closed) requests[0].close()
  else requests[1].open()
  await vi.advanceTimersByTimeAsync(30)
  expect(ended).not.toHaveBeenCalled()
  if (closed) requests[1].open()
  else requests[0].close()
  await vi.advanceTimersByTimeAsync(0)
  expect(ended).toHaveBeenCalledExactlyOnceWith({ winner: second })
})

it.each([
  ['a foreign page', '<html>Welcome</html>', 200],
  ['an incomplete offer', '{"sessionVersion":1}', 200],
  ['a non-200 response', JSON.stringify(offer), 201],
  ['an oversized offer', JSON.stringify(offer).padEnd(16385), 200],
] as const)('does not count %s as an open game', async (_, body, status) => {
  const { requests, ended } = await begin()
  requests[0].open(body, status)
  await vi.advanceTimersByTimeAsync(10)
  requests[1].open()
  await vi.advanceTimersByTimeAsync(0)
  expect(ended).toHaveBeenCalledExactlyOnceWith({ winner: second })
})

it('counts a host that requires a seat choice', async () => {
  const { requests, ended } = await begin()
  requests[0].open(JSON.stringify({ ...offer, autoSeat: false }))
  await vi.advanceTimersByTimeAsync(0)
  expect(ended).toHaveBeenCalledExactlyOnceWith({ winner: front })
})

it('falls back at once when all addresses close', async () => {
  const { requests, ended, since } = await begin()
  requests.forEach(request => request.close())
  await vi.advanceTimersByTimeAsync(0)
  expect(ended).toHaveBeenCalledExactlyOnceWith({ fallbackSince: since })
})

it('aborts silent probes after 2 s and counts that time against the fallback', async () => {
  const { requests, ended, since } = await begin('granted', [front, second], 100)
  await vi.advanceTimersByTimeAsync(1899)
  expect(ended).not.toHaveBeenCalled()
  await vi.advanceTimersByTimeAsync(1)
  expect(ended).toHaveBeenCalledExactlyOnceWith({ fallbackSince: since })
  expect(requests.every(r => r.signal.aborted)).toBe(true)
})

it('starts fresh probes and the front allowance at the grant', async () => {
  const { requests, ended, answer, prompting } = await begin('prompt')
  expect(prompting).toHaveBeenCalledWith(true)
  await vi.advanceTimersByTimeAsync(40_000)
  expect(ended).not.toHaveBeenCalled()
  answer('granted')
  expect(prompting).toHaveBeenLastCalledWith(false)
  expect(requests).toHaveLength(4)
  expect(requests.slice(0, 2).every(r => r.signal.aborted)).toBe(true)
  requests[3].open()
  await vi.advanceTimersByTimeAsync(299)
  expect(ended).not.toHaveBeenCalled()
  await vi.advanceTimersByTimeAsync(2)
  expect(ended).toHaveBeenCalledExactlyOnceWith({ winner: second })
})

it('restarts on a grant 500 ms after all failed and counts both limits from the grant', async () => {
  const { requests, ended, answer } = await begin('prompt')
  requests.forEach(request => request.close())
  await vi.advanceTimersByTimeAsync(500)
  const grant = performance.now()
  answer('granted')
  expect(requests).toHaveLength(4)
  await vi.advanceTimersByTimeAsync(1999)
  expect(ended).not.toHaveBeenCalled()
  await vi.advanceTimersByTimeAsync(1)
  expect(ended).toHaveBeenCalledExactlyOnceWith({ fallbackSince: grant })
})

it('waits only one second after every probe failed while undecided', async () => {
  const { requests, ended, answer } = await begin('prompt')
  requests.forEach(request => request.close())
  await vi.advanceTimersByTimeAsync(999)
  expect(ended).not.toHaveBeenCalled()
  await vi.advanceTimersByTimeAsync(1)
  expect(ended).toHaveBeenCalledExactlyOnceWith({ explain: true })
  answer('granted')
  expect(requests).toHaveLength(2)
})

it('ends on refusal', async () => {
  const { requests, ended, answer } = await begin('prompt')
  answer('denied')
  await vi.advanceTimersByTimeAsync(0)
  expect(ended).toHaveBeenCalledExactlyOnceWith({ explain: true })
  expect(requests.every(r => r.signal.aborted)).toBe(true)
})

it.each(['failure', 'refusal'])('starts the loopback fallback clock at the LAN %s', async reason => {
  const { requests, ended, answer } = await begin('prompt', [loopback, second])
  expect(requests).toHaveLength(1)
  expect(requests[0].url).toContain(second)
  await vi.advanceTimersByTimeAsync(20_000)
  const fallbackSince = performance.now()
  if (reason === 'failure') requests[0].close()
  else answer('denied')
  await vi.advanceTimersByTimeAsync(reason === 'failure' ? 1000 : 0)
  expect(ended).toHaveBeenCalledExactlyOnceWith({ fallbackSince })
})

it('does not start a loopback fallback after the entire prompt limit', async () => {
  const { ended } = await begin('prompt', [loopback, second])
  await vi.advanceTimersByTimeAsync(60_000)
  expect(ended).toHaveBeenCalledExactlyOnceWith({ explain: true })
})

it.each([
  [404, '', 1000, 'Use the previous client or update the host.'],
  [404, '', 60_000, 'Use the previous client or update the host.'],
  [200, '{"sessionVersion":1}', 1000, 'The host offer is invalid or incompatible.'],
] as const)('keeps the front reply at status %i with body %s after %i ms undecided', async (status, body, wait, message) => {
  const { requests, ended } = await begin('prompt')
  requests[0].open(body, status)
  if (wait === 1000) requests[1].close()
  await vi.advanceTimersByTimeAsync(wait)
  expect(ended).toHaveBeenCalledExactlyOnceWith({
    host: expect.objectContaining({ origin: front, answered: true }), failure: new Error(message),
  })
  expect(requests).toHaveLength(2)
})

it('gives a silent front 300 ms from another answer while undecided', async () => {
  const { requests, ended } = await begin('prompt')
  await vi.advanceTimersByTimeAsync(20_000)
  requests[1].open()
  await vi.advanceTimersByTimeAsync(299)
  expect(ended).not.toHaveBeenCalled()
  await vi.advanceTimersByTimeAsync(2)
  expect(ended).toHaveBeenCalledExactlyOnceWith({ winner: second })
})

it.each([true, false])('stops at 60 s while undecided (waiting on late grant: %s)', async failed => {
  const { requests, ended } = await begin('prompt')
  await vi.advanceTimersByTimeAsync(59_999)
  expect(ended).not.toHaveBeenCalled()
  if (failed) requests.forEach(request => request.close())
  await vi.advanceTimersByTimeAsync(1)
  expect(ended).toHaveBeenCalledExactlyOnceWith({ explain: true })
  expect(requests.every(r => r.signal.aborted)).toBe(true)
})

it.each([true, false])('skips loopback probes in a mixed list (loopback first: %s)', async first => {
  const { requests, ended, query, since } = await begin('granted', first ? [loopback, second] : [second, loopback])
  expect(query).toHaveBeenCalledExactlyOnceWith({ name: 'local-network' })
  expect(requests).toHaveLength(1)
  expect(requests[0].url).toContain(second)
  requests[0].close()
  await vi.advanceTimersByTimeAsync(0)
  expect(ended).toHaveBeenCalledExactlyOnceWith({ fallbackSince: since })
})

it('aborts all work and ignores a later grant', async () => {
  const { requests, controller, ended, answer } = await begin('prompt')
  controller.abort()
  answer('granted')
  await vi.advanceTimersByTimeAsync(60_000)
  expect(requests).toHaveLength(2)
  expect(requests.every(r => r.signal.aborted)).toBe(true)
  expect(ended).toHaveBeenCalledExactlyOnceWith('AbortError')
})
