<script setup lang="ts">
import type { CoreAdapter } from './core-api'
import MetricsGrid from './MetricsGrid.vue'
import { useMetrics } from './use-metrics'

const props = defineProps<{ api: CoreAdapter }>()
const { surface, snapshot } = useMetrics(props.api)
</script>

<template>
  <section ref="surface" class="stats-strip" aria-label="Performance readout">
    <MetricsGrid :snapshot="snapshot" />
  </section>
</template>

<style scoped>
.stats-strip { padding-top: 12px; }
@media (max-height: 440px) and (orientation: landscape) {
  .stats-strip { padding-top: 8px; }
}
</style>
