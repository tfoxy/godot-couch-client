import { describe, expect, it, vi } from 'vitest'
import { chooseSecureHint, resolveSecureHint, type SecureWays } from '../src/secure-hint'

const site = 'https://client.example/#host=http://192.168.1.5:13337'
const address = 'https://192-168-1-5.example:13337/'
const way = 'Domain name'
const full = { site, address, way }
const chrome = { userAgent: 'AppleWebKit/537.36 Chrome/148.0.0.0 Safari/537.36', maxTouchPoints: 0, localNetwork: true }
const oldChrome = { ...chrome, localNetwork: false }
const firefox = { ...oldChrome, userAgent: 'Gecko/20100101 Firefox/148.0' }
const safari = { ...oldChrome, userAgent: 'Macintosh AppleWebKit/605.1.15 Version/27 Safari/605.1.15' }
const iphone = { ...safari, userAgent: 'iPhone AppleWebKit/605.1.15 CriOS/148.0.0.0 Mobile/15E148 Safari/604.1', maxTouchPoints: 5 }
const ipad = { ...safari, maxTouchPoints: 5 }

describe('the HTTPS way for the browser', () => {
  it.each([
    ['HTTPS page and HTTP host', 'https:', chrome, full, true, undefined],
    ['Chromium with LNA', 'http:', chrome, full, true, { kind: 'link', value: site, faster: false }],
    ['Chromium with LNA, failed address', 'http:', chrome, full, false, { kind: 'link', value: site, faster: false }],
    ['Headless Chromium', 'http:', { ...chrome, userAgent: chrome.userAgent.replace('Chrome/', 'HeadlessChrome/') }, full, true, { kind: 'link', value: site, faster: false }],
    ['Chromium without LNA', 'http:', oldChrome, full, true, { kind: 'link', value: address, faster: false }],
    ['Chromium without site', 'http:', chrome, { address, way }, true, { kind: 'link', value: address, faster: false }],
    ['Firefox', 'http:', firefox, full, true, { kind: 'link', value: address, faster: false }],
    ['Firefox failed address', 'http:', firefox, full, false, undefined],
    ['Firefox site only', 'http:', firefox, { site }, true, undefined],
    ['WebKit desktop', 'http:', safari, full, true, { kind: 'copy', value: address, faster: false }],
    ['Chrome on iPhone', 'http:', iphone, full, true, { kind: 'copy', value: address, faster: true }],
    ['iPad with desktop UA', 'http:', ipad, full, true, { kind: 'copy', value: address, faster: true }],
    ['iPhone way only', 'http:', iphone, { site, way }, undefined, { kind: 'scan', value: way, faster: true }],
    ['WebKit failed address, would show way', 'http:', safari, full, false, undefined],
    ['iPhone failed address, would show way', 'http:', iphone, full, false, undefined],
    ['WebKit way after a failed address', 'http:', safari, { way }, false, undefined],
    ['WebKit site only', 'http:', safari, { site }, false, undefined],
    ['No secure members', 'http:', chrome, {}, false, undefined],
  ] as const)('%s', (_, protocol, browser, ways: SecureWays, works, expected) => {
    expect(chooseSecureHint(protocol, browser, ways, works)).toEqual(expected)
  })

  it('uses the Chromium site without probing the host address', async () => {
    const fetch = vi.fn(async () => new Response())
    vi.stubGlobal('location', new URL('http://192.168.1.5:13337'))
    vi.stubGlobal('navigator', { ...chrome, permissions: { query: async () => ({ state: 'prompt' }) } })
    vi.stubGlobal('fetch', fetch)
    try {
      expect(await resolveSecureHint(full)).toEqual({ kind: 'link', value: site, faster: false })
      expect(fetch).not.toHaveBeenCalled()
    } finally {
      vi.unstubAllGlobals()
    }
  })
})
