import { t } from './i18n'
import { ref, watch } from 'vue'
import type { CoreAdapter, Settings, SettingsResult } from './core-api'
import { markedChanges, sameChanges, type SettingChange } from './setting-kinds'

// A panel edit and a health fix follow the same host confirmation path.
export function useSettingsEdit(api: CoreAdapter | undefined, refresh: () => void = () => {}, viewOnly: () => boolean = () => false) {
  const error = ref('')
  const confirmation = ref<(() => void) | null>(null)
  const changes = ref<SettingChange[]>([])

  // Lost access leaves nothing to confirm; access again makes a refusal stale.
  watch(viewOnly, lost => {
    if (lost) confirmation.value = null
    else error.value = ''
  })

  function finish(result: SettingsResult) {
    if (result.ok) refresh()
    else error.value = 'error' in result ? result.error : t('settings.rejected')
  }

  /** `values` is what `request` would set. */
  function apply(values: Settings, request: (confirmed: boolean) => SettingsResult) {
    error.value = ''
    confirmation.value = null
    const result = request(false)
    if (result.ok || !('needs_host_confirm' in result)) return finish(result)
    ask(values, request)
  }

  // The core asks about every host setting named, changed or not.
  function listed(values: Settings) {
    if (!api) return []
    return markedChanges(api.settings_manifest.settings, api.settings_state().saved, api.available(values))
  }

  function ask(values: Settings, request: (confirmed: boolean) => SettingsResult) {
    changes.value = listed(values)
    if (!changes.value.length) return finish(request(true))
    confirmation.value = () => {
      // The host may have moved while the question was open. Only what was
      // listed is sent: a list that differs is shown again. When nothing of the
      // change is left in this game, it is dropped.
      if (!api || !Object.keys(api.available(values)).length) return
      if (sameChanges(changes.value, listed(values))) finish(request(true))
      else ask(values, request)
    }
  }

  function confirmHost() {
    const answer = confirmation.value
    confirmation.value = null
    answer?.()
  }

  return { error, confirmation, changes, apply, confirmHost }
}
