// @vitest-environment node
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { loadSavedHosts, rememberHost } from '../src/address/saved-hosts'
import { sessionOrigin } from '../src/session-host'

beforeEach(() => {
  const stored = new Map<string, string>()
  vi.stubGlobal('location', new URL('https://client.example'))
  vi.stubGlobal('localStorage', {
    getItem: (key: string) => stored.get(key) ?? null,
    setItem: (key: string, value: string) => stored.set(key, value),
  })
})
afterEach(() => vi.unstubAllGlobals())

describe('saved hosts', () => {
  it('reads back a VPN address, and localhost as 127.0.0.1', () => {
    rememberHost(sessionOrigin('100.86.76.72'))
    rememberHost(sessionOrigin('localhost'))
    expect(loadSavedHosts().map(host => host.origin))
      .toEqual(['http://127.0.0.1:13337', 'http://100.86.76.72:13337'])
  })
})
