<script setup lang="ts">
import { numberText, plural, t } from './i18n'
import type { MetricKey, MetricsSnapshot } from './core-api'
import { formatMetricValue, metricReady, metricText } from './metric-display'

const props = defineProps<{ snapshot: MetricsSnapshot | null; detailed?: boolean }>()
const metrics: { key: MetricKey; label: string }[] = [
  { key: 'fps', label: t('metrics.fps') }, { key: 'network', label: t('metrics.network') },
  { key: 'game', label: t('common.game') }, { key: 'input', label: t('metrics.input') },
]
function metric(key: MetricKey) { return props.snapshot?.[key] }
function p95(key: MetricKey): string {
  const value = metric(key)
  return value && value.p95 !== null ? formatMetricValue(key, value, value.p95) : '—'
}
</script>

<template>
  <div class="metrics-grid" :class="{ detailed }" :aria-label="t('metrics.title')">
    <div v-for="{ key, label } in metrics" :key="key" class="metric" :data-metric="key"
      :data-state="metric(key)?.state ?? 'measuring'">
      <div class="metric-label">{{ label }}</div>
      <div class="metric-reading" :class="{ ready: metricReady(metric(key)) }">
        {{ metricText(key, metric(key)) }}
        <small v-if="key === 'fps' && metricReady(metric(key)) && snapshot?.fps.cap != null">{{ t('metrics.of_cap', { count: numberText(snapshot.fps.cap) }) }}</small>
        <small v-else-if="key !== 'fps' && detailed && metricReady(metric(key)) && metric(key)?.p50 !== null">{{ t('metrics.p50') }}</small>
      </div>
      <div v-if="detailed && metricReady(metric(key))" class="metric-details">
        <span v-if="key !== 'fps'">{{ t('metrics.p95', { value: p95(key) }) }}</span>
        <span>{{ plural('metrics.samples', metric(key)!.n) }}</span>
      </div>
    </div>
  </div>
</template>

<style scoped>
.metrics-grid { display: grid; grid-template-columns: repeat(4, minmax(0, 1fr)); gap: var(--size-space-2); }
.metric { min-width: 0; padding: var(--size-space-2); border: var(--size-hairline) solid var(--color-line); border-radius: var(--size-radius-s); background: var(--color-raised); }
.metric-label { font-size: var(--size-text-s); color: var(--color-muted); font-weight: 650; }
.metric-reading { margin-top: var(--size-space-1); color: var(--color-muted); font-size: var(--size-text-s); line-height: 1.25; overflow-wrap: anywhere; }
.metric-reading.ready { color: var(--color-text); font-size: var(--size-text-xl); font-weight: 650; font-variant-numeric: tabular-nums; }
.metric[data-state="good"] .metric-reading { color: var(--color-accent); }
.metric[data-state="warn"] .metric-reading { color: var(--color-warn); }
.metric[data-state="bad"] .metric-reading { color: var(--color-danger); }
.metric-reading small { color: var(--color-muted); font-size: var(--size-text-s); font-weight: 500; }
.metric-details { display: flex; flex-direction: column; margin-top: var(--size-space-1); color: var(--color-muted); font-size: var(--size-text-s); font-variant-numeric: tabular-nums; }
@container picture (orientation: portrait) or (max-width: 340px) {
  .metrics-grid { grid-template-columns: repeat(2, minmax(0, 1fr)); }
}
@container picture (max-height: 440px) and (orientation: landscape) {
  .metric { padding: var(--size-space-1); }
  .metric-reading.ready { font-size: var(--size-text-l); }
}
</style>
