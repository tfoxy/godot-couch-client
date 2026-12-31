import { reactive, watch } from 'vue'
import type { Layer } from './offer'

export const supportsMovement = import.meta.env.VITE_COUCHCLIENT_SESSION_B !== '0'
export const supportsPrediction = supportsMovement && import.meta.env.VITE_COUCHCLIENT_SESSION_A !== '0'

const key = 'couch-client.join'
interface Preferences {
  name: string
  automatic: boolean
  layer: Layer
  awake: boolean
  stats: boolean
  sound: boolean
  soundVolume: number
}

export function validName(name: unknown): name is string {
  return typeof name === 'string' && !!name.trim() && !/[\p{Cc}\p{Surrogate}]/u.test(name)
    && new TextEncoder().encode(name).length <= 256
}

function read(): Preferences {
  const defaults: Preferences = {
    name: '', automatic: false, layer: 'A', awake: false, stats: false, sound: false, soundVolume: 100,
  }
  try {
    const data = JSON.parse(localStorage.getItem(key) ?? 'null')
    if (!data || typeof data !== 'object') return defaults
    return {
      name: validName(data.name) ? data.name.trim() : '',
      automatic: data.automatic === true,
      layer: data.layer === 'C' || data.layer === 'B' ? data.layer : 'A',
      awake: data.awake === true,
      stats: data.stats === true,
      sound: data.sound === true,
      soundVolume: typeof data.soundVolume === 'number' && Number.isFinite(data.soundVolume)
        ? Math.max(0, Math.min(100, Math.round(data.soundVolume))) : defaults.soundVolume,
    }
  } catch {
    return defaults
  }
}

/** The device's choices, independent of any host's capabilities or runtime fallback. */
export const preferences = reactive(read())
watch(preferences, values => {
  try {
    localStorage.setItem(key, JSON.stringify({ ...values, name: validName(values.name) ? values.name.trim() : '' }))
  } catch {
    // Still use the choice for the lifetime of this page.
  }
}, { flush: 'sync' })

export function preferredLayer(): Layer {
  if (!supportsMovement) return 'C'
  return !supportsPrediction && preferences.layer === 'A' ? 'B' : preferences.layer
}
