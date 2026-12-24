import { ref, watch } from 'vue'

const key = 'moving-effects'

function read() {
  try {
    return localStorage.getItem(key) !== 'off'
  } catch {
    return true
  }
}

/** Whether the host's shaders move. This device's own choice, on until the player turns it off. */
export const movingEffects = ref(read())

watch(movingEffects, on => {
  try {
    localStorage.setItem(key, on ? 'on' : 'off')
  } catch {
    // The choice then lasts until the page closes.
  }
}, { flush: 'sync' })
