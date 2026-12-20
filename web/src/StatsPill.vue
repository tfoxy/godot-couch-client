<script setup lang="ts">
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
  return metricReady(metric) ? `${text} FPS` : `FPS ${text}`
})
const input = computed(() => metricText('input', snapshot.value?.input))
defineExpose({ focus: () => surface.value?.focus({ preventScroll: true }) })
</script>

<template>
  <button ref="surface" type="button" class="stats-pill" :data-level="snapshot?.health.level"
    :aria-label="`Connection health, ${fps}, Input ${input}`" :aria-expanded="open" aria-controls="health-card"
    @click="emit('toggle')">
    <span class="health-dot" aria-hidden="true"></span>
    <span>{{ fps }}</span><span class="pill-divider" aria-hidden="true">·</span><span>Input {{ input }}</span>
  </button>
</template>

<style scoped>
.stats-pill {
  position: absolute;
  top: max(52px, calc(env(safe-area-inset-top) + 52px));
  left: max(14px, env(safe-area-inset-left));
  z-index: 2;
  display: flex;
  align-items: center;
  gap: 7px;
  min-height: 44px;
  padding: 0 13px;
  border-radius: 24px;
  border: 1px solid #657d82;
  background: #14262df5;
  font-size: 13px;
  font-weight: 650;
  font-variant-numeric: tabular-nums;
}
.health-dot { width: 9px; aspect-ratio: 1; border-radius: 50%; background: var(--muted); flex-shrink: 0; }
.stats-pill[data-level="good"] .health-dot { background: var(--accent); }
.stats-pill[data-level="warn"] .health-dot { background: #ffd394; }
.stats-pill[data-level="bad"] .health-dot { background: #ffb0a7; }
.pill-divider { color: var(--muted); }
.stats-pill:hover, .stats-pill[aria-expanded="true"] { background: #28414a; }
@media (orientation: portrait) {
  .stats-pill { top: calc(max(14px, env(safe-area-inset-top)) + 52px); }
}
</style>
