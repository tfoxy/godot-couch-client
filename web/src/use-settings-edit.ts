import { ref } from 'vue'
import type { CoreAdapter, SettingsResult } from './core-api'

// A panel edit and a health fix follow the same host confirmation path.
export function useSettingsEdit(api: CoreAdapter, refresh: () => void = () => {}) {
  const error = ref('')
  const confirmation = ref<((confirmed: boolean) => SettingsResult) | null>(null)
  const affected = ref<string[]>([])

  function apply(request: (confirmed: boolean) => SettingsResult, confirmed = false) {
    error.value = ''
    confirmation.value = null
    const result = request(confirmed)
    if (result.ok) {
      refresh()
    } else if ('needs_host_confirm' in result) {
      confirmation.value = request
      affected.value = result.keys.map(key => api.settings_manifest.settings.find(setting => setting.key === key)?.label ?? key)
    } else {
      error.value = result.error
    }
  }

  function confirmHost() {
    if (confirmation.value !== null) apply(confirmation.value, true)
  }

  return { error, confirmation, affected, apply, confirmHost }
}
