<script setup lang="ts">
import { t } from './i18n'
import { computed } from 'vue'
import type { CoreAdapter } from './core-api'
import { metricReady, metricText } from './metric-display'
import { useMetrics } from './use-metrics'

const props = defineProps<{ api: CoreAdapter; open: boolean }>()
const emit = defineEmits<{ toggle: [] }>()
const { surface, snapshot } = useMetrics(props.api)
const fps = computed(() => {
  const metric = snapshot.value?.fps
  const text = metricText('fps', metric)
  return metricReady(metric) ? t('metrics.fps_ready', { value: text }) : t('metrics.fps_waiting', { value: text })
})
const input = computed(() => metricText('input', snapshot.value?.input))
defineExpose({ focus: () => surface.value?.focus({ preventScroll: true }) })
</script>

<template>
  <button ref="surface" type="button" class="stats-pill" :data-level="snapshot?.health.level"
    :aria-label="t('metrics.pill_label', { fps, input })" :aria-expanded="open" aria-controls="health-card"
    @click="emit('toggle')">
    <span class="health-dot" aria-hidden="true"></span>
    <span>{{ fps }}</span><span class="pill-divider" aria-hidden="true">·</span><span>{{ t('metrics.input_reading', { value: input }) }}</span>
  </button>
</template>

<style scoped>
.stats-pill {
  position: absolute;
  top: calc(env(safe-area-inset-top) + var(--size-touch) + var(--size-space-3));
  left: max(var(--size-space-3), env(safe-area-inset-left));
  z-index: 2;
  display: flex;
  align-items: center;
  gap: var(--size-space-2);
  min-height: var(--size-touch);
  padding: 0 var(--size-space-3);
  border-radius: var(--size-space-6);
  border: var(--size-hairline) solid var(--color-edge);
  background: var(--color-surface);
  font-size: var(--size-text-m);
  font-weight: 650;
  font-variant-numeric: tabular-nums;
}
.health-dot { width: var(--size-space-2); aspect-ratio: 1; border-radius: 50%; background: var(--color-muted); flex-shrink: 0; }
.stats-pill[data-level="good"] .health-dot { background: var(--color-accent); }
.stats-pill[data-level="warn"] .health-dot { background: var(--color-warn); }
.stats-pill[data-level="bad"] .health-dot { background: var(--color-danger); }
.pill-divider { color: var(--color-muted); }
.stats-pill:hover, .stats-pill[aria-expanded="true"] { background: var(--color-raised); }
@media (orientation: portrait) {
  .stats-pill { top: calc(max(var(--size-space-3), env(safe-area-inset-top)) + var(--size-touch) + var(--size-space-3)); }
}
</style>
