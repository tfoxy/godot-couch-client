/** The sound of one seat in one attempt. The browser supplies the track and its lifetime. */

export type SoundState = 'on' | 'off' | 'unavailable'
export type SoundConnection =
  | { kind: 'webtransport'; url: string; certificateHashes: string[]; prefix: string }
  | { kind: 'websocket'; url: string; resourceBase: string }

export interface SoundTrackRequest {
  connection: SoundConnection
  credential: string
  viewToken: string
  connectTimeoutMs: number
  /** Gain from 0 to 1. */
  volume: number
}

export interface SoundTrack {
  close(): void
  setVolume(gain: number): void
  /** Settles when the track has stopped for good, including giving up on reconnect. */
  finished: Promise<unknown>
}

interface Options {
  offered: boolean
  playable: boolean
  unlocked: boolean
  wanted?: boolean
  volume?: number
  visible?: boolean
  ask(on: boolean): void
  open(request: SoundTrackRequest): SoundTrack
  changed(): void
}

const NOT_OFFERED = 'This host does not send sound.'
const OWN_SCREEN = "No sound here: this is the host's own screen."
const NOT_HERE = 'This version of the app cannot play sound on this connection.'
const UNAVAILABLE = 'The host cannot send sound now. Turn Sound off and on to try again.'
const LOST = 'The sound connection was lost. Turn Sound off and on to try again.'
const UNLOCK = 'Tap to start the sound'
const CONNECT_MS = 5000

export class SoundSession {
  private choice: boolean
  private percent: number
  private unlocked: boolean
  private visible: boolean
  private described = false
  private credential = ''
  private viewToken = ''
  private connection?: SoundConnection
  private host: SoundState = 'off'
  private unanswered: 'on' | 'off' | undefined
  // The newest wish to hear has yet to be asked of the host.
  private fresh: boolean
  private failure = ''
  private track?: SoundTrack
  private ended = false

  constructor(private readonly options: Options) {
    this.choice = options.wanted ?? false
    this.percent = options.volume ?? 100
    this.unlocked = options.unlocked
    this.visible = options.visible ?? true
    this.fresh = this.hears() && this.visible
  }

  get wanted(): boolean { return this.choice }
  get volume(): number { return this.percent }

  describe(descriptor: { token: string; audio?: { token: string } }): void {
    this.described = true
    this.credential = descriptor.audio?.token ?? ''
    this.viewToken = descriptor.token
    this.advance()
    this.options.changed()
  }

  /** The address of the sound follows the connection over which the picture opened. */
  connectionOpened(connection: SoundConnection): void {
    this.connection = connection
    this.advance()
    this.options.changed()
  }

  /** One page's AudioContext has started after a gesture. */
  unlock(): void {
    if (this.unlocked) return
    this.unlocked = true
    this.advance()
    this.options.changed()
  }

  /** Backgrounding is silence for the host, while the player's choice is kept. */
  setVisible(visible: boolean): void {
    if (this.visible === visible) return
    this.visible = visible
    this.wishChanged()
  }

  wish(on: boolean): void {
    if (this.choice === on) return
    this.choice = on
    this.wishChanged()
  }

  setVolume(percent: number): void {
    const silent = this.percent === 0
    this.percent = percent
    this.track?.setVolume(percent / 100)
    if (this.choice && silent !== (percent === 0)) this.wishChanged()
    else this.options.changed()
  }

  answer(state: SoundState): void {
    if (this.ended) return
    // Off is answered by off alone. This unavailable came unasked.
    if (this.unanswered === 'off' && state === 'unavailable') return
    if (state === 'unavailable' && !this.unanswered) this.fresh = false
    this.unanswered = undefined
    this.host = state
    if (state === 'on') this.failure = ''
    else {
      this.close()
      if (state === 'unavailable') this.failure = UNAVAILABLE
    }
    this.advance()
    this.options.changed()
  }

  /** An attempt closes its track before closing control. No late outcome can reopen it. */
  stop(): void {
    this.ended = true
    this.close()
  }

  reason(): string {
    if (!this.hears()) return ''
    if (!this.options.playable) return NOT_HERE
    if (!this.options.offered) return NOT_OFFERED
    if (!this.described) return ''
    if (!this.credential) return OWN_SCREEN
    return this.failure || (this.unlocked ? '' : UNLOCK)
  }

  private hears(): boolean {
    return this.choice && this.percent > 0
  }

  private wishChanged(): void {
    this.fresh = this.hears() && this.visible
    this.failure = ''
    if (!this.fresh) this.close()
    this.advance()
    this.options.changed()
  }

  private advance(): void {
    if (this.ended || !this.options.offered || !this.options.playable ||
        !this.credential || !this.connection || this.unanswered) return

    if (!this.hears() || !this.visible || !this.unlocked) {
      if (this.host === 'on') this.ask(false)
    } else if (this.host === 'on') {
      this.fresh = false
      if (!this.failure && !this.track) this.play(this.connection)
    } else if (this.fresh) {
      this.fresh = false
      this.failure = ''
      this.ask(true)
    }
  }

  private ask(on: boolean): void {
    this.unanswered = on ? 'on' : 'off'
    this.options.ask(on)
  }

  private play(connection: SoundConnection): void {
    try {
      const track = this.options.open({
        connection, credential: this.credential, viewToken: this.viewToken,
        connectTimeoutMs: CONNECT_MS, volume: this.percent / 100,
      })
      this.track = track
      const finished = () => {
        // Closing a track intentionally or replacing it makes its outcome old.
        if (this.track === track) this.giveUp()
      }
      void track.finished.then(finished, finished)
    } catch {
      this.giveUp()
    }
  }

  private giveUp(): void {
    this.close()
    this.failure = LOST
    this.ask(false)
    this.options.changed()
  }

  private close(): void {
    const track = this.track
    this.track = undefined
    track?.close()
  }
}
