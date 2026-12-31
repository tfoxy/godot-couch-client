<script setup lang="ts">
import { t } from './i18n'
import { onBeforeUnmount, ref } from 'vue'

defineProps<{ anchor?: string }>()
defineEmits<{ settings: [] }>()
const gear = ref<HTMLButtonElement>()
defineExpose({ focus: () => gear.value?.focus({ preventScroll: true }) })
const supported = document.fullscreenEnabled && !!document.documentElement.requestFullscreen && !!document.exitFullscreen
const full = ref(!!document.fullscreenElement)
function sync() { full.value = !!document.fullscreenElement }
document.addEventListener('fullscreenchange', sync)
onBeforeUnmount(() => document.removeEventListener('fullscreenchange', sync))
async function toggle() {
  try {
    if (document.fullscreenElement) await document.exitFullscreen()
    else await document.documentElement.requestFullscreen()
  } catch { sync() }
}
</script>

<template>
  <div class="play-controls" :data-anchor="anchor">
    <button class="settings-button" ref="gear" type="button" :aria-label="t('settings.title')" aria-controls="settings-panel" @click="$emit('settings')">
      <svg viewBox="0 0 24 24" aria-hidden="true">
        <path d="M10 2h4l.7 2.6 1.8 1 2.6-.7 2 3.5-1.9 2v3.2l1.9 2-2 3.5-2.6-.7-1.8 1L14 22h-4l-.7-2.6-1.8-1-2.6.7-2-3.5 1.9-2v-3.2l-1.9-2 2-3.5 2.6.7 1.8-1Z"/>
        <circle cx="12" cy="12" r="3.5"/>
      </svg>
    </button>
    <button v-if="supported" type="button" :aria-label="full ? t('settings.exit_fullscreen') : t('settings.enter_fullscreen')" @click="toggle">
      <svg viewBox="0 0 24 24" aria-hidden="true">
        <path :d="full ? 'M3 8h5V3m8 0v5h5M3 16h5v5m8 0v-5h5' : 'M3 9V3h6m6 0h6v6M3 15v6h6m6 0h6v-6'"/>
      </svg>
    </button>
  </div>
</template>

<style scoped>
.play-controls {
  position: absolute;
  inset: calc(var(--size-space-2) + env(safe-area-inset-top)) calc(var(--size-space-2) + env(safe-area-inset-right))
         calc(var(--size-space-2) + env(safe-area-inset-bottom)) calc(var(--size-space-2) + env(safe-area-inset-left));
  pointer-events: none;
  display: flex;
  flex-direction: row-reverse;
  align-items: start;
  gap: var(--size-space-2);
}
[data-anchor^="bottom-"] { align-items: end; }
[data-anchor$="-left"], [data-anchor$="-center"] { flex-direction: row; }
[data-anchor$="-center"] button:first-child { margin-left: clamp(0px, 50% - var(--size-touch) / 2, 100% - var(--size-touch) * 2 - var(--size-space-2)); }
button {
  pointer-events: auto;
  display: grid;
  place-items: center;
  appearance: none;
  width: var(--size-touch);
  height: var(--size-touch);
  padding: 0;
  background: transparent;
  border: none;
  -webkit-tap-highlight-color: transparent;
}
svg {
  width: var(--size-space-6);
  fill: none;
  stroke: var(--color-on-game);
  stroke-width: 1.9;
  stroke-linejoin: round;
  stroke-linecap: round;
  filter: drop-shadow(0 var(--size-hairline) var(--size-focus) var(--color-on-game-shadow));
}
</style>
