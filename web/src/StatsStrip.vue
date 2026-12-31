<script setup lang="ts">
import { t } from './i18n'
import { computed } from 'vue'
import type { CoreAdapter, Metric, MetricKey } from './core-api'
import { metricReady, metricText } from './metric-display'
import { useMetrics } from './use-metrics'

const props = defineProps<{ api: CoreAdapter }>()
const { surface, snapshot } = useMetrics(props.api)
const labels: Record<MetricKey, string> = { fps: t('metrics.fps'), network: t('metrics.network'), game: t('common.game'), input: t('metrics.input') }
const metrics = computed(() => (Object.keys(labels) as MetricKey[])
  .map(key => ({ key, label: labels[key], metric: snapshot.value?.[key] })))
// One word for the line until a first number arrives.
const waiting = computed(() => !metrics.value.some(item => metricReady(item.metric)) &&
  metrics.value.some(item => item.metric?.state !== 'unavailable'))

function reading(key: MetricKey, metric: Metric | undefined): string {
  return metricReady(metric) ? metricText(key, metric) : '—'
}
</script>

<template>
  <!-- A metric that will not come reads as a dash, so that the line stays one line. -->
  <section ref="surface" class="stats-strip" :aria-label="t('metrics.readout')">
    <span v-if="waiting">{{ t('metrics.measuring') }}</span>
    <template v-else>
      <span v-for="{ key, label, metric } in metrics" :key="key" class="metric" :data-metric="key"
        :data-state="metric?.state ?? 'measuring'"><span class="metric-label">{{ label }}</span> <template v-if="metric?.state === 'unavailable'"><b aria-hidden="true">—</b><span class="visually-hidden">{{ t('metrics.unavailable') }}</span></template><b v-else>{{ reading(key, metric) }}</b></span>
    </template>
  </section>
</template>

<style scoped>
.visually-hidden { position: absolute; width: 0; height: 0; overflow: hidden; clip-path: inset(50%); white-space: nowrap; }
.stats-strip { display: flex; flex-wrap: wrap; align-items: center; column-gap: var(--size-space-3); min-height: var(--size-bar); color: var(--color-muted); font-size: var(--size-text-s); font-variant-numeric: tabular-nums; }
b { color: var(--color-accent); font-weight: 650; }
.metric[data-state="warn"] b { color: var(--color-warn); }
.metric[data-state="bad"] b { color: var(--color-danger); }
.metric[data-state="measuring"] b, .metric[data-state="unavailable"] b { color: var(--color-muted); }
</style>
