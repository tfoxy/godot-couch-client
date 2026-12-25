// What the player chose, kept on this device for each game, so that it reaches
// any host of that game. Stored values are the player's wishes at the next join:
// only choices go in, never what a host reports.
import type { Settings, SettingValue } from './core-api'

const key = 'couch-client.choices'
const gameLimit = 20
const valueLimit = 64

// The values are pairs in the order of first storing. An object would lose it:
// it lists keys of digits only before all others.
interface Entry { game: string; values: [string, SettingValue][] }

// The core takes only well-formed text: an unpaired surrogate would cost the
// player the profile.
function isText(value: unknown): value is string {
  return typeof value === 'string' && !/\p{Surrogate}/u.test(value)
}

function isValue(value: unknown): value is SettingValue {
  return typeof value === 'boolean' || isText(value) || Number.isFinite(value)
}

function isPair(pair: unknown): pair is [string, SettingValue] {
  return Array.isArray(pair) && pair.length === 2 && isText(pair[0]) && isValue(pair[1])
}

function distinct(names: string[]): boolean {
  return new Set(names).size === names.length
}

function isEntry(entry: unknown): entry is Entry {
  const { game, values } = (entry ?? {}) as Partial<Entry>
  return isText(game) && Array.isArray(values) && values.length <= valueLimit && values.every(isPair)
    && distinct(values.map(([name]) => name))
}

function isStore(data: unknown): data is Entry[] {
  return Array.isArray(data) && data.length <= gameLimit && data.every(isEntry)
    && distinct(data.map(entry => entry.game))
}

/** The games, the most recently changed first. Unreadable or foreign content is nothing stored. */
function read(): Entry[] {
  try {
    const data: unknown = JSON.parse(localStorage.getItem(key) ?? '[]')
    return isStore(data) ? data : []
  } catch {
    return []
  }
}

export function loadChoices(game: string): Settings | null {
  const values = read().find(entry => entry.game === game)?.values
  return values ? Object.fromEntries(values) : null
}

/**
 * Merges new choices into the game's entry. `known` are the keys of the
 * profile: when the entry is full, other keys go first, the longest stored first.
 */
export function rememberChoices(game: string, chosen: Settings, known: ReadonlySet<string>): void {
  const entries = read()
  // A key keeps its place when its value changes, so the order is by first storing.
  const values = new Map(entries.find(entry => entry.game === game)?.values)
  for (const [name, value] of Object.entries(chosen)) values.set(name, value)
  for (const name of values.keys()) {
    if (values.size <= valueLimit) break
    if (!known.has(name)) values.delete(name)
  }
  const next = [{ game, values: [...values] }, ...entries.filter(entry => entry.game !== game)]
  try {
    localStorage.setItem(key, JSON.stringify(next.slice(0, gameLimit)))
  } catch {
    // The change still acts. It is only not kept.
  }
}
