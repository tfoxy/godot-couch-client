<script setup lang="ts">
import { nextTick, onMounted, onBeforeUnmount, ref } from 'vue'
import PlayControls from './PlayControls.vue'
import HealthCard from './HealthCard.vue'
import SessionControls from './SessionControls.vue'
import type { SessionProfile } from './session-profile'
import SettingsPanel from './SettingsPanel.vue'
import StatsPill from './StatsPill.vue'
import StatsStrip from './StatsStrip.vue'
import type { CoreAdapter, WebPack } from './core-api'

const props = defineProps<{ pack?: WebPack; api: CoreAdapter; anchor?: string; profile?: SessionProfile }>()
const emit = defineEmits<{ blocked: [blocked: boolean] }>()
const host = ref<HTMLElement | null>(null)
const settingsOpen = ref(false)
const statsPillOn = ref(false)
const healthOpen = ref(false)
const pill = ref<InstanceType<typeof StatsPill> | null>(null)
const settingsButton = ref<InstanceType<typeof PlayControls> | null>(null)
let unmountPack: (() => void) | undefined

onMounted(() => {
  if (host.value) unmountPack = props.pack?.mount(host.value, props.api)
})
onBeforeUnmount(() => {
  unmountPack?.()
  props.api.dispose()
})

function toggleHealth() {
  healthOpen.value = !healthOpen.value
  emit('blocked', healthOpen.value)
}

function openSettings() {
  emit('blocked', true)
  healthOpen.value = false
  settingsOpen.value = true
}

async function closeHealth() {
  healthOpen.value = false
  emit('blocked', false)
  await nextTick()
  pill.value?.focus()
}

async function closeSettings() {
  emit('blocked', false)
  settingsOpen.value = false
  await nextTick()
  settingsButton.value?.focus()
}
</script>

<template>
  <main class="shell">
    <div ref="host" class="pack-view"></div>
    <PlayControls v-if="!settingsOpen" ref="settingsButton" :anchor="anchor" @settings="openSettings" />
    <StatsPill v-if="statsPillOn && !settingsOpen" ref="pill" :api="api" :open="healthOpen"
      @toggle="toggleHealth" />
    <HealthCard v-if="healthOpen && !settingsOpen" :api="api" @close="closeHealth" @settings="openSettings" />
    <SettingsPanel v-if="settingsOpen" :api="api" :stats-pill-on="statsPillOn" @close="closeSettings"
      @toggle-stats="statsPillOn = $event">
      <template #stats>
        <StatsStrip :api="api" />
        <SessionControls v-if="profile" :profile="profile" :api="api" />
      </template>
      <template v-if="!pack" #actions><button class="leave" @click="api.leave('left')">Leave session</button></template>
    </SettingsPanel>
  </main>
</template>
