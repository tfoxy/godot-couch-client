import { ref, shallowRef } from 'vue'
import type { CoreAdapter, CoreListener, MetricsSnapshot } from './core-api'
import { whileShown } from './while-shown'

export function useMetrics(api: CoreAdapter) {
  const surface = ref<HTMLElement | null>(null)
  const snapshot = shallowRef<MetricsSnapshot | null>(null)
  let subscription = 0
  const changed: CoreListener<'metrics_changed'> = event => {
    if (event.detail === 0) snapshot.value = null
  }
  whileShown(() => {
    api.addEventListener('metrics_changed', changed)
    if (surface.value) subscription = api.subscribe_metrics(surface.value, value => { snapshot.value = value })
  }, () => {
    api.removeEventListener('metrics_changed', changed)
    api.unsubscribe_metrics(subscription)
    snapshot.value = null
  })
  return { surface, snapshot }
}
