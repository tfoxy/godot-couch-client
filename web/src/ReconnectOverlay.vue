<script setup lang="ts">
import { t } from './i18n'
import type { SecureWays } from './secure-hint'
import { computed, nextTick, ref } from 'vue'
import { pictureSideways } from './picture-turn'
import { preferences } from './join/preferences'
import type { PanelMemory } from './panel-place'
import PlayControls from './PlayControls.vue'
import SettingsPanel from './SettingsPanel.vue'

const props = defineProps<{ entry: HTMLElement }>()
const emit = defineEmits<{ leave: [] }>()
const returning = ref<{ anchor: string; text: string; holdsPicture: boolean }>()
const sideways = computed(() => !!returning.value?.holdsPicture && pictureSideways.value)
const controls = ref<InstanceType<typeof PlayControls>>()
const unencrypted = ref(false)
const otherPage = ref<string>()
const secureWays = ref<SecureWays>()
const shown = ref(false)
// Opening device settings must never change the place saved for a host.
const memory: PanelMemory = {}

let opener: HTMLElement | undefined
function open(button?: HTMLElement) {
  opener = button
  props.entry.inert = true
  shown.value = true
}

function close() {
  shown.value = false
  props.entry.inert = false
}

function dismiss() {
  close()
  void nextTick(() => {
    if (controls.value) controls.value.focus()
    else (opener ?? props.entry.querySelector<HTMLButtonElement>('.entry-gear'))?.focus()
  })
}

defineExpose({ open, close, shown, unencrypted, otherPage, secureWays, returning })
</script>

<template>
  <div v-if="returning" class="reconnect picture-layer" :class="{ dimmed: returning.text, sideways }">
    <PlayControls ref="controls" :anchor="returning.anchor" @settings="open" />
    <strong role="status">{{ returning.text }}</strong>
    <button v-if="returning.text" class="leave" type="button" @click="emit('leave')">{{ t('session.leave_short') }}</button>
  </div>
  <!-- The scrolling entry is inert while the panel owns focus. -->
  <Teleport to="body">
    <div v-if="shown" class="reconnect-settings picture-layer" :class="{ sideways }">
      <SettingsPanel joining :sideways="sideways" :memory="memory" :unencrypted="unencrypted" :other-page="otherPage" :secure-ways="secureWays"
        :stats-pill-on="preferences.stats" :awake="preferences.awake"
        @close="dismiss" @toggle-stats="preferences.stats = $event" @toggle-awake="preferences.awake = $event">
        <template v-if="returning" #stats>
          <button class="leave" type="button" @click="emit('leave')">{{ t('session.leave') }}</button>
        </template>
      </SettingsPanel>
    </div>
  </Teleport>
</template>

<style scoped>
.reconnect { display: grid; justify-items: center; align-content: center;
  gap: var(--size-space-4); padding: var(--size-space-4); }
.reconnect.sideways { padding: max(var(--size-space-4), var(--safe-top))
    max(var(--size-space-4), var(--safe-right)) max(var(--size-space-4), var(--safe-bottom))
    max(var(--size-space-4), var(--safe-left)); }
.reconnect-settings { z-index: 5; pointer-events: none; }
.reconnect-settings :deep(.settings-panel) { pointer-events: auto; }
.reconnect.dimmed { background: var(--color-dim); }
.reconnect strong { max-width: 100%; overflow-wrap: anywhere; font-size: var(--size-text-xl); }
.reconnect.dimmed strong { padding: var(--size-space-2) var(--size-space-3);
  border-radius: var(--size-radius-s); background: var(--color-surface); }
.reconnect .leave { width: auto; background: var(--color-surface); }
</style>
