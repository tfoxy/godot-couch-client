<script setup lang="ts">
import { computed, nextTick, onMounted, onBeforeUnmount, ref, watchEffect, type Ref } from 'vue'
import { preferences } from './join/preferences'
import PlayControls from './PlayControls.vue'
import HealthCard from './HealthCard.vue'
import SessionControls from './SessionControls.vue'
import type { SessionProfile } from './session-profile'
import { keptWhileClosed } from './kept-while-closed'
import type { PanelMemory } from './panel-place'
import SettingsPanel from './SettingsPanel.vue'
import StatsPill from './StatsPill.vue'
import StatsStrip from './StatsStrip.vue'
import type { CoreAdapter, WebPack } from './core-api'

const props = defineProps<{
  unencrypted?: boolean
  otherPage?: string
  /** The last picture remains mounted while its replacement connects. */
  held?: Ref<boolean>
  pack?: WebPack; api: CoreAdapter; anchor?: string; profile?: SessionProfile
  /** A session's control of the host; absent outside a session. */
  access?: Ref<boolean>
  /** The host's last word on whether this player's settings reach a shared screen. */
  sharedScreen?: Ref<boolean>
  /** The size of the game's picture, which the view shows letterboxed. */
  picture?: readonly [number, number]
  /** Whether the host's shaders move; absent when the host sends none. */
  movingEffects?: Ref<boolean>
  soundReason?: Ref<string>
  /** Where the settings were left; this view's own when absent. */
  panelMemory?: PanelMemory
}>()
const viewOnly = computed(() => props.access?.value === false)
const emit = defineEmits<{ blocked: [blocked: boolean] }>()
const host = ref<HTMLElement | null>(null)
const settingsOpen = ref(false)
const settingsKept = keptWhileClosed(settingsOpen)
const memory = props.panelMemory ?? {}
const controls = computed(() => !props.held?.value)
const packStats = ref(false)
const statsPillOn = computed({
  get: () => props.pack ? packStats.value : preferences.stats,
  set: on => {
    if (props.pack) packStats.value = on
    else preferences.stats = on
  },
})
const healthOpen = ref(false)
const pill = ref<InstanceType<typeof StatsPill> | null>(null)
const settingsButton = ref<InstanceType<typeof PlayControls> | null>(null)
let unmountPack: (() => void) | undefined

// The share of the view's height that the picture takes. Under a sheet the
// styles move the picture by it, clear of the sheet. Only paint moves: the
// stream view keeps its size and hears no resize.
const pictureHeight = ref<string>()
function measurePicture() {
  const view = host.value
  if (!props.picture || !view?.clientWidth || !view.clientHeight) return
  const [width, height] = props.picture
  pictureHeight.value = `${Math.min(1, view.clientWidth * height / width / view.clientHeight) * 100}%`
}

watchEffect(onCleanup => {
  if (!controls.value || !settingsOpen.value || !props.picture) return
  window.addEventListener('resize', measurePicture)
  onCleanup(() => window.removeEventListener('resize', measurePicture))
})

onMounted(() => {
  if (!props.pack && preferences.awake) props.api.set_keep_screen_on(true)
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
  measurePicture()
  settingsOpen.value = true
}

function setAwake(on: boolean) {
  preferences.awake = on
  props.api.set_keep_screen_on(on)
}

function setMovingEffects(on: boolean) {
  // The prop is the shared setting itself, which the stream view follows.
  const setting = props.movingEffects
  if (setting) setting.value = on
}

async function closeHealth() {
  healthOpen.value = false
  emit('blocked', false)
  await nextTick()
  pill.value?.focus()
}

async function closeSettings() {
  settingsOpen.value = false
  // The picture is back in place before input can reach it.
  await nextTick()
  emit('blocked', false)
  settingsButton.value?.focus()
}
</script>

<template>
  <main class="shell">
    <div ref="host" class="pack-view" :class="{ 'under-sheet': controls && settingsOpen && pictureHeight }"
      :style="{ '--picture-height': pictureHeight }"></div>
    <template v-if="controls">
      <PlayControls v-if="!settingsOpen" ref="settingsButton" :anchor="anchor" @settings="openSettings" />
      <StatsPill v-if="statsPillOn && !settingsOpen" ref="pill" :api="api" :open="healthOpen"
        @toggle="toggleHealth" />
      <HealthCard v-if="healthOpen && !settingsOpen" :api="api" :view-only="viewOnly" @close="closeHealth"
        @settings="openSettings" />
      <KeepAlive :exclude="settingsKept ? [] : 'SettingsPanel'">
        <SettingsPanel v-if="settingsOpen" :api="api" :joining="!pack" :memory="memory" :stats-pill-on="statsPillOn" :awake="pack ? undefined : preferences.awake" :unencrypted="unencrypted"
          :other-page="otherPage"
          :sound-reason="soundReason?.value" :moving-effects="movingEffects?.value" :view-only="viewOnly" :shared-screen="sharedScreen?.value"
          @close="closeSettings" @toggle-stats="statsPillOn = $event" @toggle-awake="setAwake"
          @toggle-moving-effects="setMovingEffects">
          <template #stats><StatsStrip :api="api" /></template>
          <template v-if="profile || !pack" #session>
            <SessionControls v-if="profile" :profile="profile" />
            <template v-if="!pack">
              <h3>Session</h3>
              <button class="leave" type="button" @click="api.leave('left')">Leave session</button>
            </template>
          </template>
        </SettingsPanel>
      </KeepAlive>
    </template>
  </main>
</template>

<style scoped>
/* A sheet covers the bottom of a tall screen. The picture goes to the band left
   above it: under the top safe area when it is taller than that band, centred in
   the band otherwise. */
@media (orientation: portrait) {
  .pack-view.under-sheet {
    --safe-top: env(safe-area-inset-top);
    transform: translateY(calc(var(--safe-top)
      + max(0px, (100% - var(--size-sheet) - var(--safe-top) - var(--picture-height)) / 2)
      - (100% - var(--picture-height)) / 2));
  }
}
</style>
