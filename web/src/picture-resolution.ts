import { ref, watch } from 'vue'
import type { RenderStreamClient } from '@scenewire/render-stream-client'

const storageKey = 'picture-resolution'
export const pictureResolutionSteps = [1, 0.75, 0.5]

export const pictureResolution = ref(1)
try {
  const stored: unknown = JSON.parse(localStorage.getItem(storageKey) ?? 'null')
  if (typeof stored === 'number' && pictureResolutionSteps.includes(stored)) pictureResolution.value = stored
} catch {
  // Storage may be unavailable or contain a damaged value.
}
watch(pictureResolution, scale => {
  try {
    localStorage.setItem(storageKey, JSON.stringify(scale))
  } catch {
    // The choice then lasts until the page closes.
  }
}, { flush: 'sync' })

export function followPictureResolution(client: RenderStreamClient) {
  return watch(pictureResolution, scale => client.setBackingScale?.(scale), { flush: 'sync' })
}
