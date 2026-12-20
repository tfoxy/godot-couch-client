<script setup lang="ts">
import { nextTick, onMounted, onBeforeUnmount, ref } from 'vue'
import HealthCard from './HealthCard.vue'
import SettingsPanel from './SettingsPanel.vue'
import StatsPill from './StatsPill.vue'
import StatsStrip from './StatsStrip.vue'
import type { CoreAdapter, WebPack } from './core-api'

const props = defineProps<{ pack: WebPack; api: CoreAdapter }>()
const host = ref<HTMLElement | null>(null)
const settingsOpen = ref(false)
const statsPillOn = ref(false)
const healthOpen = ref(false)
const pill = ref<InstanceType<typeof StatsPill> | null>(null)
const settingsButton = ref<HTMLButtonElement | null>(null)
let unmountPack: (() => void) | undefined

onMounted(() => {
  if (host.value) unmountPack = props.pack.mount(host.value, props.api)
})
onBeforeUnmount(() => {
  unmountPack?.()
  props.api.dispose()
})

function openSettings() {
  healthOpen.value = false
  settingsOpen.value = true
}

async function closeHealth() {
  healthOpen.value = false
  await nextTick()
  pill.value?.focus()
}

async function closeSettings() {
  settingsOpen.value = false
  await nextTick()
  settingsButton.value?.focus({ preventScroll: true })
}
</script>

<template>
  <main class="shell">
    <div ref="host" class="pack-view"></div>
    <button v-if="!settingsOpen" ref="settingsButton" type="button" class="settings-button"
      aria-label="Settings" :aria-expanded="settingsOpen" aria-controls="settings-panel" @click="openSettings">
      <span aria-hidden="true" class="gear">⚙</span><span>Settings</span>
    </button>
    <StatsPill v-if="statsPillOn && !settingsOpen" ref="pill" :api="api" :open="healthOpen"
      @toggle="healthOpen = !healthOpen" />
    <HealthCard v-if="healthOpen && !settingsOpen" :api="api" @close="closeHealth" @settings="openSettings" />
    <SettingsPanel v-if="settingsOpen" :api="api" :stats-pill-on="statsPillOn" @close="closeSettings"
      @toggle-stats="statsPillOn = $event">
      <template #stats><StatsStrip :api="api" /></template>
    </SettingsPanel>
  </main>
</template>

<style scoped>
.settings-button {
  position: absolute;
  top: max(14px, env(safe-area-inset-top));
  right: max(14px, env(safe-area-inset-right));
  min-height: 44px;
  display: flex;
  align-items: center;
  gap: 8px;
  padding: 0 14px;
  background: #14262de8;
  border: 1px solid #647d82;
  border-radius: 10px;
  font-size: 14px;
  font-weight: 650;
}
.gear { font-size: 21px; line-height: 1; }
.settings-button:hover { background: #28414a; }
</style>
