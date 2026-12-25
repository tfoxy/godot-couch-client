import type { Settings, SettingValue } from './core-api'

/** Values the host is still to receive, kept until the player has control of it. */
export class HeldSettings {
  private values: Record<string, SettingValue> = {}

  hold(values: Settings): void {
    Object.assign(this.values, values)
  }

  /** A value the player changes meanwhile replaces the held one. */
  change(values: Settings): void {
    for (const [key, value] of Object.entries(values))
      if (Object.hasOwn(this.values, key)) this.values[key] = value
  }

  /** What is held, once. Undefined when nothing is. */
  take(): Settings | undefined {
    const values = this.values
    this.values = {}
    return Object.keys(values).length ? values : undefined
  }
}
