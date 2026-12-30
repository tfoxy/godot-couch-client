import { afterEach, beforeEach, expect, test, vi } from 'vitest'
import { ownAddresses, readOwnAddresses } from '../src/address/own-address'

class Connection {
  static made: Connection[] = []
  static candidates: string[] = []
  static ends = true
  onicecandidate: ((event: { candidate: { candidate: string } | null }) => void) | null = null
  closed = false
  constructor(readonly configuration: RTCConfiguration) { Connection.made.push(this) }
  createDataChannel() {}
  async createOffer() { return {} }
  async setLocalDescription() {
    for (const candidate of Connection.candidates) this.onicecandidate?.({ candidate: { candidate } })
    if (Connection.ends) this.onicecandidate?.({ candidate: null })
  }
  close() { this.closed = true }
}

const candidate = (address: string, type = 'host') =>
  `candidate:1 1 udp 2113937151 ${address} 50000 typ ${type} generation 0`

beforeEach(() => {
  Connection.made = []
  Connection.candidates = []
  Connection.ends = true
  vi.stubGlobal('RTCPeerConnection', Connection)
  window.dispatchEvent(new Event('offline'))
})
afterEach(() => {
  vi.useRealTimers()
  vi.unstubAllGlobals()
})

test('keeps each private IPv4 address once, from host candidates, with no server', async () => {
  Connection.candidates = [
    'a8b1c2d3-0000-4000-8000-000000000000.local', 'fd12:3456::1', '2001:db8::5', '203.0.113.4', '100.64.0.7',
    '169.254.3.4', '127.0.0.1', '172.15.0.1', '172.32.0.1', '10.8.0.2', '192.168.1.20', '192.168.1.20', '172.20.0.1',
  ].map(address => candidate(address))
  Connection.candidates.push(candidate('192.168.9.9', 'srflx'))
  readOwnAddresses()
  expect(await ownAddresses()).toEqual(['10.8.0.2', '192.168.1.20', '172.20.0.1'])
  expect(Connection.made.map(made => [made.configuration, made.closed])).toEqual([[{ iceServers: [] }, true]])
  // Read once: asking again makes no other connection.
  await ownAddresses()
  expect(Connection.made).toHaveLength(1)
})

test('has nothing from a browser that shows only an mDNS name', async () => {
  Connection.candidates = [candidate('a8b1c2d3-0000-4000-8000-000000000000.local')]
  readOwnAddresses()
  expect(await ownAddresses()).toEqual([])
})

test('has nothing before a reading, and forgets one when the network goes', async () => {
  expect(await ownAddresses()).toEqual([])
  expect(Connection.made).toHaveLength(0)
  Connection.candidates = [candidate('192.168.1.20')]
  readOwnAddresses()
  expect(await ownAddresses()).toEqual(['192.168.1.20'])
  window.dispatchEvent(new Event('offline'))
  expect(await ownAddresses()).toEqual([])
})

test('ends after 1 s with what it has, and closes the connection', async () => {
  vi.useFakeTimers()
  Connection.ends = false
  Connection.candidates = [candidate('192.168.1.20')]
  readOwnAddresses()
  let read: string[] | undefined
  void ownAddresses().then(addresses => { read = addresses })
  await vi.advanceTimersByTimeAsync(999)
  expect(read).toBeUndefined()
  expect(Connection.made[0].closed).toBe(false)
  await vi.advanceTimersByTimeAsync(1)
  expect(read).toEqual(['192.168.1.20'])
  expect(Connection.made[0].closed).toBe(true)
})

test('has nothing where the browser refuses a connection', async () => {
  vi.stubGlobal('RTCPeerConnection', undefined)
  readOwnAddresses()
  expect(await ownAddresses()).toEqual([])
})
