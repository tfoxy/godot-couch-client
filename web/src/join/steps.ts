/** The rules of the list of join steps: which row runs, and how long each one has taken.
 * No drawing. The app's `shell/ui/join_steps.gd` follows the same rules, and both replay
 * `docs/vectors/session/join-steps.json`. */

export type Stage = 'seat' | 'starting' | 'joining' | 'picture'
export type StepId = 'reach' | 'players' | Stage
export interface Step {
  id: StepId
  state: 'done' | 'running' | 'waiting'
  /** Whole seconds in the row. A skipped and a waiting row have none. */
  seconds?: number
  /** A text in place of the row's own. */
  label?: string
}

/** The list before the player form stays away this long. */
export const revealMs = 500
/** After this long in one row the player is told that it can take longer. */
export const slowMs = 10_000

interface Row { id: StepId; label?: string; start?: number; end?: number }

export class JoinSteps {
  private rows: Row[]
  private current = 0
  private long = false
  private answered = false
  private unstaged = false
  private readonly started: number

  private constructor(ids: StepId[], private readonly reveal: number, private readonly now: () => number) {
    this.started = now()
    this.rows = ids.map(id => ({ id }))
    this.rows[0].start = this.started
  }

  /** Before the player form. Without a list of players there is no second row. */
  static connecting(players: boolean, now: () => number = () => performance.now()) {
    return new JoinSteps(players ? ['reach', 'players'] : ['reach'], revealMs, now)
  }

  /** After Join. */
  static joining(now: () => number = () => performance.now()) {
    return new JoinSteps(['seat', 'starting', 'joining', 'picture'], 0, now)
  }

  get shown() { return this.now() - this.started >= this.reveal }

  /** As of the last `list`: one reading of the clock gives the times and this, so the
   * long wait is never said while the row still shows less. */
  get slow() { return this.long }

  /** The browser asks the player for its permission while the first row runs. */
  permission(text?: string) {
    if (this.rows[0].id === 'reach') this.rows[0].label = text
  }

  /** The host's offer is there. */
  offered() {
    this.rows[0].label = undefined
    this.advance('players')
  }

  /** A `progress` record. A host whose first one names no stage has no middle rows. */
  progress(text: string, stage?: Stage) {
    if (!this.answered) {
      this.answered = true
      this.unstaged = !stage
      if (this.unstaged) {
        const running = this.rows[this.current].id
        this.rows = this.rows.filter(row => row.id !== 'starting' && row.id !== 'joining')
        this.current = Math.max(0, this.rows.findIndex(row => row.id === running))
      }
    }
    if (this.unstaged) this.rows[0].label = text
    if (stage) this.advance(stage)
  }

  /** The host's picture is on its way. */
  stream() { this.advance('picture') }

  private advance(id: StepId) {
    const next = this.rows.findIndex(row => row.id === id)
    if (next <= this.current) return
    const now = this.now()
    const left = this.rows[this.current]
    left.end = now
    this.long ||= now - left.start! >= slowMs
    this.current = next
    this.rows[next].start = now
  }

  list(): Step[] {
    const now = this.now()
    this.long ||= now - this.rows[this.current].start! >= slowMs
    return this.rows.map(({ id, label, start, end }, index) => {
      const state = index < this.current ? 'done' : index === this.current ? 'running' : 'waiting'
      const step: Step = { id, state }
      if (start !== undefined) step.seconds = Math.floor(((end ?? now) - start) / 1000)
      if (label !== undefined) step.label = label
      return step
    })
  }

  /** How long until a time on screen changes, or until the list appears. */
  get next() {
    const now = this.now()
    if (now - this.started < this.reveal) return this.started + this.reveal - now
    return 1000 - (now - this.rows[this.current].start!) % 1000
  }
}
