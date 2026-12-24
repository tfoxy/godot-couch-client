import { groups, type Setting, type SettingGroup } from './core-api'
import { settingGroup, settingKind } from './setting-kinds'

export interface Section {
  group: SettingGroup
  settings: Setting[]
}

/**
 * Which rows the panel shows, by category in a fixed order. `visible` is the
 * core's answer for the pack's settings; the shell's own rows always show.
 */
export function shownSections(settings: readonly Setting[], visible: readonly string[], shell: readonly Setting[]): Section[] {
  const keys = new Set(visible)
  const shown = [...settings.filter(setting => keys.has(setting.key)), ...shell]
    .filter(setting => settingKind(setting) !== undefined)
  return groups.map(group => ({ group, settings: shown.filter(setting => settingGroup(setting) === group) }))
    .filter(section => section.settings.length > 0)
}
