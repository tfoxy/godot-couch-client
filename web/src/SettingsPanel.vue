<script setup lang="ts">
import { computed, onBeforeUnmount, onMounted, ref } from 'vue'
import { groups, type CoreAdapter, type Setting, type SettingGroup, type SettingValue } from './core-api'
import SettingRow from './SettingRow.vue'
import SettingsFeedback from './SettingsFeedback.vue'
import { useSettingsEdit } from './use-settings-edit'

const props = defineProps<{ api: CoreAdapter; statsPillOn: boolean }>()
const emit = defineEmits<{ close: []; toggleStats: [on: boolean] }>()
const state = ref(props.api.settings_state())
const advanced = ref(false)
const tall = ref(false)
const closeButton = ref<HTMLButtonElement | null>(null)
const { error, confirmation, affected, apply, confirmHost } = useSettingsEdit(props.api, refresh)
const statsPillSetting: Setting = {
  key: 'shell:show_stats_pill', type: 'bool', default: false, label: 'Show stats pill',
  group: 'display', applies: 'live', help: 'Keep frame rate and input delay on screen.',
}
let dragStart: number | null = null
let dragged = false

const groupLabels: Record<SettingGroup, string> = {
  performance: 'Performance', display: 'Display', controls: 'Controls', sound: 'Sound', advanced: 'Advanced',
}
const visibleGroups = computed(() => {
  const visible = new Set(state.value.visible_keys)
  return groups.map(group => ({
    group,
    settings: props.api.settings_manifest.settings.filter(setting =>
      (setting.group ?? 'performance') === group && visible.has(setting.key),
    ),
  })).filter(section => section.settings.length > 0 || section.group === 'display')
})
const presets = computed(() => props.api.settings_manifest.presets.filter(preset =>
  Object.keys(preset.values).some(key => Object.hasOwn(state.value.saved, key)),
))

function refresh() { state.value = props.api.settings_state() }
props.api.addEventListener('settings_changed', refresh)
onMounted(() => closeButton.value?.focus({ preventScroll: true }))
onBeforeUnmount(() => props.api.removeEventListener('settings_changed', refresh))

function change(key: string, value: SettingValue) {
  apply(confirmed => props.api.change_settings({ [key]: value }, confirmed))
}

function applyPreset(id: string) {
  apply(confirmed => props.api.apply_preset(id, confirmed))
}

function startDrag(event: PointerEvent) {
  if (!event.isPrimary) return
  dragStart = event.clientY
  dragged = false
  const handle = event.currentTarget as HTMLElement
  handle.setPointerCapture(event.pointerId)
}

function endDrag(event: PointerEvent) {
  if (dragStart === null) return
  const distance = event.clientY - dragStart
  dragStart = null
  if (Math.abs(distance) >= 32) {
    dragged = true
    tall.value = distance < 0
  }
}

function snap(event: MouseEvent) {
  if (event.detail === 0 || !dragged) tall.value = !tall.value
  dragged = false
}
</script>

<template>
  <aside id="settings-panel" class="settings-panel" :class="{ tall }" role="dialog" aria-labelledby="settings-title"
    @keydown.esc.stop="emit('close')">
    <button class="sheet-handle" type="button" :aria-label="tall ? 'Reduce settings sheet' : 'Expand settings sheet'"
      :aria-expanded="tall" @pointerdown="startDrag" @pointerup="endDrag" @pointercancel="dragStart = null" @click="snap">
      <span aria-hidden="true"></span>
    </button>
    <header class="panel-heading">
      <h2 id="settings-title">Settings</h2>
      <button ref="closeButton" class="panel-close" type="button" aria-label="Close settings" @click="emit('close')">×</button>
    </header>
    <SettingsFeedback :confirming="confirmation !== null" :affected="affected" :error="error"
      @cancel="confirmation = null" @confirm="confirmHost" />
    <div class="settings-scroll">
      <slot name="stats"></slot>
      <div v-if="presets.length" class="presets" aria-label="Presets">
        <h3>Presets</h3>
        <div class="preset-options">
          <button v-for="preset in presets" :key="preset.id" type="button" :data-preset-id="preset.id"
            :aria-pressed="state.preset_ids.includes(preset.id)" @click="applyPreset(preset.id)">
            <span>{{ preset.label }}</span>
            <small v-if="preset.hint">{{ preset.hint }}</small>
          </button>
        </div>
      </div>
      <section v-for="section in visibleGroups" :key="section.group" :data-group="section.group" class="setting-group">
        <h3 v-if="section.group !== 'advanced'">{{ groupLabels[section.group] }}</h3>
        <h3 v-else>
          <button type="button" class="advanced-toggle" :aria-expanded="advanced" aria-label="Advanced"
            aria-controls="advanced-settings" @click="advanced = !advanced">
            <span>Advanced</span><span class="chevron" :class="{ expanded: advanced }" aria-hidden="true"></span>
          </button>
        </h3>
        <div v-if="section.group !== 'advanced' || advanced" :id="section.group === 'advanced' ? 'advanced-settings' : undefined">
          <SettingRow v-for="setting in section.settings" :key="setting.key" :setting="setting"
            :value="state.saved[setting.key]" @change="change(setting.key, $event)" />
          <SettingRow v-if="section.group === 'display'" :setting="statsPillSetting" :value="statsPillOn"
            @change="emit('toggleStats', $event === true)" />
        </div>
      </section>
      <slot name="actions" />
    </div>
  </aside>
</template>

<style scoped>
.settings-panel {
  position: absolute;
  inset: 0 0 0 auto;
  z-index: 5;
  width: clamp(360px, 45vw, 520px);
  display: flex;
  flex-direction: column;
  min-height: 0;
  background: var(--surface);
  border-left: 1px solid var(--line);
  box-shadow: -16px 0 48px #05111599;
  padding: env(safe-area-inset-top) env(safe-area-inset-right) env(safe-area-inset-bottom) 0;
}
.panel-heading { display: flex; align-items: center; justify-content: space-between; min-height: 52px; padding: 4px 14px 4px 18px; border-bottom: 1px solid var(--line); }
.panel-heading h2 { font-size: 20px; font-weight: 700; margin: 0; letter-spacing: -.02em; }
.panel-close { background: transparent; border: 0; width: 44px; height: 44px; border-radius: 8px; font-size: 29px; color: var(--muted); }
.panel-close:hover { background: var(--raised); }
.sheet-handle { display: none; }
.settings-scroll { flex: 1; min-height: 0; overflow-y: auto; overscroll-behavior: contain; scrollbar-color: #5a7176 transparent; padding: 0 18px 16px; }
.presets { margin: 14px 0 18px; }
.presets h3, .setting-group h3 { margin: 0 0 8px; font-size: 12px; font-weight: 700; text-transform: uppercase; letter-spacing: .075em; color: var(--muted); }
.preset-options { display: grid; grid-template-columns: repeat(3, minmax(0, 1fr)); gap: 7px; }
.preset-options button { display: flex; flex-direction: column; justify-content: center; text-align: left; min-height: 58px; padding: 8px; background: var(--raised); border: 1px solid var(--line); border-radius: 8px; overflow-wrap: anywhere; font-size: 13px; font-weight: 650; }
.preset-options small { font-size: 11px; line-height: 1.3; font-weight: 400; color: var(--muted); margin-top: 3px; }
.preset-options button[aria-pressed="true"] { color: var(--accent); border-color: #7bc4a9; background: #29473f; }
.preset-options button[aria-pressed="true"] small { color: #c4e8d9; }
.setting-group { border-top: 1px solid #4b6269; padding: 11px 0 6px; }
.setting-group h3 { margin-bottom: 0; }
.advanced-toggle { min-height: 44px; width: 100%; border: 0; background: transparent; color: var(--muted); padding: 0; text-align: left; display: flex; align-items: center; justify-content: space-between; text-transform: inherit; letter-spacing: inherit; font-weight: inherit; }
.chevron { display: block; width: 10px; height: 10px; border-right: 2px solid currentColor; border-bottom: 2px solid currentColor; transform: rotate(45deg); margin-right: 6px; }
.chevron.expanded { transform: rotate(225deg); }
@media (max-height: 440px) and (orientation: landscape) {
  .panel-heading { min-height: 48px; padding-block: 0; }
  .presets { margin: 8px 0 10px; }
  .preset-options button { min-height: 50px; padding: 5px 8px; }
  .settings-scroll { padding-bottom: 8px; }
}
@media (orientation: portrait) {
  .settings-panel { inset: auto 0 0; width: 100%; height: 69dvh; border-left: 0; border-top: 1px solid #526970; border-radius: 20px 20px 0 0; box-shadow: 0 -12px 42px #061318bb; padding-top: 0; padding-left: env(safe-area-inset-left); }
  .settings-panel.tall { height: 92dvh; }
  .sheet-handle { display: grid; flex: 0 0 44px; width: 100%; min-height: 44px; place-items: center; border: 0; border-radius: 20px 20px 0 0; background: transparent; touch-action: none; }
  .sheet-handle span { width: 42px; height: 4px; background: #879da1; border-radius: 4px; }
  .panel-heading { min-height: 48px; padding-top: 0; }
}
</style>
