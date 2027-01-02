<script setup lang="ts">
import { t } from './i18n'
import type { SecureWays } from './secure-hint'
import { computed, nextTick, onMounted, onBeforeUnmount, ref, watch, type Ref } from 'vue'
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
import type { CoreAdapter, GameFixture } from './core-api'
import { pictureSideways } from './picture-turn'

const props = defineProps<{
  unencrypted?: boolean
  otherPage?: string
  secureWays?: SecureWays
  /** The last picture remains mounted while its replacement connects. */
  held?: Ref<boolean>
  fixture?: GameFixture; api: CoreAdapter; anchor?: string; profile?: SessionProfile
  /** A session's control of the host; absent outside a session. */
  access?: Ref<boolean>
  /** The host's last word on whether this player's settings reach a shared screen. */
  sharedScreen?: Ref<boolean>
  /** The size of the game's picture, which the view shows letterboxed. */
  picture?: readonly [number, number]
  hostShaders?: boolean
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
const sideways = computed(() => !props.fixture && pictureSideways.value)
const fixtureStats = ref(false)
const statsPillOn = computed({
  get: () => props.fixture ? fixtureStats.value : preferences.stats,
  set: on => {
    if (props.fixture) fixtureStats.value = on
    else preferences.stats = on
  },
})
const healthOpen = ref(false)
const pill = ref<InstanceType<typeof StatsPill> | null>(null)
const settingsButton = ref<InstanceType<typeof PlayControls> | null>(null)
let unmountFixture: (() => void) | undefined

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

watch([controls, settingsOpen, sideways], ([visible, open], _, onCleanup) => {
  if (!visible || !open || !props.picture) return
  measurePicture()
  window.addEventListener('resize', measurePicture)
  onCleanup(() => window.removeEventListener('resize', measurePicture))
}, { flush: 'post' })

onMounted(() => {
  if (!props.fixture && preferences.awake) props.api.set_keep_screen_on(true)
  if (host.value) unmountFixture = props.fixture?.mount(host.value, props.api)
})
onBeforeUnmount(() => {
  unmountFixture?.()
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
  <main class="shell picture-layer" :class="{ sideways }">
    <div ref="host" class="game-view" :class="{ 'under-sheet': controls && settingsOpen && pictureHeight }"
      :style="{ '--picture-height': pictureHeight }"></div>
    <template v-if="controls">
      <PlayControls v-if="!settingsOpen" ref="settingsButton" :anchor="anchor" @settings="openSettings" />
      <StatsPill v-if="statsPillOn && !settingsOpen" ref="pill" :api="api" :open="healthOpen"
        @toggle="toggleHealth" />
      <HealthCard v-if="healthOpen && !settingsOpen" :api="api" :view-only="viewOnly" @close="closeHealth"
        @settings="openSettings" />
      <KeepAlive :exclude="settingsKept ? [] : 'SettingsPanel'">
        <SettingsPanel v-if="settingsOpen" :api="api" :joining="!fixture" :sideways="sideways" :memory="memory" :stats-pill-on="statsPillOn" :awake="fixture ? undefined : preferences.awake" :unencrypted="unencrypted"
          :other-page="otherPage" :secure-ways="secureWays"
          :sound-reason="soundReason?.value" :host-shaders="hostShaders" :view-only="viewOnly" :shared-screen="sharedScreen?.value"
          @close="closeSettings" @toggle-stats="statsPillOn = $event" @toggle-awake="setAwake">
          <template #stats><StatsStrip :api="api" /></template>
          <template v-if="profile || !fixture" #session>
            <SessionControls v-if="profile" :profile="profile" />
            <template v-if="!fixture">
              <h3>{{ t('session.title') }}</h3>
              <button class="leave" type="button" @click="api.leave('left')">{{ t('session.leave') }}</button>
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
@container picture (orientation: portrait) {
  .game-view.under-sheet {
    transform: translateY(calc(var(--safe-top)
      + max(0px, (100% - var(--size-sheet) - var(--safe-top) - var(--picture-height)) / 2)
      - (100% - var(--picture-height)) / 2));
  }
}
</style>
