// @vitest-environment node
import { describe, expect, it } from 'vitest'
import links from '../../docs/vectors/session/links.json'
import scans from '../../docs/vectors/session/scan-links.json'
import { scannedAddress, type ScannedAddress } from '../src/address/scanned-address'

interface Scan {
  input?: string
  parts?: (string | (string | number)[])[]
  result: { origin?: string; resolve?: string; port?: number } | null
}

const cases = (scans.cases as Scan[]).map(({ input, parts, result }) => ({
  text: input ?? parts!.map(part => typeof part === 'string' ? part : String(part[0]).repeat(Number(part[1]))).join(''),
  // A page cannot resolve the name that the native client would.
  expected: (result && ('resolve' in result ? { unsupported: 'local-name' } : result)) as ScannedAddress | null,
}))

describe('scanned join link', () => {
  it('runs every shared vector', () => expect(cases.length).toBeGreaterThan(100))

  it.each(cases)('reads $text', ({ text, expected }) => {
    expect(scannedAddress(text)).toEqual(expected)
  })

  it.each(links.cases)('agrees with the address box on $input', ({ input, origin }) => {
    const scanned = scannedAddress(input)
    // Only a scan reads a site link.
    if (input.includes('?h=')) return expect(scanned).toEqual({ origin: 'http://192.168.1.5:13337' })
    if (origin === null) return expect(scanned).toBeNull()
    expect(scanned && 'origin' in scanned && new URL(scanned.origin).origin).toBe(origin)
  })

  // Text that only a page's strings can hold.
  it.each(['http://192.168.1.5\u0000', 'http://192.168.1.5/\ud800', 'https://name\udc00.example/'])(
    'refuses %j', text => expect(scannedAddress(text)).toBeNull())
})
