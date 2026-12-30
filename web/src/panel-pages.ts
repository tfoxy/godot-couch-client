import { groups, type Setting, type SettingGroup } from './core-api'
import { settingGroup, settingKind } from './setting-kinds'

// The free text field belongs to the shell only. Packs cannot declare one.
export type PanelSetting = Setting | (Omit<Setting, 'type' | 'default'> & { type: 'text' })

export interface Section {
  group: SettingGroup
  settings: PanelSetting[]
}

/**
 * Which rows the panel shows, by category in a fixed order. `visible` is the
 * core's answer for the pack's settings; the shell's own rows always show.
 */
export function shownSections(settings: readonly Setting[], visible: readonly string[], shell: readonly PanelSetting[]): Section[] {
  const keys = new Set(visible)
  const shown = [
    ...shell.filter(setting => settingGroup(setting) === 'controls'),
    ...settings.filter(setting => keys.has(setting.key)),
    ...shell.filter(setting => settingGroup(setting) !== 'controls'),
  ]
    .filter(setting => settingKind(setting) !== undefined)
  return groups.map(group => ({ group, settings: shown.filter(setting => settingGroup(setting) === group) }))
    .filter(section => section.settings.length > 0)
}
