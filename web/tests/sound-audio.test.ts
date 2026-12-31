// @vitest-environment node
import { afterEach, expect, it, vi } from 'vitest'
import { play } from '../src/audio'

// Run the staged track on the main thread so the clock covers transport and retries.
class Socket {
  static OPEN = 1
  static current: Socket
  readyState = 0
  onopen!: () => void
  send = vi.fn()
  close = vi.fn()
  constructor() { Socket.current = this }
}

async function start() {
  vi.useFakeTimers()
  vi.stubGlobal('location', new URL('https://client.example'))
  vi.stubGlobal('WebSocket', Socket)
  const context = {
    resume: async () => {},
    createGain: () => ({ context, numberOfInputs: 1, gain: {}, connect: (node: AudioNode) => node, disconnect() {} }),
    createConstantSource: () => ({ offset: {}, connect() {}, start() {}, stop() {}, disconnect() {} }),
  } as unknown as AudioContext
  const track = play({
    connection: { kind: 'websocket', url: 'wss://host.example/ws', resourceBase: 'https://host.example' },
    credential: 'ab'.repeat(32), viewToken: 'cd'.repeat(32), connectTimeoutMs: 5000, volume: 1,
  }, context, context.createGain(), new AbortController().signal)
  // Scenewire starts the initial connection in a microtask.
  await Promise.resolve()
  return track
}

afterEach(() => {
  vi.useRealTimers()
  vi.unstubAllGlobals()
})

it('aborts a stalled sound upgrade after five seconds on both connect and reconnect', async () => {
  const track = await start()
  try {
    for (let attempt = 0; attempt < 2; attempt++) {
      const socket = Socket.current
      vi.advanceTimersByTime(4999)
      expect(socket.close).not.toHaveBeenCalled()
      vi.advanceTimersByTime(1)
      expect(socket.close).toHaveBeenCalledWith(expect.any(Number), 'track-connect-timeout')
      if (!attempt) {
        vi.advanceTimersToNextTimer()
        expect(Socket.current).not.toBe(socket)
      }
    }
  } finally { track.close() }
})

it('allows ten seconds for track-ready after the socket opens', async () => {
  const track = await start()
  try {
    vi.advanceTimersByTime(4000)
    const socket = Socket.current
    socket.readyState = Socket.OPEN
    socket.onopen()
    expect(socket.send).toHaveBeenCalledOnce()
    vi.advanceTimersByTime(9999)
    expect(socket.close).not.toHaveBeenCalled()
    vi.advanceTimersByTime(1)
    expect(socket.close).toHaveBeenCalledWith(expect.any(Number), 'track-ready-timeout')
  } finally { track.close() }
})
