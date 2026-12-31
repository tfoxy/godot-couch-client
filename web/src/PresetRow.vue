<script setup lang="ts">
import { t } from './i18n'
import { computed, ref, watch } from 'vue'
import type { Preset } from './core-api'
import { segmented } from './choice-rule'
import ChoiceControl from './ChoiceControl.vue'
import type { Kind } from './setting-kinds'

const props = defineProps<{
  presets: readonly Preset[]; active: readonly string[]; current?: string; kind?: Kind; selected: boolean; describedby?: string
  /** The mark the row can carry, whichever preset it shows: the control's form must not follow it. */
  mark?: string
  /** Presets that cannot be applied now. */
  refused: readonly string[]
}>()
const emit = defineEmits<{ apply: [id: string]; select: []; focused: [id?: string]; stepping: [on: boolean] }>()
const options = computed(() => props.presets.map(preset => ({
  value: preset.id, label: preset.label, disabled: props.refused.includes(preset.id),
})))
const stepper = computed(() => props.presets.length > 1 && !segmented(props.presets.map(preset => preset.label)))
// A stepper shows one preset, also when its segments only lack the room.
const choice = ref<InstanceType<typeof ChoiceControl> | null>(null)
watch(() => choice.value?.stepping ?? stepper.value, on => emit('stepping', on), { immediate: true })

function focusIn(event: FocusEvent) {
  emit('select')
  emit('focused', (event.target as HTMLElement).closest<HTMLElement>('button[data-preset-id]')?.dataset.presetId)
}
function focusOut(event: FocusEvent) {
  if (!(event.currentTarget as HTMLElement).contains(event.relatedTarget as Node | null)) emit('focused')
}
</script>

<template>
  <div class="preset-row" :class="{ selected }" data-row="presets" :data-selected="selected || undefined"
    @click="emit('select')" @focusin="focusIn" @focusout="focusOut">
    <div class="preset-copy">
      <span id="presets-label" class="preset-label">{{ t('settings.preset') }}</span>
      <span v-if="kind?.marked" class="kind-mark">{{ kind.name }}</span>
    </div>
    <div class="preset-control">
      <ChoiceControl ref="choice" preset :options="options" :selected="active" :current="current" :stepper="stepper" labelledby="presets-label"
        :describedby="describedby" :label="t('settings.preset')" :mark="mark" @choose="emit('apply', $event)" />
    </div>
  </div>
</template>

<style scoped>
.preset-row { display: flex; flex-wrap: wrap; align-items: center; column-gap: var(--size-space-3); min-height: var(--size-row); padding: 0 var(--size-space-3); box-shadow: inset 0 calc(-1 * var(--size-hairline)) var(--color-line); }
.preset-row.selected { background: var(--color-raised); }
.preset-copy { display: flex; flex: 1 1 calc(var(--size-text-l) * 5); flex-wrap: wrap; align-items: center; gap: var(--size-space-2); min-width: 0; padding-block: var(--size-space-1); }
.preset-label { font-size: var(--size-text-m); font-weight: 550; }
.kind-mark { padding: 0 var(--size-space-2); border-radius: var(--size-radius-mark); background: var(--color-all-seats-back); color: var(--color-all-seats); font-size: var(--size-text-s); }
.preset-control { display: flex; flex-wrap: wrap; align-items: center; justify-content: flex-end; gap: var(--size-space-2); max-width: 100%; margin-left: auto; font-size: var(--size-text-m); }
</style>
