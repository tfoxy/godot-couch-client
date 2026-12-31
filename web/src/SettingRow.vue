<script setup lang="ts">
import { computed, onBeforeUnmount, onDeactivated, ref, watch } from 'vue'
import type { SettingValue } from './core-api'
import type { PanelSetting } from './panel-pages'
import { segmented } from './choice-rule'
import ChoiceControl from './ChoiceControl.vue'
import { lastTick, rangeText, sameValue, settingKind, tickOf, tickValue } from './setting-kinds'

const props = defineProps<{
  setting: PanelSetting; value: SettingValue; selected: boolean; describedby?: string; disabled?: boolean
}>()
const emit = defineEmits<{ change: [value: SettingValue]; select: [] }>()
const labelId = computed(() => `setting-${props.setting.key}-label`)
const kind = computed(() => settingKind(props.setting))
const options = computed(() => props.setting.type === 'enum'
  ? props.setting.options.map(option => ({ value: option.value, label: singleLine(option.label), disabled: props.disabled })) : [])
const stepper = computed(() => !segmented(options.value.map(option => option.label)))

// A slider's number while it is being edited. A drag commits on release, and
// keys commit after a pause. An incoming value never replaces either.
const KEY_PAUSE_MS = 600
const slider = ref<HTMLInputElement | null>(null)
const preview = ref(props.value)
let edited = false
let held = false
let pause: number | undefined
watch(() => props.value, value => { if (!edited && !held) preview.value = value })

function stopPause() {
  window.clearTimeout(pause)
  pause = undefined
}

/** Ends the edit. The slider shows the saved value until the change is taken. */
function commit(value: SettingValue) {
  stopPause()
  // A change event ends a drag even when no release reaches the slider.
  edited = held = false
  preview.value = props.value
  if (slider.value) slider.value.value = String(props.value)
  if (props.setting.type === 'range' && !props.disabled && !sameValue(props.setting, value, props.value)) emit('change', value)
}

function slide(event: Event) {
  stopPause()
  edited = true
  preview.value = (event.currentTarget as HTMLInputElement).valueAsNumber
}

function release() {
  held = false
  if (edited) commit(preview.value)
  else preview.value = props.value
}

function abandon() {
  held = edited = false
  stopPause()
  preview.value = props.value
}

function sliderKey(event: KeyboardEvent) {
  const setting = props.setting
  if (setting.type !== 'range' || props.disabled) return
  // Escape closes the panel without a question: a number that would need one is dropped.
  if (event.key === 'Escape') {
    if (!edited) return
    if (kind.value?.marked && !sameValue(setting, preview.value, props.value)) abandon()
    else commit(preview.value)
    return
  }
  if (event.key === 'Enter') {
    if (!edited) return
    // The dialog takes focus on Cancel: the same key must not press it.
    event.preventDefault()
    commit(preview.value)
    return
  }
  const last = lastTick(setting)
  const page = Math.max(1, Math.round(last / 10))
  const at = tickOf(setting, Number(preview.value))
  const next = {
    ArrowLeft: at - 1, ArrowDown: at - 1, ArrowRight: at + 1, ArrowUp: at + 1,
    PageDown: at - page, PageUp: at + page, Home: 0, End: last,
  }[event.key]
  if (next === undefined) return
  event.preventDefault()
  stopPause()
  edited = true
  preview.value = tickValue(setting, Math.min(Math.max(next, 0), last))
  pause = window.setTimeout(() => commit(preview.value), KEY_PAUSE_MS)
}

function leftRow(event: FocusEvent) {
  const row = event.currentTarget as HTMLElement
  if (pause !== undefined && !row.contains(event.relatedTarget as Node | null)) commit(preview.value)
}
onBeforeUnmount(stopPause)
// A kept panel opens again without an edit that its closing cut off.
onDeactivated(abandon)

function choose(value: string) {
  if (value !== props.value) emit('change', value)
}

function singleLine(text: string): string { return text.replace(/\s+/g, ' ').trim() }
</script>

<template>
  <div class="setting-row" :class="{ selected }" :data-setting-key="setting.key" :data-selected="selected || undefined"
    @click="emit('select')" @focusin="emit('select')" @focusout="leftRow">
    <a v-if="setting.type === 'link'" class="setting-label" :href="setting.href" target="_self"
      tabindex="0" :aria-describedby="describedby">{{ setting.label }}</a>
    <div v-else class="setting-copy">
      <span :id="labelId" class="setting-label">{{ singleLine(setting.label) }}</span>
      <span v-if="kind?.marked" class="kind-mark">{{ kind.name }}</span>
    </div>
    <div v-if="setting.type !== 'link'" class="setting-control" :class="{ 'player-field': setting.type === 'text' }">
      <button v-if="setting.type === 'bool'" type="button" role="switch" class="switch-control"
        :aria-checked="value === true" :aria-labelledby="labelId" :aria-describedby="describedby" :disabled="disabled"
        @click="emit('change', value !== true)">
        <span class="switch-track" aria-hidden="true"><span></span></span>
      </button>
      <ChoiceControl v-else-if="setting.type === 'enum'" :options="options" :selected="[String(value)]" :stepper="stepper"
        :labelledby="labelId" :describedby="describedby" :label="singleLine(setting.label)"
        :mark="kind?.marked ? kind.name : undefined" @choose="choose" />
      <input v-else-if="setting.type === 'text'" type="text" :value="value" autocomplete="nickname" maxlength="64"
        :aria-labelledby="labelId" :aria-describedby="describedby"
        @input="emit('change', ($event.target as HTMLInputElement).value)" />
      <div v-else class="range-control">
        <output>{{ rangeText(setting, Number(preview)) }}</output>
        <input ref="slider" type="range" :min="setting.min" :max="setting.max" :step="setting.step" :value="preview"
          :aria-labelledby="labelId" :aria-describedby="describedby" :disabled="disabled" @input="slide"
          @change="commit(($event.currentTarget as HTMLInputElement).valueAsNumber)" @keydown="sliderKey"
          @pointerdown="held = true" @pointerup="release" @pointercancel="abandon" />
      </div>
    </div>
  </div>
</template>

<style scoped>
/* The divider is drawn inside the row, so a row is 44 high with its 44-unit control. */
.setting-row { display: flex; flex-wrap: wrap; align-items: center; column-gap: var(--size-space-3); min-height: var(--size-row); padding: 0 var(--size-space-3); box-shadow: inset 0 calc(-1 * var(--size-hairline)) var(--color-line); }
.setting-row.selected { background: var(--color-raised); }
/* The basis follows the text size, so large text moves the control below. */
.setting-copy { display: flex; flex: 1 1 calc(var(--size-text-l) * 8); flex-wrap: wrap; align-items: center; gap: var(--size-space-2); min-width: 0; padding-block: var(--size-space-1); }
.setting-label { font-size: var(--size-text-m); font-weight: 550; overflow-wrap: anywhere; }
a.setting-label { display: flex; align-items: center; width: 100%; min-height: var(--size-touch); color: var(--color-accent); }
.kind-mark { padding: 0 var(--size-space-2); border-radius: var(--size-radius-mark); background: var(--color-all-seats-back); color: var(--color-all-seats); font-size: var(--size-text-s); }
.setting-control { display: flex; flex-wrap: wrap; align-items: center; justify-content: flex-end; gap: var(--size-space-2); min-width: 0; max-width: 100%; margin-left: auto; font-size: var(--size-text-m); }
.player-field { flex-basis: 100%; padding-bottom: var(--size-space-1); }
.player-field input { width: 100%; min-width: 0; min-height: var(--size-touch); padding: var(--size-space-2);
  border-radius: var(--size-radius-s); border: var(--size-hairline) solid var(--color-edge); background: var(--color-surface);
  color: var(--color-text); font-size: var(--size-text-l); }
.player-field input:focus-visible { outline-offset: calc(-1 * var(--size-focus)); }
.switch-control { display: grid; place-items: center; min-width: var(--size-touch); min-height: var(--size-touch); padding: 0; border: 0; background: transparent; }
.switch-track { display: flex; align-items: center; width: var(--size-switch-width); height: var(--size-switch-height); padding: 0 var(--size-space-1); border: var(--size-hairline) solid var(--color-edge); border-radius: var(--size-switch-height); background: var(--color-surface); }
.switch-track span { display: block; width: var(--size-switch-knob); height: var(--size-switch-knob); border-radius: 50%; background: var(--color-text); }
.switch-control[aria-checked="true"] .switch-track { justify-content: flex-end; background: var(--color-accent); border-color: var(--color-accent); }
.switch-control[aria-checked="true"] .switch-track span { background: var(--color-on-accent); }
/* A long number takes its own line above the slider, and wraps where it must. */
.range-control { display: flex; flex-wrap: wrap; align-items: center; justify-content: flex-end; gap: var(--size-space-2); min-width: 0; max-width: 100%; }
.range-control output { min-width: 0; font-variant-numeric: tabular-nums; overflow-wrap: anywhere; }
.range-control input { width: var(--size-slider); max-width: 100%; height: var(--size-touch); margin: 0; accent-color: var(--color-accent); cursor: pointer; }
.switch-control:disabled, .range-control input:disabled { cursor: default; }
.switch-control:disabled .switch-track { border-color: var(--color-line); }
.switch-control:disabled .switch-track span { background: var(--color-muted); }
.switch-control[aria-checked="true"]:disabled .switch-track { background: var(--color-muted); }
.switch-control[aria-checked="true"]:disabled .switch-track span { background: var(--color-on-accent); }
.setting-row:has(:disabled) .setting-label, .setting-row:has(:disabled) output { color: var(--color-muted); }
</style>
