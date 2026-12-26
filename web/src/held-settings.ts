import type { Settings, SettingValue } from './core-api'

/**
 * Values the host is still to receive, kept until the player has control of it,
 * and which of the player's changes in the panel the host has yet to answer.
 */
export class HeldSettings {
  private values: Record<string, SettingValue> = {}
  private readonly changed = new Set<string>()
  // The keys of each settings event, oldest first.
  private unanswered: string[][] = []

  hold(values: Settings): void {
    Object.assign(this.values, values)
  }

  /** The player's change in the panel. A value the player changes meanwhile replaces the held one. */
  change(values: Settings): void {
    for (const [key, value] of Object.entries(values)) {
      this.changed.add(key)
      if (Object.hasOwn(this.values, key)) this.values[key] = value
    }
  }

  /** What is held, once. Undefined when nothing is. */
  take(): Settings | undefined {
    const values = this.values
    this.values = {}
    return Object.keys(values).length ? values : undefined
  }

  /** A settings event left with these values. */
  sent(values: Settings): void {
    this.unanswered.push(Object.keys(values))
  }

  /**
   * A record of the host. It answers the oldest event of which it carries every
   * key and calls none chosen, unless it tells everything unasked. Returns the chosen keys that count: the player's
   * change in the panel is newer than one that has yet to reach the host.
   */
  record(values: Settings, chosen?: readonly string[], everything = false): string[] | undefined {
    const counted = chosen?.filter(key => !this.onItsWay(key))
    if (everything) return counted
    const answered = this.unanswered.findIndex(event =>
      event.every(key => Object.hasOwn(values, key) && !chosen?.includes(key)))
    if (answered >= 0) this.unanswered.splice(answered, 1)
    return counted
  }

  /** The player chose these in the picture: what was held for them gives way. */
  drop(keys: readonly string[]): void {
    for (const key of keys) delete this.values[key]
  }

  /** Access is lost: the host answers nothing it was sent. */
  lost(): void {
    this.unanswered = []
  }

  private onItsWay(key: string): boolean {
    return this.changed.has(key) &&
      (Object.hasOwn(this.values, key) || this.unanswered.some(event => event.includes(key)))
  }
}
