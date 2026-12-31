// @vitest-environment node
import { describe, expect, it, vi } from 'vitest'
import { SoundSession, type SoundConnection, type SoundTrackRequest } from '../src/sound'
import type { Descriptor } from '../src/session-host'

const base = '/render-stream/' + '01'.repeat(16)
const descriptor: Descriptor = {
  protocol: 24, presentation: [1280, 720], url: base + '/ws', resourceBase: base,
  token: 'cd'.repeat(32), audio: { token: 'ef'.repeat(32) },
}
const connections: SoundConnection[] = [
  { kind: 'webtransport', url: 'https://192.168.1.5:13337/render-stream?protocol=render-stream-audio.1',
    certificateHashes: ['ab'.repeat(32), '01'.repeat(32)], prefix: '01'.repeat(16) },
  { kind: 'websocket', url: 'ws://192.168.1.5:13337' + base + '/ws', resourceBase: 'http://192.168.1.5:13337' + base },
  { kind: 'websocket', url: 'wss://host.example' + base + '/ws', resourceBase: 'https://host.example' + base },
]

function fixture(options: { offered?: boolean; playable?: boolean; wanted?: boolean; volume?: number; unlocked?: boolean; visible?: boolean } = {}) {
  const records: boolean[] = []
  const order: string[] = []
  const tracks: ReturnType<typeof track>[] = []
  function track(request: SoundTrackRequest) {
    let finish!: () => void
    const finished = new Promise<void>(resolve => { finish = resolve })
    return {
      request, finished, finish,
      close: vi.fn(() => { order.push('close'); finish() }),
      setVolume: vi.fn(),
    }
  }
  const open = vi.fn((request: SoundTrackRequest) => {
    const playing = track(request)
    tracks.push(playing)
    return playing
  })
  const changed = vi.fn()
  const sound = new SoundSession({
    offered: true, playable: true, unlocked: true, ...options,
    ask(on) { records.push(on); order.push('ask ' + on) },
    open, changed,
  })
  return { sound, records, order, tracks, open, changed }
}

describe('sound in one attempt', () => {
  it('starts off, sends nothing, and does not open a track', () => {
    const { sound, records, open } = fixture()
    sound.describe(descriptor)
    sound.connectionOpened(connections[0])
    expect(sound.wanted).toBe(false)
    expect(sound.volume).toBe(100)
    expect(sound.reason()).toBe('')
    expect(records).toEqual([])
    expect(open).not.toHaveBeenCalled()
  })

  it.each(connections)('on waits for both the descriptor and the picture connection ($kind $url)', connection => {
    const { sound, records, tracks, order, open } = fixture()
    sound.wish(true)
    expect(records).toEqual([])
    sound.describe(descriptor)
    sound.wish(false)
    sound.wish(true)
    expect(records).toEqual([])
    sound.connectionOpened(connection)
    expect(records).toEqual([true])
    expect(open).not.toHaveBeenCalled()

    sound.answer('on')
    expect(tracks[0].request).toEqual({
      connection, credential: descriptor.audio!.token, viewToken: descriptor.token,
      connectTimeoutMs: 5000, volume: 1,
    })
    expect(sound.reason()).toBe('')
    order.length = 0
    sound.wish(false)
    expect(order).toEqual(['close', 'ask false'])
    sound.answer('off')
    sound.wish(true)
    sound.answer('on')
    expect(tracks).toHaveLength(2)
    expect(tracks[0].close).toHaveBeenCalledOnce()
    expect(records).toEqual([true, false, true])
  })

  it.each([
    [false, true, descriptor, 'This host does not send sound.'],
    [true, true, { ...descriptor, audio: undefined }, "No sound here: this is the host's own screen."],
    [true, false, descriptor, 'This version of the app cannot play sound on this connection.'],
    [false, false, { token: descriptor.token }, 'This version of the app cannot play sound on this connection.'],
  ] as const)('explains why it cannot play and retries no impossible track', (offered, playable, description, reason) => {
    const { sound, records, open } = fixture({ offered, playable })
    sound.describe(description)
    sound.connectionOpened(connections[1])
    expect(sound.reason()).toBe('')
    for (const on of [true, false, true]) {
      sound.wish(on)
      expect(sound.reason()).toBe(on ? reason : '')
    }
    sound.setVolume(0)
    expect(sound.reason()).toBe('')
    sound.setVolume(100)
    expect(sound.reason()).toBe(reason)
    expect(records).toEqual([])
    expect(open).not.toHaveBeenCalled()
  })

  it('asks once the descriptor arrives if the picture connection was already set', () => {
    const { sound, records, open } = fixture({ wanted: true })
    sound.connectionOpened(connections[1])
    expect(records).toEqual([])
    sound.describe(descriptor)
    expect(records).toEqual([true])
    expect(open).not.toHaveBeenCalled()
  })

  it('does not claim the host owns the screen before the descriptor arrives', () => {
    const { sound } = fixture({ wanted: true })
    expect(sound.reason()).toBe('')
    sound.describe({ token: descriptor.token })
    expect(sound.reason()).toBe("No sound here: this is the host's own screen.")
  })

  it.each(connections)('keeps one unanswered record and only the newest wish ($kind $url)', connection => {
    const { sound, records, tracks } = fixture()
    sound.describe(descriptor)
    sound.connectionOpened(connection)
    sound.wish(true)
    for (const on of [false, true, false]) sound.wish(on)
    expect(records).toEqual([true])
    sound.answer('on')
    expect(records).toEqual([true, false])
    expect(tracks).toHaveLength(0)
    for (const on of [true, false, true]) sound.wish(on)
    expect(records).toEqual([true, false])
    sound.answer('off')
    expect(records).toEqual([true, false, true])
    sound.answer('on')
    expect(tracks).toHaveLength(1)
    for (const on of [false, true, false]) sound.wish(on)
    sound.answer('off')
    expect(records).toEqual([true, false, true, false])
    expect(tracks[0].close).toHaveBeenCalledOnce()
    sound.wish(true)
    sound.wish(false)
    sound.wish(true)
    sound.answer('unavailable')
    expect(records).toEqual([true, false, true, false, true, true])
    sound.answer('unavailable')
    expect(records).toEqual([true, false, true, false, true, true])
  })

  it('handles unavailable unasked, including while off is unanswered', () => {
    const { sound, records, tracks } = fixture({ wanted: true })
    sound.describe(descriptor)
    sound.connectionOpened(connections[0])
    sound.answer('on')
    sound.answer('unavailable')
    expect(tracks[0].close).toHaveBeenCalledOnce()
    expect(sound.reason()).toBe('The host cannot send sound now. Turn Sound off and on to try again.')
    expect(records).toEqual([true])
    sound.wish(false)
    expect(sound.reason()).toBe('')
    sound.wish(true)
    expect(records).toEqual([true, true])
    expect(sound.reason()).toBe('')
    sound.answer('on')
    sound.wish(false)
    sound.answer('unavailable')
    sound.wish(true)
    expect(records).toEqual([true, true, false])
    expect(tracks).toHaveLength(2)
    sound.answer('off')
    expect(records).toEqual([true, true, false, true])
    sound.answer('on')
    expect(tracks).toHaveLength(3)
    expect(sound.reason()).toBe('')
  })

  it('does not ask over unavailable sent before the connection opened', () => {
    const { sound, records, open } = fixture({ wanted: true })
    sound.describe(descriptor)
    sound.answer('unavailable')
    sound.connectionOpened(connections[0])
    expect(records).toEqual([])
    expect(open).not.toHaveBeenCalled()
    expect(sound.reason()).toBe('The host cannot send sound now. Turn Sound off and on to try again.')
    sound.wish(false)
    sound.wish(true)
    expect(records).toEqual([true])
  })

  it.each(connections)('closes a track that gave up, keeps the wish, and retries only on a new wish ($kind $url)', async connection => {
    const { sound, records, tracks, order } = fixture({ wanted: true })
    sound.describe(descriptor)
    sound.connectionOpened(connection)
    sound.answer('on')
    order.length = 0
    tracks[0].finish()
    await tracks[0].finished
    expect(order).toEqual(['close', 'ask false'])
    expect(sound.wanted).toBe(true)
    expect(sound.reason()).toBe('The sound connection was lost. Turn Sound off and on to try again.')
    sound.answer('off')
    expect(records).toEqual([true, false])
    sound.wish(false)
    sound.wish(true)
    sound.answer('on')
    expect(records).toEqual([true, false, true])
    expect(tracks).toHaveLength(2)
    expect(sound.reason()).toBe('')
  })

  it('reports a refused track open without throwing or trying another connection', () => {
    const { sound, records, open } = fixture({ wanted: true })
    open.mockImplementationOnce(() => { throw new Error('refused') })
    sound.describe(descriptor)
    sound.connectionOpened(connections[0])
    expect(() => sound.answer('on')).not.toThrow()
    expect(records).toEqual([true, false])
    expect(sound.reason()).toBe('The sound connection was lost. Turn Sound off and on to try again.')
    sound.answer('off')
    expect(open).toHaveBeenCalledOnce()
  })

  it('closes before control leaves, ignores late answers and completions, and keeps the choice', async () => {
    const { sound, records, tracks, order } = fixture({ wanted: true, volume: 45 })
    sound.describe(descriptor)
    sound.connectionOpened(connections[0])
    sound.answer('on')
    order.length = 0
    sound.stop()
    order.push('control closed')
    await tracks[0].finished
    sound.answer('on')
    sound.wish(false)
    sound.wish(true)
    sound.connectionOpened(connections[1])
    sound.stop()
    expect(order).toEqual(['close', 'control closed'])
    expect(records).toEqual([true])
    expect(tracks).toHaveLength(1)
    expect(sound.wanted).toBe(true)
    expect(sound.volume).toBe(45)

    const next = fixture({ wanted: sound.wanted, volume: sound.volume })
    next.sound.describe(descriptor)
    next.sound.connectionOpened(connections[1])
    expect(next.records).toEqual([true])
    next.sound.answer('on')
    expect(next.tracks[0].request.volume).toBe(0.45)
  })

  it('changes gain above zero without records or another track', () => {
    const { sound, records, tracks } = fixture({ wanted: true })
    sound.describe(descriptor)
    sound.connectionOpened(connections[0])
    sound.answer('on')
    sound.setVolume(50)
    sound.setVolume(5)
    expect(tracks[0].setVolume.mock.calls).toEqual([[0.5], [0.05]])
    expect(sound.volume).toBe(5)
    expect(records).toEqual([true])
    expect(tracks).toHaveLength(1)
  })

  it.each(connections)('zero volume works like off for the host, and preserves the choice ($kind $url)', async connection => {
    const { sound, records, tracks, order } = fixture({ wanted: true })
    sound.describe(descriptor)
    sound.connectionOpened(connection)
    sound.answer('on')
    order.length = 0
    sound.setVolume(0)
    expect(order).toEqual(['close', 'ask false'])
    expect(sound.wanted).toBe(true)
    expect(sound.volume).toBe(0)
    expect(sound.reason()).toBe('')
    sound.answer('off')
    sound.setVolume(50)
    sound.answer('on')
    await tracks[0].finished
    expect(tracks[1].request.volume).toBe(0.5)
    expect(records).toEqual([true, false, true])
    for (const volume of [0, 80, 0]) sound.setVolume(volume)
    sound.answer('off')
    expect(records).toEqual([true, false, true, false])
    sound.setVolume(60)
    for (const volume of [0, 70, 0]) sound.setVolume(volume)
    expect(records).toEqual([true, false, true, false, true])
    sound.answer('on')
    expect(tracks).toHaveLength(2)
    expect(records).toEqual([true, false, true, false, true, false])
    for (const volume of [40, 0, 30]) sound.setVolume(volume)
    sound.answer('off')
    sound.answer('on')
    expect(records).toEqual([true, false, true, false, true, false, true])
    expect(tracks[2].request.volume).toBe(0.3)
    sound.setVolume(0)
    sound.answer('off')
    const before = [...records]
    sound.wish(false)
    sound.wish(true)
    expect(records).toEqual(before)
    expect(sound.reason()).toBe('')
  })

  it.each([true, false])('starts at zero with no sound or reason (seat audio: %s)', audio => {
    const { sound, records, open } = fixture({ wanted: true, volume: 0 })
    sound.describe(audio ? descriptor : { token: descriptor.token })
    sound.connectionOpened(connections[1])
    expect(records).toEqual([])
    expect(open).not.toHaveBeenCalled()
    expect(sound.reason()).toBe('')
    sound.setVolume(35)
    expect(records).toEqual(audio ? [true] : [])
    if (audio) {
      sound.answer('on')
      expect(open).toHaveBeenCalledWith(expect.objectContaining({ volume: 0.35 }))
    } else expect(sound.reason()).toBe("No sound here: this is the host's own screen.")
  })

  it('raising volume from zero retries unavailable or lost sound', async () => {
    const { sound, records, tracks } = fixture({ wanted: true })
    sound.describe(descriptor)
    sound.connectionOpened(connections[0])
    sound.answer('unavailable')
    sound.setVolume(0)
    expect(sound.reason()).toBe('')
    expect(records).toEqual([true])
    sound.setVolume(50)
    expect(sound.reason()).toBe('')
    sound.answer('on')
    tracks[0].finish()
    await tracks[0].finished
    sound.answer('off')
    expect(sound.reason()).toBe('The sound connection was lost. Turn Sound off and on to try again.')
    sound.setVolume(0)
    expect(sound.reason()).toBe('')
    sound.setVolume(50)
    sound.answer('on')
    expect(records).toEqual([true, true, false, true])
    expect(tracks[1].request.volume).toBe(0.5)
    expect(sound.reason()).toBe('')
  })

  it('unasked unavailable at zero does not block a later wish', () => {
    const { sound, records } = fixture({ wanted: true, volume: 0 })
    sound.describe(descriptor)
    sound.connectionOpened(connections[0])
    sound.answer('unavailable')
    expect(sound.reason()).toBe('')
    sound.setVolume(100)
    expect(records).toEqual([true])
  })

  it('waits for the gesture after automatic join and only asks once unlocked', () => {
    const { sound, records, open, changed } = fixture({ wanted: true, unlocked: false })
    sound.describe(descriptor)
    sound.connectionOpened(connections[1])
    expect(sound.reason()).toBe('Tap to start the sound')
    expect(records).toEqual([])
    expect(open).not.toHaveBeenCalled()
    changed.mockClear()
    sound.unlock()
    sound.unlock()
    expect(changed).toHaveBeenCalledOnce()
    expect(sound.reason()).toBe('')
    expect(records).toEqual([true])
    sound.answer('on')
    expect(open).toHaveBeenCalledOnce()
  })

  it('closes when hidden, answers the newest wish on return, and does not open twice', async () => {
    const { sound, tracks, records, order } = fixture({ wanted: true })
    sound.describe(descriptor)
    sound.connectionOpened(connections[1])
    sound.answer('on')
    order.length = 0
    sound.setVisible(false)
    expect(order).toEqual(['close', 'ask false'])
    expect(sound.wanted).toBe(true)
    sound.setVisible(true)
    expect(records).toEqual([true, false])
    sound.answer('off')
    expect(records).toEqual([true, false, true])
    sound.answer('on')
    await tracks[0].finished
    expect(tracks).toHaveLength(2)
    expect(tracks[1].close).not.toHaveBeenCalled()
    sound.setVisible(true)
    expect(records).toEqual([true, false, true])
  })

  it('does not ask until visible after a join while hidden', () => {
    const { sound, records, open } = fixture({ wanted: true, visible: false })
    sound.describe(descriptor)
    sound.connectionOpened(connections[1])
    expect(records).toEqual([])
    sound.setVisible(true)
    expect(records).toEqual([true])
    sound.answer('on')
    expect(open).toHaveBeenCalledOnce()
  })

  it('does not open a track hidden during the first unanswered on', () => {
    const { sound, records, open } = fixture({ wanted: true })
    sound.describe(descriptor)
    sound.connectionOpened(connections[1])
    sound.setVisible(false)
    sound.answer('on')
    expect(open).not.toHaveBeenCalled()
    expect(records).toEqual([true, false])
    sound.answer('off')
    sound.setVisible(true)
    expect(records).toEqual([true, false, true])
  })
})
