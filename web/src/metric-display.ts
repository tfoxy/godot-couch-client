import { numberText, t } from './i18n'
import type { Metric, MetricKey } from './core-api'

export function metricReady<T extends Metric>(metric: T | undefined): metric is T & { value: number } {
  return !!metric && metric.value !== null && metric.state !== 'measuring' && metric.state !== 'unavailable'
}

export function formatMetricValue(key: MetricKey, metric: Metric, value: number): string {
  const estimate = key === 'input' && metric.basis === 'estimate' ? '≈' : ''
  const reading = estimate + numberText(Math.round(value))
  return key === 'fps' ? reading : t('metrics.ms', { value: reading })
}

export function metricText(key: MetricKey, metric: Metric | undefined): string {
  if (!metric || metric.state === 'measuring') return t('metrics.measuring')
  if (metric.state === 'unavailable' || (metric.state === null && metric.value === null)) return t('metrics.unavailable')
  if (!metricReady(metric)) return t('metrics.unavailable')
  return formatMetricValue(key, metric, key === 'fps' ? metric.value : metric.p50 ?? metric.value)
}
