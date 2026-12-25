<script setup lang="ts">
import { computed, onBeforeUnmount, onMounted, ref } from 'vue'
import type { CoreAdapter, Settings } from './core-api'
import MetricsGrid from './MetricsGrid.vue'
import PanelIcon from './PanelIcon.vue'
import { changesHost } from './setting-kinds'
import SettingsFeedback from './SettingsFeedback.vue'
import { useMetrics } from './use-metrics'
import { useSettingsEdit } from './use-settings-edit'

const props = defineProps<{ api: CoreAdapter; viewOnly?: boolean }>()
const emit = defineEmits<{ close: []; settings: [] }>()
const { surface, snapshot } = useMetrics(props.api)
const { error, confirmation, changes, apply, confirmHost } = useSettingsEdit(props.api, undefined, () => !!props.viewOnly)
const closeButton = ref<HTMLButtonElement | null>(null)
onMounted(() => closeButton.value?.focus({ preventScroll: true }))
// The adapter is not reactive: a record of the host can change what a fix does.
const state = ref(props.api.settings_state())
function refresh() { state.value = props.api.settings_state() }
props.api.addEventListener('settings_changed', refresh)
onBeforeUnmount(() => props.api.removeEventListener('settings_changed', refresh))

const headings = {
  healthy: 'Your session is running smoothly.',
  unavailable: 'Measuring session performance…',
  network: 'Your network is the slow link.',
  game: 'The host game is slow to respond.',
  fps: 'Your device is drawing frames slowly.',
  input: 'Input is slow to respond.',
}
const fixes = computed(() => {
  const presets = props.api.settings_manifest.presets
  return (snapshot.value?.health.fix_ids ?? []).map(id => presets.find(preset => preset.id === id)!)
})
const guidance = computed(() => {
  switch (snapshot.value?.health.reason) {
    case 'fps': return 'Lower effects quality or refresh rate to reduce device work.'
    case 'network': return 'Move closer to your router or use a more stable connection.'
    case 'game': return 'Reduce the work on the host or ask the host to check its performance.'
    case 'input': return 'Check the connection and game performance to reduce input delay.'
    default: return snapshot.value?.health.level === 'bad' || snapshot.value?.health.level === 'warn' ? 'Check the connection and game performance.' : ''
  }
})

function refused(values: Settings): boolean {
  return !!props.viewOnly &&
    changesHost(props.api.settings_manifest.settings, state.value.saved, props.api.available(values))
}

function applyFix(id: string) {
  apply(fixes.value.find(fix => fix.id === id)?.values ?? {}, confirmed => {
    if (!fixes.value.some(fix => fix.id === id)) {
      return { ok: false, error: 'This preset is no longer available.' }
    }
    const result = props.api.apply_health_fix(id, confirmed)
    if (!result.ok && 'error' in result && result.error === 'fix_not_eligible') {
      return { ok: false, error: 'This preset is no longer available.' }
    }
    return result
  })
}
</script>

<template>
  <aside id="health-card" ref="surface" class="health-card" role="dialog" aria-label="Connection health"
    @keydown.esc.stop="emit('close')">
    <header class="health-heading" :data-level="snapshot?.health.level">
      <h2>{{ headings[snapshot?.health.reason ?? 'unavailable'] }}</h2>
      <button ref="closeButton" class="health-close" type="button" aria-label="Close health card" @click="emit('close')">
        <PanelIcon name="close" />
      </button>
    </header>
    <MetricsGrid :snapshot="snapshot" detailed />
    <p v-if="guidance" class="health-guidance">{{ guidance }}</p>
    <div v-if="fixes.length" class="health-fixes">
      <button v-for="preset in fixes" :key="preset.id" type="button" :data-fix-id="preset.id"
        :disabled="refused(preset.values)" @click="applyFix(preset.id)">
        <span>Apply {{ preset.label }}</span><small v-if="preset.hint">{{ preset.hint }}</small>
      </button>
    </div>
    <SettingsFeedback :confirming="confirmation !== null" :changes="changes" :error="error"
      :view-only="fixes.some(fix => refused(fix.values))" :fallback="() => closeButton"
      @cancel="confirmation = null" @confirm="confirmHost" />
    <button type="button" class="health-settings" @click="emit('settings')">All settings <PanelIcon name="right" /></button>
  </aside>
</template>

<style scoped>
.health-card {
  --card-top: calc(env(safe-area-inset-top) + var(--size-touch) * 2 + var(--size-space-3) + var(--size-space-2));
  position: absolute;
  z-index: 3;
  top: var(--card-top);
  left: max(var(--size-space-3), env(safe-area-inset-left));
  width: min(var(--size-health-card), 100% - var(--size-space-3) * 2);
  max-height: calc(100% - var(--card-top) - var(--size-space-3) - env(safe-area-inset-bottom));
  overflow-y: auto;
  overscroll-behavior: contain;
  padding: var(--size-space-3);
  background: var(--color-surface);
  border: var(--size-hairline) solid var(--color-edge);
  border-radius: var(--size-radius-m);
  box-shadow: 0 var(--size-space-3) var(--size-space-6) var(--color-dim);
}
.health-heading { display: flex; align-items: center; justify-content: space-between; gap: var(--size-space-2); margin-bottom: var(--size-space-2); }
.health-heading h2 { font-size: var(--size-text-l); font-weight: 700; line-height: 1.25; margin: 0; }
.health-heading[data-level="good"] h2 { color: var(--color-accent); }
.health-heading[data-level="warn"] h2 { color: var(--color-warn); }
.health-heading[data-level="bad"] h2 { color: var(--color-danger); }
.health-close { display: grid; flex: none; place-items: center; background: transparent; border: 0; min-width: var(--size-touch); height: var(--size-touch); border-radius: var(--size-radius-s); color: var(--color-muted); }
.health-close:hover { background: var(--color-raised); }
.health-guidance { font-size: var(--size-text-m); line-height: 1.4; color: var(--color-muted); margin: var(--size-space-2) 0; }
.health-fixes { display: flex; flex-wrap: wrap; gap: var(--size-space-2); margin: var(--size-space-2) 0; }
.health-fixes button { flex: 1; display: flex; align-items: center; justify-content: space-between; gap: var(--size-space-2); min-height: var(--size-touch); padding: var(--size-space-2) var(--size-space-3); background: var(--color-selected); color: var(--color-accent); border: var(--size-hairline) solid var(--color-edge); border-radius: var(--size-radius-s); text-align: left; font-size: var(--size-text-m); font-weight: 650; }
.health-fixes button:disabled { opacity: .65; cursor: default; }
.health-fixes small { color: var(--color-text); font-size: var(--size-text-s); font-weight: 400; }
.health-settings { display: flex; justify-content: space-between; align-items: center; width: 100%; min-height: var(--size-touch); padding: var(--size-space-1) 0 0; border: 0; border-top: var(--size-hairline) solid var(--color-line); background: transparent; color: var(--color-accent); font-size: var(--size-text-m); font-weight: 650; margin-top: var(--size-space-2); }
@media (orientation: portrait) {
  .health-card { top: auto; bottom: max(var(--size-space-3), env(safe-area-inset-bottom)); right: max(var(--size-space-3), env(safe-area-inset-right)); width: auto; }
}
@media (max-height: 440px) and (orientation: landscape) {
  .health-card { padding: var(--size-space-2) var(--size-space-3); }
  .health-heading { margin-bottom: var(--size-space-1); }
  .health-guidance, .health-fixes { margin-block: var(--size-space-1); }
  .health-settings { margin-top: var(--size-space-1); }
}
</style>
