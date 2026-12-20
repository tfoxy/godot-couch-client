import type { Metric, MetricKey } from './core-api'

export function metricReady<T extends Metric>(metric: T | undefined): metric is T & { value: number } {
  return !!metric && metric.n >= 3 && metric.value !== null && metric.state !== 'measuring' && metric.state !== 'unavailable'
}

export function formatMetricValue(key: MetricKey, metric: Metric, value: number): string {
  const estimate = key === 'input' && metric.basis === 'estimate' ? '≈' : ''
  return `${estimate}${Math.round(value)}${key === 'fps' ? '' : ' ms'}`
}

export function metricText(key: MetricKey, metric: Metric | undefined): string {
  if (!metric || metric.state === 'measuring') return 'Measuring…'
  if (metric.state === 'unavailable' || (metric.state === null && metric.value === null)) return 'Unavailable'
  if (metric.n < 3) return 'Measuring…'
  if (!metricReady(metric)) return 'Unavailable'
  return formatMetricValue(key, metric, key === 'fps' ? metric.value : metric.p50 ?? metric.value)
}
