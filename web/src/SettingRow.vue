<script setup lang="ts">
import { computed, onBeforeUnmount, onDeactivated, ref, watch } from 'vue'
import type { Setting, SettingValue } from './core-api'
import type { PanelSetting } from './panel-pages'
import { segmented } from './choice-rule'
import ChoiceControl from './ChoiceControl.vue'
import { lastTick, rangeText, sameValue, settingKind, tickOf, tickValue } from './setting-kinds'

const props = defineProps<{
  setting: PanelSetting; value: SettingValue; selected: boolean; describedby?: string; disabled?: boolean; sideways?: boolean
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
let cancelledPress = false
let pause: number | undefined
watch(() => props.value, value => { if (!edited && !held) preview.value = value })

type Range = Extract<Setting, { type: 'range' }>
function fraction(range: Range, value: number) {
  const span = range.max - range.min
  if (!span) return 0
  return Number.isFinite(span) ? (value - range.min) / span
    : (value / 2 - range.min / 2) / (range.max / 2 - range.min / 2)
}
const fill = computed(() => props.setting.type === 'range' ? `${100 * fraction(props.setting, Number(preview.value))}%` : '0%')

// The native range recognises a horizontal page gesture, even under a CSS turn.
// Own those touch and pen presses.
let drag: {
  id: number; x: number; y: number; start: number; span: number; offset: number
  direction?: 'range' | 'scroll'; scroll?: HTMLElement; scrollStart: number; frame: number
} | undefined

function show(value: number) {
  stopPause()
  edited = true
  preview.value = value
  if (slider.value) slider.value.value = String(value)
}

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

function nativeValue(event: Event, done: boolean) {
  const input = event.currentTarget as HTMLInputElement
  if (cancelledPress) {
    input.value = String(preview.value)
    return
  }
  if (done) commit(input.valueAsNumber)
  else show(input.valueAsNumber)
}

function release() {
  if (cancelledPress) return
  held = false
  if (edited) commit(preview.value)
  else preview.value = props.value
}

function abandon() {
  held = edited = false
  stopPause()
  preview.value = props.value
  if (slider.value) slider.value.value = String(props.value)
}

function releaseCapture() {
  const id = drag?.id
  if (drag) cancelAnimationFrame(drag.frame)
  drag = undefined
  if (id !== undefined && slider.value?.hasPointerCapture(id)) slider.value.releasePointerCapture(id)
}

function cancelDrag() {
  releaseCapture()
  abandon()
}

function dragValue(event: PointerEvent, final = false) {
  if (!drag || drag.id !== event.pointerId || props.setting.type !== 'range') return
  const dx = Math.abs(event.clientX - drag.x), dy = Math.abs(event.clientY - drag.y)
  if (!drag.direction && Math.max(dx, dy) >= 8) {
    drag.direction = dx > dy ? 'scroll' : 'range'
    if (drag.direction === 'scroll') {
      abandon()
      drag.scroll = slider.value?.closest<HTMLElement>('.settings-scroll') ?? undefined
      drag.scrollStart = drag.scroll?.scrollTop ?? 0
    }
  }
  if (drag.direction === 'scroll') {
    // Native touch handling is disabled on the range, so scroll the list here.
    const { scroll, scrollStart, x } = drag
    if (scroll) {
      const top = scrollStart + event.clientX - x
      cancelAnimationFrame(drag.frame)
      if (final) scroll.scrollTop = top
      else drag.frame = requestAnimationFrame(() => { scroll.scrollTop = top })
    }
    return
  }
  const at = Math.min(1, Math.max(0, (event.clientY - drag.start - drag.offset) / drag.span))
  const range = props.setting
  show(tickValue(range, tickOf(range, range.min * (1 - at) + range.max * at)))
}

function press(event: PointerEvent) {
  const manual = props.sideways && (event.pointerType === 'touch' || event.pointerType === 'pen') && props.setting.type === 'range'
  if (drag) {
    if (manual) event.preventDefault()
    return
  }
  if (manual && (!event.isPrimary || props.disabled || event.button !== 0)) return
  cancelledPress = false
  held = true
  if (!manual || props.setting.type !== 'range') return
  event.preventDefault()
  const input = event.currentTarget as HTMLInputElement
  const box = input.getBoundingClientRect()
  const thumb = parseFloat(getComputedStyle(input).getPropertyValue('--size-slider-thumb')) * box.height / input.clientWidth
  const start = box.top + thumb / 2, span = Math.max(1, box.height - thumb)
  const distance = event.clientY - (start + fraction(props.setting, Number(preview.value)) * span)
  drag = { id: event.pointerId, x: event.clientX, y: event.clientY, start, span,
    offset: Math.abs(distance) <= thumb / 2 ? distance : 0, scrollStart: 0, frame: 0 }
  input.setPointerCapture(event.pointerId)
  dragValue(event)
}

function lift(event: PointerEvent) {
  if (drag?.id === event.pointerId) {
    event.preventDefault()
    dragValue(event, true)
    const across = drag.direction === 'scroll'
    releaseCapture()
    if (!across) {
      commit(preview.value)
      slider.value?.focus({ preventScroll: true })
    }
  } else if (!drag) release()
}

function pointerCancelled(event: PointerEvent) {
  if (drag?.id === event.pointerId) cancelDrag()
  else if (!drag && event.type === 'pointercancel') abandon()
}

function touchStarted(event: TouchEvent) {
  // Cancel native range handling and compatibility mouse events at the start.
  if (props.sideways && !props.disabled) event.preventDefault()
}

function sliderKey(event: KeyboardEvent) {
  const setting = props.setting
  if (setting.type !== 'range' || props.disabled) return
  // Escape closes the panel without a question: a number that would need one is dropped.
  if (!drag && event.key === 'Escape') {
    if (!edited) return
    if (kind.value?.marked && !sameValue(setting, preview.value, props.value)) abandon()
    else commit(preview.value)
    return
  }
  if (!drag && event.key === 'Enter') {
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
  if (drag) return
  cancelledPress = false
  stopPause()
  edited = true
  preview.value = tickValue(setting, Math.min(Math.max(next, 0), last))
  pause = window.setTimeout(() => commit(preview.value), KEY_PAUSE_MS)
}

function leftRow(event: FocusEvent) {
  const row = event.currentTarget as HTMLElement
  if (pause !== undefined && !row.contains(event.relatedTarget as Node | null)) commit(preview.value)
}
watch(() => props.sideways, () => {
  if (held || drag) {
    // Native range events may still arrive from a contact that began before the turn.
    cancelledPress = true
    cancelDrag()
  }
}, { flush: 'sync' })
watch(() => props.disabled, disabled => { if (disabled && drag) cancelDrag() })
onBeforeUnmount(cancelDrag)
// A kept panel opens again without an edit that its closing cut off.
onDeactivated(cancelDrag)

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
          :class="{ sideways }" :style="sideways ? { '--range-fill': fill } : undefined"
          :aria-labelledby="labelId" :aria-describedby="describedby" :disabled="disabled" @input="nativeValue($event, false)"
          @change="nativeValue($event, true)" @keydown="sliderKey" @pointerdown="press" @pointermove="dragValue" @pointerup="lift"
          @pointercancel="pointerCancelled" @lostpointercapture="pointerCancelled" @touchstart="touchStarted" />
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
.range-control input.sideways {
  appearance: none; --range-ink: var(--color-accent); padding: 0; border: 0;
  background: linear-gradient(to right, var(--range-ink) var(--range-fill), var(--color-edge) var(--range-fill))
    center / calc(100% - var(--size-slider-thumb)) var(--size-slider-track) no-repeat;
}
.range-control input.sideways:not(:disabled) { touch-action: none; }
/* Keep the drawn thumb size and the hit mapping consistent in every engine. */
.range-control input.sideways:disabled { --range-ink: var(--color-muted); }
.range-control input.sideways::-webkit-slider-thumb { appearance: none; width: var(--size-slider-thumb); height: var(--size-slider-thumb); border-radius: 50%; background: var(--range-ink); }
.range-control input.sideways::-moz-range-thumb { width: var(--size-slider-thumb); height: var(--size-slider-thumb); border: 0; border-radius: 50%; background: var(--range-ink); }
.range-control input.sideways::-moz-range-track, .range-control input.sideways::-moz-range-progress { background: transparent; }
.switch-control:disabled, .range-control input:disabled { cursor: default; }
.switch-control:disabled .switch-track { border-color: var(--color-line); }
.switch-control:disabled .switch-track span { background: var(--color-muted); }
.switch-control[aria-checked="true"]:disabled .switch-track { background: var(--color-muted); }
.switch-control[aria-checked="true"]:disabled .switch-track span { background: var(--color-on-accent); }
.setting-row:has(:disabled) .setting-label, .setting-row:has(:disabled) output { color: var(--color-muted); }
</style>
