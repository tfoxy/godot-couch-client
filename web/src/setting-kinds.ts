import { localizeNumber, t } from './i18n'
// Who a setting reaches and which category holds it. This module is the only
// reader of a setting's scope and group.
import { groups, type Preset, type Setting, type SettingGroup, type Settings, type SettingValue } from './core-api'
import type { IconName } from './icons'

export interface Kind {
  name: string
  /** The row carries the kind's name, and a change to it is asked about. */
  marked: boolean
  /** The value is sent to the host, so a view-only session cannot change it. */
  toHost: boolean
  /** A preset takes the widest kind among the settings it names. */
  width: number
}

export const kinds = {
  device: { name: t('common.device'), marked: false, toHost: false, width: 0 },
  seat: { name: t('settings.this_seat'), marked: false, toHost: true, width: 1 },
  allSeats: { name: t('settings.all_seats'), marked: true, toHost: true, width: 2 },
} as const satisfies Record<string, Kind>

const scopeKinds: Record<NonNullable<Setting['scope']>, Kind> = {
  device: kinds.device, seat: kinds.seat, host: kinds.allSeats,
}

export const groupInfo: Record<SettingGroup, { name: string; icon: IconName }> = {
  performance: { name: t('settings.performance'), icon: 'performance' },
  display: { name: t('settings.display'), icon: 'display' },
  readability: { name: t('settings.readability'), icon: 'readability' },
  controls: { name: t('settings.controls'), icon: 'controls' },
  sound: { name: t('settings.sound'), icon: 'sound' },
  advanced: { name: t('settings.advanced'), icon: 'advanced' },
}

type Classification = Pick<Setting, 'scope' | 'group'>
const seatSettings = new WeakSet<Classification>()

/**
 * The built-in live view has a setting for this seat alone. The core takes the
 * seat scope only from a session profile, so that definition says host and the
 * setting is named here.
 */
export function forThisSeat(setting: Setting): Setting {
  seatSettings.add(setting)
  return setting
}

/** Undefined for a scope or group this client does not know: such a setting is not shown and not sent. */
export function settingKind(setting: Classification): Kind | undefined {
  if (!settingGroup(setting)) return undefined
  if (seatSettings.has(setting)) return kinds.seat
  const scope = setting.scope ?? 'device'
  return Object.hasOwn(scopeKinds, scope) ? scopeKinds[scope] : undefined
}

/** Undefined for a group this client does not know: such a setting is not shown. */
export function settingGroup(setting: Classification): SettingGroup | undefined {
  const group = setting.group ?? 'performance'
  return groups.includes(group) ? group : undefined
}

/** A choice about this player alone, which this device keeps. A host setting belongs to the host. */
export function playersOwn(setting: Setting): boolean {
  const kind = settingKind(setting)
  return kind === kinds.device || kind === kinds.seat
}

export function sentToHost(setting: Classification): boolean {
  return settingKind(setting)?.toHost === true
}

function supported(setting: Setting): boolean {
  return !setting.platforms || setting.platforms.includes('web')
}

type Range = Extract<Setting, { type: 'range' }>

// The tick arithmetic is the core's, so that a range wider than a number can
// hold still has finite ticks and values.
const STEP_TOLERANCE = 1e-9
/** The core accepts no range of more steps. */
const MAX_STEPS = 1000

function ticks({ min, step }: Range, value: number): number {
  const offset = value - min
  return Number.isFinite(offset) ? offset / step : value / step - min / step
}

export function lastTick(range: Range): number {
  const span = ticks(range, range.max)
  return Math.abs(span - Math.round(span)) <= STEP_TOLERANCE ? Math.round(span) : Math.floor(span)
}

/** The selectable tick nearest to a value. */
export function tickOf(range: Range, value: number): number {
  return Math.min(Math.max(Math.round(ticks(range, value)), 0), lastTick(range))
}

export function tickValue({ min, max, step }: Range, tick: number): number {
  const offset = tick * step
  const sum = Number.isFinite(offset) ? min + offset : (tick + min / step) * step
  const exact = Math.min(Math.max(sum, min), max)
  if (exact === min || exact === max) return exact
  // Drop the binary noise of the sum, but never move the value off its tick or
  // out of bounds, which the core checks first.
  const short = Number(exact.toPrecision(15))
  return short >= min && short <= max && Math.abs(short - exact) <= step * STEP_TOLERANCE ? short : exact
}

const MAX_DECIMALS = 17
const written = new WeakMap<Range, number>()

function fixed(value: number, decimals: number): string {
  if (decimals > MAX_DECIMALS) return String(value)
  const text = value.toFixed(decimals)
  // Rounding can leave the sign on nothing.
  return Number(text) === 0 ? text.replace('-', '') : text
}

/** The fewest decimals that write every tick to within a thousandth of a step: 0.25 is never 0.3. */
function decimalsOf(range: Range): number {
  let decimals = written.get(range)
  if (decimals !== undefined) return decimals
  const last = Math.min(lastTick(range), MAX_STEPS)
  const exact = (tick: number, places: number) => {
    const value = tickValue(range, tick)
    return Math.abs(Number(fixed(value, places)) - value) <= range.step / 1000
  }
  for (decimals = 0; decimals <= MAX_DECIMALS; decimals++) {
    let tick = 0
    while (tick <= last && exact(tick, decimals)) tick++
    if (tick > last) break
  }
  written.set(range, decimals)
  return decimals
}

/** A range's number as the panel writes it, by the native client's rule. */
export function rangeText(range: Range, value: number): string {
  return localizeNumber(fixed(tickValue(range, tickOf(range, value)), decimalsOf(range)))
}

/** Range values are equal when they are the same selectable tick, as in the core. */
export function sameValue(setting: Setting, left: SettingValue | undefined, right: SettingValue | undefined): boolean {
  if (setting.type !== 'range' || typeof left !== 'number' || typeof right !== 'number') return left === right
  return tickOf(setting, left) === tickOf(setting, right)
}

/** The settings a patch or preset names that this platform supports. */
export function namedSettings(settings: readonly Setting[], values: Settings): Setting[] {
  return settings.filter(setting => supported(setting) && Object.hasOwn(values, setting.key))
}

/** Undefined when the preset names nothing for this platform, or names a setting of unknown scope. */
export function presetKind(preset: Preset, settings: readonly Setting[]): Kind | undefined {
  let widest: Kind | undefined
  for (const setting of namedSettings(settings, preset.values)) {
    const kind = settingKind(setting)
    if (!kind) return undefined
    if (!widest || kind.width > widest.width) widest = kind
  }
  return widest
}

export function changesHost(settings: readonly Setting[], current: Settings, patch: Settings): boolean {
  return namedSettings(settings, patch).some(setting =>
    sentToHost(setting) && !sameValue(setting, current[setting.key], patch[setting.key]))
}

export interface SettingChange {
  setting: Setting
  from: SettingValue | undefined
  to: SettingValue
}

/** The changes in a patch that must be asked about. */
export function markedChanges(settings: readonly Setting[], current: Settings, patch: Settings): SettingChange[] {
  return namedSettings(settings, patch)
    .filter(setting => settingKind(setting)?.marked && !sameValue(setting, current[setting.key], patch[setting.key]))
    .map(setting => ({ setting, from: current[setting.key], to: patch[setting.key]! }))
}

export function sameChanges(left: readonly SettingChange[], right: readonly SettingChange[]): boolean {
  return left.length === right.length && left.every(({ setting, from, to }, index) => {
    const other = right[index]!
    return other.setting.key === setting.key && sameValue(setting, from, other.from) && sameValue(setting, to, other.to)
  })
}
