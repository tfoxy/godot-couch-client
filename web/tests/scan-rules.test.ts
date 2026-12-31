import { describe, expect, it } from 'vitest'
import { cannotConnect, localName, notACode, ScanRules } from '../src/address/scan-rules'

const warned = (warning: typeof notACode) => ({ warning })

describe('reading a scanned code', () => {
  it('names the host of a join link as the check writes it', () => {
    const rules = new ScanRules()
    expect(rules.read('https://client.example/#host=192.168.1.5', 0)).toEqual({ origin: 'http://192.168.1.5:13337' })
    expect(rules.read('https://host.example:443', 0)).toEqual({ origin: 'https://host.example' })
  })

  it('names a link\u2019s other addresses as the check writes them', () => {
    expect(new ScanRules().read('http://192.168.1.5/#a=10.0.0.3', 0))
      .toStrictEqual({ origin: 'http://192.168.1.5', others: ['http://10.0.0.3'] })
    expect(new ScanRules().read('http://192.168.1.5:13337/#a=10.0.0.3,nonsense', 0))
      .toStrictEqual({ origin: 'http://192.168.1.5:13337' })
  })

  it('warns about other codes, and about a link that the check would refuse', () => {
    const rules = new ScanRules()
    for (const text of ['Living room: café', 'http://example.com:13337', 'https://under_score.example'])
      expect(rules.read(text, 0), text).toEqual(warned(notACode))
  })

  it('takes a VPN address and localhost', () => {
    const rules = new ScanRules()
    expect(rules.read('http://100.86.76.72:13337', 0)).toEqual({ origin: 'http://100.86.76.72:13337' })
    expect(rules.read('http://localhost:13337', 0)).toEqual({ origin: 'http://127.0.0.1:13337' })
  })

  it('says where a .local code or a PC\u2019s name does work', () => {
    for (const text of ['http://couch.local:13337', 'http://my-pc:13337'])
      expect(new ScanRules().read(text, 0), text).toEqual(warned(localName))
  })

  it('takes one word for no game code', () => {
    for (const text of ['my-pc', 'localhost'])
      expect(new ScanRules().read(text, 0), text).toEqual(warned(notACode))
  })

  it('stays quiet while the code is in view, and warns again once it was gone 2 seconds', () => {
    const rules = new ScanRules()
    expect(rules.read('other', 0)).toEqual(warned(notACode))
    for (let now = 200; now <= 10_000; now += 200) expect(rules.read('other', now)).toBeUndefined()
    expect(rules.read('other', 11_999)).toBeUndefined()
    expect(rules.read('other', 13_999)).toEqual(warned(notACode))
    // Another code is news, and does not make the first one news.
    expect(rules.read('second', 14_000)).toEqual(warned(notACode))
    expect(rules.read('other', 14_200)).toBeUndefined()
  })
})

describe('the browsers that block an unencrypted host', () => {
  const mobileSafari = 'AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.5 Mobile/15E148 Safari/604.1'
  const blocked = [
    'Mozilla/5.0 (iPhone; CPU iPhone OS 18_5 like Mac OS X) ' + mobileSafari,
    'Mozilla/5.0 (iPhone; CPU iPhone OS 18_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) CriOS/140.0 Mobile/15E148 Safari/604.1',
    'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.5 Safari/605.1.15',
    'Mozilla/5.0 (Android 15; Mobile; rv:140.0) Gecko/140.0 Firefox/140.0',
    'Mozilla/5.0 (X11; Linux x86_64; rv:140.0) Gecko/20100101 Firefox/140.0',
  ]
  const allowed = [
    'Mozilla/5.0 (Linux; Android 10; K) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0.0.0 Mobile Safari/537.36',
    'Mozilla/5.0 (Linux; Android 10; K) AppleWebKit/537.36 (KHTML, like Gecko) SamsungBrowser/28.0 Chrome/130.0 Mobile Safari/537.36',
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36 Edg/140.0',
  ]

  it('are WebKit and Firefox, and only for HTTP', () => {
    for (const userAgent of blocked) {
      expect(cannotConnect('http://192.168.1.5:13337', userAgent), userAgent).toBe(true)
      expect(cannotConnect('https://host.example', userAgent), userAgent).toBe(false)
    }
    for (const userAgent of allowed)
      expect(cannotConnect('http://192.168.1.5:13337', userAgent), userAgent).toBe(false)
  })
})
