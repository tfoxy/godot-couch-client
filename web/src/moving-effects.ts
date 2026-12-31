import { ref, watch } from 'vue'
import type { RenderStreamClient } from '@scenewire/render-stream-client'

function deviceSwitch(key: string) {
  const setting = ref(true)
  try {
    setting.value = localStorage.getItem(key) !== 'off'
  } catch {
    // Storage may be unavailable on this page.
  }
  watch(setting, on => {
    try {
      localStorage.setItem(key, on ? 'on' : 'off')
    } catch {
      // The choice then lasts until the page closes.
    }
  }, { flush: 'sync' })
  return setting
}

export const movingEffects = deviceSwitch('moving-effects')
export const movingParticles = deviceSwitch('moving-particles')
export const movingBackground = deviceSwitch('moving-background')

export function motionOptions() {
  const staticShaders = !movingEffects.value
  const staticParticles = !movingParticles.value
  // Even false requests the background group for switching during play.
  const staticBackground = !movingBackground.value
  return { staticShaders, staticParticles, staticBackground,
    damageRedraw: staticShaders && staticParticles && staticBackground }
}

export function followMotion(client: RenderStreamClient) {
  return watch(motionOptions, (next, previous) => {
    if (next.staticShaders !== previous.staticShaders) client.setStaticShaders?.(next.staticShaders)
    if (next.staticParticles !== previous.staticParticles) client.setStaticParticles?.(next.staticParticles)
    if (next.staticBackground !== previous.staticBackground) client.setStaticBackground?.(next.staticBackground)
    if (next.damageRedraw !== previous.damageRedraw) client.setDamageRedraw?.(next.damageRedraw)
  }, { flush: 'sync' })
}
