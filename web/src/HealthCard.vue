<script setup lang="ts">
import { computed, onMounted, ref } from 'vue'
import type { CoreAdapter } from './core-api'
import MetricsGrid from './MetricsGrid.vue'
import SettingsFeedback from './SettingsFeedback.vue'
import { useMetrics } from './use-metrics'
import { useSettingsEdit } from './use-settings-edit'

const props = defineProps<{ api: CoreAdapter }>()
const emit = defineEmits<{ close: []; settings: [] }>()
const { surface, snapshot } = useMetrics(props.api)
const { error, confirmation, affected, apply, confirmHost } = useSettingsEdit(props.api)
const closeButton = ref<HTMLButtonElement | null>(null)
onMounted(() => closeButton.value?.focus({ preventScroll: true }))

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

function applyFix(id: string) {
  apply(confirmed => {
    const preset = fixes.value.find(preset => preset.id === id)
    const visible = new Set(props.api.settings_state().visible_keys)
    const effective = props.api.settings
    if (!preset || !Object.keys(preset.values).some(key => visible.has(key)) ||
      !Object.entries(preset.values).some(([key, value]) => Object.hasOwn(effective, key) && effective[key] !== value)) {
      return { ok: false, error: 'This preset is no longer available.' }
    }
    return props.api.apply_preset(id, confirmed)
  })
}
</script>

<template>
  <aside id="health-card" ref="surface" class="health-card" role="dialog" aria-label="Connection health"
    @keydown.esc.stop="emit('close')">
    <header class="health-heading" :data-level="snapshot?.health.level">
      <h2>{{ headings[snapshot?.health.reason ?? 'unavailable'] }}</h2>
      <button ref="closeButton" class="health-close" type="button" aria-label="Close health card" @click="emit('close')">×</button>
    </header>
    <MetricsGrid :snapshot="snapshot" detailed />
    <p v-if="guidance" class="health-guidance">{{ guidance }}</p>
    <div v-if="fixes.length" class="health-fixes">
      <button v-for="preset in fixes" :key="preset.id" type="button" :data-fix-id="preset.id" @click="applyFix(preset.id)">
        <span>Apply {{ preset.label }}</span><small v-if="preset.hint">{{ preset.hint }}</small>
      </button>
    </div>
    <SettingsFeedback :confirming="confirmation !== null" :affected="affected" :error="error"
      @cancel="confirmation = null" @confirm="confirmHost" />
    <button type="button" class="health-settings" @click="emit('settings')">All settings <span aria-hidden="true">›</span></button>
  </aside>
</template>

<style scoped>
.health-card {
  position: absolute;
  z-index: 3;
  top: calc(106px + env(safe-area-inset-top));
  left: max(14px, env(safe-area-inset-left));
  width: min(462px, calc(100vw - 28px));
  max-height: calc(100dvh - 120px - env(safe-area-inset-top) - env(safe-area-inset-bottom));
  overflow-y: auto;
  overscroll-behavior: contain;
  padding: 12px;
  background: var(--surface);
  border: 1px solid #526970;
  border-radius: 14px;
  box-shadow: 0 12px 40px #061318b3;
}
.health-heading { display: flex; align-items: center; justify-content: space-between; gap: 8px; margin: -4px -4px 8px 0; }
.health-heading h2 { font-size: 16px; font-weight: 700; line-height: 1.25; margin: 0; }
.health-heading[data-level="good"] h2 { color: var(--accent); }
.health-heading[data-level="warn"] h2 { color: #ffd394; }
.health-heading[data-level="bad"] h2 { color: #ffb0a7; }
.health-close { background: transparent; border: 0; min-width: 44px; height: 44px; border-radius: 8px; font-size: 28px; color: var(--muted); }
.health-close:hover { background: var(--raised); }
.health-guidance { font-size: 13px; line-height: 1.4; color: var(--muted); margin: 10px 0 8px; }
.health-fixes { display: flex; flex-wrap: wrap; gap: 6px; margin: 8px 0; }
.health-fixes button { flex: 1; display: flex; align-items: center; justify-content: space-between; gap: 8px; min-height: 44px; padding: 6px 12px; background: #29473f; color: var(--accent); border: 1px solid #659486; border-radius: 8px; text-align: left; font-size: 14px; font-weight: 650; }
.health-fixes small { color: #c4e8d9; font-size: 11px; font-weight: 400; }
.health-settings { display: flex; justify-content: space-between; align-items: center; width: 100%; min-height: 44px; padding: 4px 0 0; border: 0; border-top: 1px solid var(--line); background: transparent; color: var(--accent); font-size: 14px; font-weight: 650; margin-top: 8px; }
.health-settings span { font-size: 22px; }
@media (orientation: portrait) {
  .health-card { top: auto; bottom: max(14px, env(safe-area-inset-bottom)); right: max(14px, env(safe-area-inset-right)); width: auto; }
}
@media (max-height: 440px) and (orientation: landscape) {
  .health-card { padding: 8px 10px; }
  .health-heading { margin-bottom: 4px; }
  .health-guidance { margin-block: 6px; }
  .health-fixes { margin-block: 6px; }
  .health-settings { margin-top: 4px; }
}
</style>
