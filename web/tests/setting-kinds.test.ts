import { describe, expect, it } from 'vitest'
import type { Preset, Setting } from '../src/core-api'
import { shownSections } from '../src/panel-pages'
import {
  changesHost, groupInfo, kinds, lastTick, markedChanges, presetKind, rangeText, sameValue, sentToHost, settingGroup, settingKind,
  tickOf, tickValue,
} from '../src/setting-kinds'

const bool = (key: string, extra: Partial<Setting> = {}) =>
  ({ key, label: key, type: 'bool', default: false, ...extra }) as Setting
const scale: Setting = { key: 'scale', label: 'Scale', type: 'range', default: 1, min: 0.5, max: 1, step: 0.1, scope: 'host' }
const local = bool('local')
const device = bool('device', { scope: 'device' })
const host = bool('host', { scope: 'host' })
const nativeHost = bool('native_host', { scope: 'host', platforms: ['native'] })
// A later contract may add values that this client does not know.
const otherScope = bool('other_scope', { scope: 'room' as never })
const otherGroup = bool('other_group', { group: 'network' as never })
const settings = [local, device, host, nativeHost, scale, otherScope]
const preset = (values: Preset['values']): Preset => ({ id: 'p', label: 'P', values })

describe('setting kinds', () => {
  it('names, marks and sends each kind', () => {
    const seat = bool('seat', { scope: 'seat', group: 'readability' })
    expect(settingKind(seat)).toBe(kinds.seat)
    expect(sentToHost(seat)).toBe(true)
    expect(changesHost([seat], { seat: false }, { seat: true })).toBe(true)
    expect(markedChanges([seat, host], { seat: false, host: false }, { seat: true, host: true }).map(c => c.setting.key))
      .toEqual(['host'])
    expect(presetKind(preset({ local: true, seat: true }), [local, seat])).toBe(kinds.seat)
    expect(presetKind(preset({ seat: true, host: true }), [seat, host])).toBe(kinds.allSeats)
    expect(groupInfo.readability).toEqual({ name: 'Readability', icon: 'readability' })
    expect(shownSections([seat, bool('wide', { group: 'display' }), bool('pad', { group: 'controls' })],
      ['seat', 'wide', 'pad'], []).map(section => section.group)).toEqual(['display', 'readability', 'controls'])
    expect(settingKind(local)).toBe(kinds.device)
    expect(settingKind(device)).toBe(kinds.device)
    expect(settingKind(host)).toBe(kinds.allSeats)
    expect(Object.values(kinds).map(({ name, marked, toHost }) => [name, marked, toHost])).toEqual([
      ['This device', false, false], ['This seat', false, true], ['All seats', true, true],
    ])
    expect([local, device, host].map(sentToHost)).toEqual([false, false, true])
  })

  it('neither shows nor sends an unknown scope or group', () => {
    expect(settingKind(otherScope)).toBeUndefined()
    expect(sentToHost(otherScope)).toBe(false)
    expect(settingGroup(otherGroup)).toBeUndefined()
    expect(settingGroup(local)).toBe('performance')
    const shown = shownSections([local, otherScope, otherGroup], ['local', 'other_scope', 'other_group'], [])
    expect(shown.map(section => [section.group, section.settings.map(setting => setting.key)]))
      .toEqual([['performance', ['local']]])
    expect(presetKind(preset({ local: true, other_scope: true }), settings)).toBeUndefined()
  })

  it('gives an unknown group no kind, whatever its scope', () => {
    for (const scope of [undefined, 'host'] as const) {
      const odd = bool('odd', { group: 'network' as never, ...scope ? { scope } : {} })
      expect(settingKind(odd), String(scope)).toBeUndefined()
      expect(sentToHost(odd)).toBe(false)
      expect(shownSections([odd], ['odd'], [])).toEqual([])
      expect(presetKind(preset({ local: true, odd: true }), [local, odd])).toBeUndefined()
      expect(changesHost([odd], { odd: false }, { odd: true })).toBe(false)
    }
  })

  it('counts and writes the ticks of a range wider than a number can hold', () => {
    const wide = { ...scale, min: -1e308, max: 1e308, step: 1e308 } as typeof scale & { type: 'range' }
    // Asked first: a count that is not finite would leave the formatter looping for ever.
    expect(lastTick(wide)).toBe(2)
    expect([0, 1, 2].map(tick => tickValue(wide, tick))).toEqual([-1e308, 0, 1e308])
    expect([-1e308, 0, 1e308].map(value => tickOf(wide, value))).toEqual([0, 1, 2])
    expect([-1e308, 0, 1e308].map(value => rangeText(wide, value))).toEqual(['-1e+308', '0', '1e+308'])
  })

  it('writes a range with the fewest decimals that read as its real values', () => {
    const range = (min: number, max: number, step: number) => ({ ...scale, min, max, step }) as typeof scale & { type: 'range' }
    expect(rangeText(range(0.5, 1, 0.1), 0.5 + 0.1 + 0.1 + 0.1)).toBe('0.8')
    expect(rangeText(range(0.5, 1, 0.1), 1)).toBe('1.0')
    expect(rangeText(range(0, 100, 5), 45)).toBe('45')
    expect(rangeText(range(0, 2, 0.5), 1)).toBe('1.0')
    expect([0, 0.25, 0.5, 0.75].map(value => rangeText(range(0, 1, 0.25), value))).toEqual(['0.00', '0.25', '0.50', '0.75'])
    expect(rangeText(range(0, 1e-9, 1e-11), 1e-11)).toBe('0.00000000001')
    expect(rangeText(range(0, 1e-9, 1e-11), 2e-11)).toBe('0.00000000002')
    expect(rangeText(range(1e15, 1e15 + 10, 1), 1e15 + 1)).toBe('1000000000000001')
    // No number of decimals reaches these: the number is written in full.
    expect(rangeText(range(0, 1e-19, 1e-20), 1e-20)).toBe('1e-20')
  })

  it('gives a preset the widest kind among the settings this platform supports', () => {
    expect(presetKind(preset({ local: true, device: true }), settings)).toBe(kinds.device)
    expect(presetKind(preset({ local: true, host: true }), settings)).toBe(kinds.allSeats)
    expect(presetKind(preset({ local: true, native_host: true }), settings)).toBe(kinds.device)
    expect(presetKind(preset({ native_host: true }), settings)).toBeUndefined()
  })

  it('compares range values by selectable tick', () => {
    // 0.5 + 3 * 0.1 is one rounding step away from 0.8 counted the other way.
    expect(0.5 + 0.1 + 0.1 + 0.1).not.toBe(0.8)
    expect(sameValue(scale, 0.5 + 0.1 + 0.1 + 0.1, 0.8)).toBe(true)
    expect(sameValue(scale, 0.7, 0.8)).toBe(false)
  })

  it('counts only values that would change, on this platform', () => {
    const current = { local: false, host: false, scale: 0.8 }
    const patch = { local: true, host: false, native_host: true, scale: 0.5 + 0.1 + 0.1 + 0.1 }
    expect(changesHost(settings, current, patch)).toBe(false)
    expect(markedChanges(settings, current, patch)).toEqual([])
    expect(changesHost(settings, current, { ...patch, host: true })).toBe(true)
    expect(markedChanges(settings, current, { ...patch, host: true }))
      .toEqual([{ setting: host, from: false, to: true }])
  })
})
