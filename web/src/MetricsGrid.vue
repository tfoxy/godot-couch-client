<script setup lang="ts">
import type { MetricKey, MetricsSnapshot } from './core-api'
import { formatMetricValue, metricReady, metricText } from './metric-display'

const props = defineProps<{ snapshot: MetricsSnapshot | null; detailed?: boolean }>()
const metrics: { key: MetricKey; label: string }[] = [
  { key: 'fps', label: 'FPS' }, { key: 'network', label: 'Network' },
  { key: 'game', label: 'Game' }, { key: 'input', label: 'Input' },
]
function metric(key: MetricKey) { return props.snapshot?.[key] }
function p95(key: MetricKey): string {
  const value = metric(key)
  return value && value.p95 !== null ? formatMetricValue(key, value, value.p95) : '—'
}
</script>

<template>
  <div class="metrics-grid" :class="{ detailed }" aria-label="Session performance">
    <div v-for="{ key, label } in metrics" :key="key" class="metric" :data-metric="key"
      :data-state="metric(key)?.state ?? 'measuring'">
      <div class="metric-label">{{ label }}</div>
      <div class="metric-reading" :class="{ ready: metricReady(metric(key)) }">
        {{ metricText(key, metric(key)) }}
        <small v-if="key === 'fps' && metricReady(metric(key)) && snapshot?.fps.cap != null">of {{ snapshot.fps.cap }}</small>
        <small v-else-if="key !== 'fps' && detailed && metricReady(metric(key)) && metric(key)?.p50 !== null">p50</small>
      </div>
      <div v-if="detailed && metricReady(metric(key))" class="metric-details">
        <span v-if="key !== 'fps'">p95 {{ p95(key) }}</span>
        <span>{{ metric(key)?.n }} samples</span>
      </div>
    </div>
  </div>
</template>

<style scoped>
.metrics-grid { display: grid; grid-template-columns: repeat(4, minmax(0, 1fr)); gap: 6px; }
.metric { min-width: 0; padding: 8px; border: 1px solid var(--line); border-radius: 8px; background: var(--raised); }
.metric-label { font-size: 11px; color: var(--muted); font-weight: 650; }
.metric-reading { margin-top: 4px; color: var(--muted); font-size: 12px; line-height: 1.25; overflow-wrap: anywhere; }
.metric-reading.ready { color: #e2eeeb; font-size: 19px; font-weight: 650; font-variant-numeric: tabular-nums; letter-spacing: -.025em; }
.metric[data-state="good"] .metric-reading { color: var(--accent); }
.metric[data-state="warn"] .metric-reading { color: #ffd394; }
.metric[data-state="bad"] .metric-reading { color: #ffb0a7; }
.metric-reading small { color: var(--muted); font-size: 10px; font-weight: 500; letter-spacing: 0; }
.metric-details { display: flex; flex-direction: column; gap: 2px; margin-top: 5px; color: var(--muted); font-size: 11px; font-variant-numeric: tabular-nums; }
@media (orientation: portrait), (max-width: 340px) {
  .metrics-grid { grid-template-columns: repeat(2, minmax(0, 1fr)); }
}
@media (max-height: 440px) and (orientation: landscape) {
  .metric { padding: 6px; }
  .metric-reading.ready { font-size: 17px; }
}
</style>
