<script setup lang="ts">
import { computed, ref, watch } from 'vue'
import type { Applies, Impact, Setting, SettingValue } from './core-api'

const props = defineProps<{ setting: Setting; value: SettingValue }>()
const emit = defineEmits<{ change: [value: SettingValue] }>()
const controlId = computed(() => `setting-${props.setting.key}`)
const appliesLabels: Record<Applies, string> = { live: 'now', reconnect: 'reconnects', session: 'next session' }
const impactLabels: Record<Impact, string> = { fps: 'FPS', delay: 'delay', sharpness: 'sharpness', battery: 'battery' }
const preview = ref(props.value)
watch(() => props.value, value => { preview.value = value })

function selectValue(event: Event) {
  const select = event.currentTarget as HTMLSelectElement
  const value = select.value
  // Roll back until the session accepts the edit, including host confirmation.
  select.value = String(props.value)
  emit('change', value)
}

function slide(event: Event) {
  preview.value = (event.currentTarget as HTMLInputElement).valueAsNumber
}

function commitRange(event: Event) {
  const input = event.currentTarget as HTMLInputElement
  const value = input.valueAsNumber
  input.value = String(props.value)
  preview.value = props.value
  emit('change', value)
}

function singleLine(text: string): string { return text.replace(/\s+/g, ' ').trim() }
</script>

<template>
  <div class="setting-row" :data-setting-key="setting.key">
    <div class="setting-copy">
      <label :id="`${controlId}-label`" :for="controlId" class="setting-label">{{ singleLine(setting.label) }}</label>
      <p v-if="setting.help" :id="`${controlId}-help`" class="setting-help">{{ singleLine(setting.help) }}</p>
      <div class="setting-tags">
        <span v-for="impact in setting.impact" :key="impact" class="impact-chip">{{ impactLabels[impact] }}</span>
        <span v-if="setting.scope === 'host'" class="host-chip">Everyone</span>
        <span class="applies-label">{{ appliesLabels[setting.applies ?? 'session'] }}</span>
      </div>
    </div>
    <button v-if="setting.type === 'bool'" :id="controlId" type="button" role="switch"
      class="switch-control" :aria-checked="value === true" :aria-labelledby="`${controlId}-label`"
      :aria-describedby="setting.help ? `${controlId}-help` : undefined" @click="emit('change', value !== true)">
      <span class="switch-track" aria-hidden="true"><span></span></span>
    </button>
    <select v-else-if="setting.type === 'enum'" :id="controlId" class="enum-control" :value="value"
      :aria-describedby="setting.help ? `${controlId}-help` : undefined" @change="selectValue">
      <option v-for="option in setting.options" :key="option.value" :value="option.value">{{ singleLine(option.label) }}</option>
    </select>
    <div v-else class="range-control">
      <output :for="controlId">{{ preview }}</output>
      <input :id="controlId" type="range" :min="setting.min" :max="setting.max" :step="setting.step"
        :value="preview" :aria-describedby="setting.help ? `${controlId}-help` : undefined"
        @input="slide" @change="commitRange" />
    </div>
  </div>
</template>

<style scoped>
.setting-row {
  min-height: 64px;
  padding: 10px 0;
  display: grid;
  grid-template-columns: minmax(0, 1fr) auto;
  align-items: center;
  gap: 12px;
  border-bottom: 1px solid var(--line);
}
.setting-row:last-child { border-bottom: 0; }
.setting-label { display: block; font-size: 15px; font-weight: 650; line-height: 1.3; }
.setting-help { color: var(--muted); font-size: 12px; line-height: 1.4; margin: 4px 0 0; }
.setting-tags { display: flex; align-items: center; flex-wrap: wrap; gap: 5px; margin-top: 6px; font-size: 11px; line-height: 1.25; }
.impact-chip, .host-chip { padding: 3px 7px; border-radius: 5px; color: #cae6e7; background: #30464e; }
.host-chip { color: #ffe1a7; background: #51442f; font-weight: 600; }
.applies-label { color: var(--muted); padding: 3px 0; }
.switch-control { border: 0; width: 50px; height: 44px; padding: 8px 0; background: transparent; display: grid; place-items: center; }
.switch-track { display: flex; align-items: center; width: 46px; height: 27px; padding: 3px; border-radius: 20px; background: #40535c; border: 1px solid #63747b; }
.switch-track span { display: block; width: 19px; aspect-ratio: 1; border-radius: 50%; background: #dce7e8; }
.switch-control[aria-checked="true"] .switch-track { justify-content: flex-end; background: #34745e; border-color: #80c9aa; }
.switch-control[aria-checked="true"] .switch-track span { background: #d6f8e7; }
.enum-control { min-height: 44px; width: 112px; border: 1px solid #526970; border-radius: 7px; padding: 0 7px; background: var(--raised); color: inherit; font-size: 13px; }
.range-control { display: grid; min-width: 112px; align-items: center; justify-items: end; }
.range-control output { font-size: 14px; font-variant-numeric: tabular-nums; font-weight: 650; line-height: 1; }
.range-control input { margin: 0; width: 112px; height: 44px; accent-color: var(--accent); cursor: pointer; }
@media (max-height: 440px) and (orientation: landscape) {
  .setting-row { padding-block: 8px; }
}
@media (max-width: 340px) {
  .setting-row { gap: 8px; }
  .enum-control, .range-control, .range-control input { width: 96px; min-width: 96px; }
}
</style>
