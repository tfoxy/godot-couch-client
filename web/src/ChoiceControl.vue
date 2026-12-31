<script setup lang="ts">
import { t } from './i18n'
import { computed, inject, nextTick, onBeforeUnmount, onMounted, ref, watch } from 'vue'
import PanelIcon from './PanelIcon.vue'

// Segments for a short list while they fit on one line beside the row's label, a
// stepper that stops at the ends otherwise. A control that goes below the label
// in either form, as with large text, has the whole line.
const props = defineProps<{
  options: { value: string; label: string; disabled?: boolean }[]
  selected: readonly string[]
  stepper: boolean
  preset?: boolean
  /** Which of several selected choices a stepper shows; else the first. */
  current?: string
  labelledby: string
  describedby?: string
  /** The row's label, and the mark beside it if it can carry one. */
  label: string
  mark?: string
}>()
const emit = defineEmits<{ choose: [value: string] }>()
const index = computed(() => {
  const held = props.current !== undefined && props.selected.includes(props.current)
    ? props.options.findIndex(option => option.value === props.current) : -1
  return held >= 0 ? held : props.options.findIndex(option => props.selected.includes(option.value))
})
const shown = computed(() => props.options[index.value])
// The nearest choice each way that can be used. A stepper that shows none has
// nothing before it.
const before = computed(() => props.options.slice(0, Math.max(index.value, 0)).reverse().find(option => !option.disabled))
const after = computed(() => props.options.slice(index.value + 1).find(option => !option.disabled))
const unusable = computed(() => props.options.every(option => option.disabled))

// The segments' own width is read from a hidden copy, which stays while the
// stepper shows, so that more room brings them back.
const root = ref<HTMLElement | null>(null)
const widths = ref<HTMLElement | null>(null)
const beside = ref<HTMLElement | null>(null)
const crowded = ref(false)
const measures = computed(() => !props.stepper && props.options.length > 1)
const stepping = computed(() => props.stepper || (measures.value && crowded.value))
defineExpose({ stepping })
function fit() {
  const row = root.value?.closest<HTMLElement>('.setting-row, .preset-row')
  // A row on another page has no width to judge by.
  if (!widths.value || !beside.value || !row?.clientWidth) return
  const size = (value: string) => parseFloat(value) || 0
  const style = getComputedStyle(row)
  const room = row.clientWidth - size(style.paddingLeft) - size(style.paddingRight)
  // The row keeps the control beside the label while both fit: the label's
  // basis, or its text where that is longer.
  const copy = row.querySelector('.setting-copy, .preset-copy')
  const taken = Math.max(copy ? size(getComputedStyle(copy).flexBasis) : 0, beside.value.offsetWidth) + size(style.columnGap)
  const segments = widths.value.offsetWidth
  const items = [...widths.value.querySelectorAll<HTMLElement>('.segment-width')]
  // "Custom" is left out: the form must not change with the value.
  // A stepper is two arrows around the longest of the labels.
  const stepper = 2 * size(items[0] ? getComputedStyle(items[0]).minWidth : '') +
    2 * size(getComputedStyle(root.value!).columnGap) + Math.max(0, ...items.map(item => item.offsetWidth))
  crowded.value = taken + segments > room && (taken + stepper <= room || segments > room)
}
let observer: ResizeObserver | undefined
let frame = 0
// The panel also asks for this before it decides its pages.
const panelFits = inject<Set<() => void> | null>('choice-fits', null)
onMounted(() => {
  panelFits?.add(fit)
  fit()
  const row = root.value?.closest('.setting-row, .preset-row')
  if (typeof ResizeObserver === 'undefined' || !widths.value || !row) return
  observer = new ResizeObserver(() => {
    cancelAnimationFrame(frame)
    frame = requestAnimationFrame(fit)
  })
  observer.observe(row)
  observer.observe(widths.value)
  if (beside.value) observer.observe(beside.value)
})
onBeforeUnmount(() => {
  panelFits?.delete(fit)
  cancelAnimationFrame(frame)
  observer?.disconnect()
})
// Focus stays in the control when one form replaces the other.
watch(stepping, async () => {
  if (!root.value?.contains(document.activeElement)) return
  await nextTick()
  const target = root.value?.querySelector<HTMLElement>('[aria-pressed="true"]:not(:disabled)')
    ?? root.value?.querySelector<HTMLElement>('button:not(:disabled):not([aria-disabled="true"])')
  target?.focus({ preventScroll: true })
})

function step(next: { value: string } | undefined) {
  if (next) emit('choose', next.value)
}
</script>

<template>
  <div ref="root" class="choice">
    <div v-if="stepping" class="stepper" role="group" :aria-labelledby="labelledby">
      <button type="button" :aria-label="t('common.previous')" :aria-describedby="describedby" :aria-disabled="!before"
        :disabled="unusable" @click="step(before)">
        <PanelIcon name="left" />
      </button>
      <output aria-live="polite" :data-preset-id="preset ? shown?.value : undefined">{{ shown?.label ?? t('settings.custom') }}</output>
      <button type="button" :aria-label="t('common.next')" :aria-describedby="describedby" :aria-disabled="!after"
        :disabled="unusable" @click="step(after)">
        <PanelIcon name="right" />
      </button>
    </div>
    <template v-else>
      <div class="segments" role="group" :aria-labelledby="labelledby">
        <button v-for="option in options" :key="option.value" type="button" :aria-pressed="selected.includes(option.value)"
          :data-preset-id="preset ? option.value : undefined" :data-value="option.value" :aria-describedby="describedby"
          :disabled="option.disabled" @click="emit('choose', option.value)"><span>{{ option.label }}</span></button>
      </div>
      <span v-if="preset && !selected.length" class="custom">{{ t('settings.custom') }}</span>
    </template>
    <template v-if="measures">
      <div class="segment-measure" aria-hidden="true">
        <div ref="widths"><span v-for="option in options" :key="option.value" class="segment-width" :data-label="option.label"></span></div>
      </div>
      <div class="beside-measure" aria-hidden="true">
        <div ref="beside">
          <span class="label-width" :data-label="label"></span>
          <span v-if="mark" class="mark-width" :data-label="mark"></span>
        </div>
      </div>
    </template>
  </div>
</template>

<style scoped>
button { min-width: var(--size-touch); min-height: var(--size-touch); padding: 0; border: 0; background: transparent; }
.choice { position: relative; display: flex; flex-wrap: wrap; align-items: center; justify-content: flex-end; gap: var(--size-space-2); max-width: 100%; min-width: 0; }
/* Segments touch. Their box is drawn inside the touch target, top and bottom. */
.segments { display: flex; justify-content: flex-end; min-width: 0; }
.segments button { display: flex; padding-block: var(--size-space-1); }
.segments button:focus-visible { outline: 0; }
.segments span { display: grid; flex: 1; place-items: center; padding: 0 var(--size-space-3); border: var(--size-hairline) solid var(--color-edge); overflow-wrap: anywhere; }
.segments button + button, .segment-width + .segment-width { margin-left: calc(-1 * var(--size-hairline)); }
.segment-measure, .beside-measure { position: absolute; top: 0; right: 0; left: 0; height: 0; overflow: hidden; visibility: hidden; }
.segment-measure div, .beside-measure div { display: flex; width: max-content; }
.segment-measure span, .beside-measure span { white-space: nowrap; text-align: center; }
.segment-measure span::before, .beside-measure span::before { content: attr(data-label); }
.segment-width { min-width: var(--size-touch); padding: 0 var(--size-space-3); border: var(--size-hairline) solid transparent; }
/* As the row draws them. */
.beside-measure div { column-gap: var(--size-space-2); }
.label-width { font-size: var(--size-text-m); font-weight: 550; }
.mark-width { padding: 0 var(--size-space-2); font-size: var(--size-text-s); }
.segments button:first-child span { border-radius: var(--size-radius-s) 0 0 var(--size-radius-s); }
.segments button:last-child span { border-radius: 0 var(--size-radius-s) var(--size-radius-s) 0; }
.segments button:only-child span { border-radius: var(--size-radius-s); }
.segments button[aria-pressed="true"] span { position: relative; background: var(--color-accent); border-color: var(--color-accent); color: var(--color-on-accent); }
.segments button:focus-visible span { outline: var(--size-focus) solid var(--color-accent); outline-offset: calc(-1 * var(--size-focus)); }
.segments button[aria-pressed="true"]:focus-visible span { outline-color: var(--color-on-accent); }
.stepper { display: flex; align-items: center; gap: var(--size-space-2); min-width: 0; }
.stepper button { display: grid; flex: none; place-items: center; color: var(--color-accent); }
.stepper button[aria-disabled="true"], .stepper button:disabled { color: var(--color-muted); cursor: default; }
.stepper output { min-width: var(--size-touch); text-align: center; overflow-wrap: anywhere; }
button:disabled { cursor: default; }
.segments button:disabled span { border-color: var(--color-line); color: var(--color-muted); }
.segments button[aria-pressed="true"]:disabled span { background: var(--color-muted); border-color: var(--color-muted); color: var(--color-on-accent); }
.custom { color: var(--color-muted); }
</style>
