import { describe, expect, it } from 'vitest'
import { appNote, checkFailure, reportText, type Facts } from '../src/address/check-failure'

const facts = (changes: Partial<Facts> = {}): Facts =>
  ({ origin: 'http://192.168.1.5:13337', own: [], blocked: false, denied: false, undecided: false, ...changes })

describe('why a check failed', () => {
  it.each([
    ['one address on another network', ['192.168.0.7'], 'other_network', '192.168.0.7', 2],
    ['one address on the game\u2019s network', ['192.168.1.20'], 'same_network', undefined, undefined],
    ['several, one of them on the game\u2019s network', ['10.8.0.2', '192.168.1.20'], 'same_network', undefined, undefined],
    ['several, the home range first', ['172.17.0.1', '10.8.0.2', '192.168.0.7'], 'other_network', '192.168.0.7', 2],
    ['several, 10 before 172', ['172.17.0.1', '10.8.0.2'], 'other_network', '10.8.0.2', 0],
    ['only a VPN\u2019s', ['10.8.0.2'], 'other_network', '10.8.0.2', 0],
    ['none', [], 'unknown', undefined, undefined],
  ] as const)('with %s', (_, own, cause, device, part) => {
    const failure = checkFailure(facts({ own: [...own] }))
    expect(failure.cause).toBe(cause)
    expect(failure.compared).toEqual(device === undefined ? undefined : { device, game: '192.168.1.5', part })
  })

  it('says what to check, in order', () => {
    expect(checkFailure(facts()).advice.map(text => text.match(/same Wi-Fi|game is open|firewall/)?.[0]))
      .toEqual(['same Wi-Fi', 'game is open', 'firewall'])
    expect(checkFailure(facts({ own: ['192.168.1.20'] })).advice.map(text => text.match(/game is open|firewall/)?.[0]))
      .toEqual(['firewall', 'game is open'])
  })

  // Tailscale and other VPNs hand out 100.64.0.0/10, and the game need not be on this Wi-Fi.
  it.each(['http://100.64.0.1:13337', 'http://100.127.255.254:13337'])(
    'does not ask for the same Wi-Fi for %s', origin => {
      for (const own of [[], ['192.168.0.7']]) {
        const failure = checkFailure(facts({ origin, own }))
        expect(failure.cause).toBe('unknown')
        expect(failure.advice.map(text => text.match(/same Wi-Fi|game is open|firewall/)?.[0]))
          .toEqual(['game is open', 'firewall'])
      }
    })

  it('asks for the same Wi-Fi just past that range', () => {
    expect(checkFailure(facts({ origin: 'http://100.128.0.1:13337' })).advice[0]).toMatch(/same Wi-Fi/)
  })

  it('never states a cause as certain', () => {
    expect(checkFailure(facts({ own: ['192.168.0.7'] })).title).toMatch(/probably/)
    for (const own of [[], ['192.168.1.20']]) expect(checkFailure(facts({ own })).title).toMatch(/may/)
  })

  it('puts the browser\u2019s block before a denied access, and both before the network', () => {
    const elsewhere = { own: ['192.168.0.7'] }
    expect(checkFailure(facts({ ...elsewhere, blocked: true, denied: true }))).toMatchObject({ cause: 'blocked' })
    expect(checkFailure(facts({ ...elsewhere, denied: true }))).toMatchObject({ cause: 'denied' })
    for (const restriction of [{ blocked: true }, { denied: true }])
      expect(checkFailure(facts({ ...elsewhere, ...restriction })).compared).toBeUndefined()
  })

  it.each(['https://game.example', 'https://203.0.113.5', 'http://127.0.0.1:13337', 'https://[fd00::1]:8443',
    'http://169.254.1.5:13337'])(
    'compares no address with %s', origin => {
      expect(checkFailure(facts({ origin, own: ['192.168.0.7'] })).cause).toBe('unknown')
    })

  it.each(['http://10.0.0.5:13337', 'http://172.20.1.5:13337', 'https://192.168.1.5'])(
    'compares the address of %s', origin => {
      expect(checkFailure(facts({ origin, own: ['192.168.0.7'] })).cause).toBe('other_network')
    })

  const publicHosts = ['https://93.184.216.34', 'https://100.63.0.1', 'https://100.128.0.1', 'https://172.32.0.1',
    'https://[2606:2800:220:1::1]', 'https://[3fff::1]:8443']
  const otherHosts = ['https://192.168.1.5', 'https://10.0.0.5', 'https://172.31.0.1', 'https://169.254.1.5',
    'https://100.64.0.1', 'https://100.127.0.1', 'http://127.0.0.1:13337', 'https://[::1]', 'https://[fd00::1]:8443',
    'https://[fe80::1]', 'https://game.example', 'https://localhost:13337']
  const ask = 'If your browser asks about your local network, allow it.'

  it.each(publicHosts)('does not blame the local network permission for %s', origin => {
    expect(checkFailure(facts({ origin, denied: true })).cause).toBe('unknown')
    expect(checkFailure(facts({ origin, undecided: true })).advice).not.toContain(ask)
  })

  it.each(otherHosts)('may blame the local network permission for %s', origin => {
    expect(checkFailure(facts({ origin, denied: true })).cause).toBe('denied')
    expect(checkFailure(facts({ origin, undecided: true })).advice[0]).toBe(ask)
  })

  it.each([
    ['same_network', ['192.168.1.20']], ['unknown', []],
  ] as const)('puts the browser\u2019s question first while undecided: %s', (cause, own) => {
    const decided = checkFailure(facts({ own: [...own] }))
    const failure = checkFailure(facts({ own: [...own], undecided: true }))
    expect(failure).toEqual({ ...decided, advice: [ask, ...decided.advice] })
    expect(decided.cause).toBe(cause)
    expect(decided.advice).not.toContain(ask)
    expect(reportText(failure, 'http://192.168.1.5:13337')).toContain(ask)
  })

  it('leaves the question out where the cause is elsewhere', () => {
    for (const changes of [{ own: ['192.168.0.7'] }, { blocked: true }, { denied: true }])
      expect(checkFailure(facts({ ...changes, undecided: true })).advice).not.toContain(ask)
  })

  it('mentions the app only where one is released', () => {
    expect(appNote('Mozilla/5.0 (Linux; Android 15; K) Chrome/140.0 Mobile Safari/537.36')).toMatch(/app for Android/)
    for (const userAgent of ['Mozilla/5.0 (iPhone; CPU iPhone OS 18_5 like Mac OS X) Safari/604.1',
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) Chrome/140.0', 'Mozilla/5.0 (X11; Linux x86_64) Firefox/143.0'])
      expect(appNote(userAgent)).toBeUndefined()
  })

  it('reports only what is shown', () => {
    const origin = 'http://192.168.1.5:13337'
    const elsewhere = checkFailure(facts({ own: ['10.8.0.2', '192.168.0.7'] }))
    expect(reportText(elsewhere, origin, 'A note.')).toBe([
      'Couch Client web', elsewhere.title, 'This device: 192.168.0.7', 'Game: 192.168.1.5, port 13337, HTTP.',
      ...elsewhere.advice, 'A note.', '',
    ].join('\n'))
    const near = checkFailure(facts({ own: ['192.168.1.20'] }))
    expect(reportText(near, origin)).not.toContain('192.168.1.20')
  })

  it('leaves a host name out of the report', () => {
    const origin = 'https://alex-laptop.example'
    const report = reportText(checkFailure(facts({ origin })), origin)
    expect(report).toContain('Game: a host name, port 443, HTTPS.')
    expect(report).not.toContain('alex')
  })
})
