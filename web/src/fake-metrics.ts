import type { Health, Metric, MetricKey, MetricLevel, MetricsListener, MetricsSnapshot } from './core-api'

const keys = ['fps', 'network', 'game', 'input'] as const

type SampleScript = { value: number; level: MetricLevel } | null
interface Scenario {
  metrics: Record<MetricKey, SampleScript>
  health: Omit<Health, 'fix_ids'>
  estimate?: boolean
  measuring?: boolean
}

const good: Scenario = {
  metrics: {
    fps: { value: 29, level: 'good' }, network: { value: 18, level: 'good' },
    game: { value: 12, level: 'good' }, input: { value: 74, level: 'good' },
  },
  health: { link: null, level: 'good', reason: 'Your session is running smoothly.' },
}

const scenarios = {
  good,
  'bad-network': {
    metrics: { ...good.metrics, network: { value: 132, level: 'bad' }, input: { value: 180, level: 'warn' } },
    health: { link: 'network', level: 'bad', reason: 'Your network is the slow link.' },
  },
  'slow-game': {
    metrics: { ...good.metrics, game: { value: 139, level: 'bad' }, input: { value: 191, level: 'warn' } },
    health: { link: 'game', level: 'bad', reason: 'The host game is slow to respond.' },
  },
  'low-fps': {
    metrics: { ...good.metrics, fps: { value: 16, level: 'bad' } },
    health: { link: 'fps', level: 'bad', reason: 'Your device is drawing frames slowly.' },
  },
  'input-estimate': { ...good, metrics: { ...good.metrics, input: { value: 85, level: 'good' } }, estimate: true },
  'input-unavailable': { ...good, metrics: { ...good.metrics, input: null } },
  measuring: { ...good, measuring: true },
} satisfies Record<string, Scenario>

export type MetricsScenario = keyof typeof scenarios

export function parseMetricsScenario(value: string | null): MetricsScenario {
  return value !== null && Object.hasOwn(scenarios, value) ? value as MetricsScenario : 'good'
}

interface Subscription {
  surface: HTMLElement
  listener: MetricsListener
  intersecting: boolean
}
interface Run {
  id: number
  timer: ReturnType<typeof setInterval>
  samples: Record<MetricKey, number[]>
  tick: number
}

// Deterministic fixture only. The real adapter will obtain snapshots from the shared core.
export class FakeMetricsFeed {
  private readonly scenario: Scenario
  private readonly subscriptions = new Map<number, Subscription>()
  private intersection: IntersectionObserver | null = null
  private mutations: MutationObserver | null = null
  private run: Run | null = null
  private nextSubscription = 0
  private nextRun = 0
  private disposed = false

  constructor(
    scenario: MetricsScenario,
    private readonly changed: (run: number) => void,
    private readonly fixes: (key: MetricKey) => readonly string[],
    private readonly fpsCap: () => number | null,
  ) {
    this.scenario = scenarios[scenario]
  }

  // Fixture diagnostics used by fake-clock tests to verify the inactive state.
  get state() {
    const run = this.run
    const samples = run ? keys.reduce((sum, key) => sum + run.samples[key].length, 0) : 0
    return { run: run?.id ?? 0, samples, subscriptions: this.subscriptions.size }
  }

  subscribe(surface: HTMLElement, listener: MetricsListener): number {
    if (this.disposed || !surface.isConnected) return 0
    const previous = [...this.subscriptions.values()].find(sub => sub.surface === surface)
    const id = ++this.nextSubscription
    this.subscriptions.set(id, { surface, listener, intersecting: previous?.intersecting ?? false })
    if (!this.intersection) this.watch()
    if (!previous) this.intersection!.observe(surface)
    this.reconcile()
    return id
  }

  unsubscribe(id: number): void {
    this.remove(id)
    this.reconcile()
  }

  private remove(id: number): void {
    const subscription = this.subscriptions.get(id)
    if (!subscription) return
    this.subscriptions.delete(id)
    if (![...this.subscriptions.values()].some(sub => sub.surface === subscription.surface)) {
      this.intersection?.unobserve(subscription.surface)
    }
  }

  private watch(): void {
    this.intersection = new IntersectionObserver((entries, observer) => {
      if (observer !== this.intersection) return
      for (const entry of entries) {
        for (const sub of this.subscriptions.values()) {
          if (sub.surface === entry.target) {
            sub.intersecting = entry.isIntersecting && entry.intersectionRect.width > 0 && entry.intersectionRect.height > 0
          }
        }
      }
      this.reconcile()
    }, { threshold: [0, Number.EPSILON] }) // Also report positive area changing to or from an edge touch.
    this.mutations = new MutationObserver(this.reconcile)
    this.mutations.observe(document, {
      childList: true, subtree: true, attributes: true, attributeFilter: ['class', 'style', 'hidden'],
    })
    document.addEventListener('visibilitychange', this.reconcile)
    window.addEventListener('resize', this.reconcile)
  }

  private unwatch(): void {
    this.intersection?.disconnect()
    this.mutations?.disconnect()
    this.intersection = null
    this.mutations = null
    document.removeEventListener('visibilitychange', this.reconcile)
    window.removeEventListener('resize', this.reconcile)
  }

  private visible(sub: Subscription): boolean {
    if (!sub.intersecting || !sub.surface.isConnected || document.visibilityState !== 'visible') return false
    // Intersection alone includes CSS-hidden boxes. Check the paint visibility too.
    for (let el: HTMLElement | null = sub.surface; el; el = el.parentElement) {
      const style = getComputedStyle(el)
      if (el.hidden || style.display === 'none' || style.visibility === 'hidden' || style.visibility === 'collapse' || style.opacity === '0') return false
    }
    return true
  }

  private reconcile = (): void => {
    for (const [id, sub] of this.subscriptions) {
      if (!sub.surface.isConnected) this.remove(id)
    }
    if (!this.subscriptions.size) this.unwatch()
    const visible = [...this.subscriptions.values()].some(sub => this.visible(sub))
    if (visible && !this.run) this.start()
    if (!visible) this.stop()
  }

  private start(): void {
    const id = ++this.nextRun
    this.run = {
      id, tick: 0, samples: { fps: [], network: [], game: [], input: [] },
      timer: setInterval(() => this.sample(id), 250),
    }
    this.changed(id)
    if (this.run?.id === id) this.publish(this.run)
  }

  private stop(): void {
    if (!this.run) return
    clearInterval(this.run.timer)
    this.run = null
    this.changed(0)
  }

  private sample(id: number): void {
    this.reconcile()
    const run = this.run
    if (!run || run.id !== id) return
    // One scripted observation per tick. All rolling samples belong to this run.
    if (!this.scenario.measuring || run.tick < 2) {
      const deviation = [0, 1, -1, 0, 2][run.tick % 5]
      for (const key of keys) {
        const script = this.scenario.metrics[key]
        if (!script) continue
        const samples = run.samples[key]
        samples.push(script.value + deviation)
        if (samples.length > 50) samples.shift()
      }
    }
    run.tick++
    this.publish(run)
  }

  private metric(key: MetricKey, run: Run): Metric {
    const script = this.scenario.metrics[key]
    if (!script) return { state: 'unavailable', value: null, p50: null, p95: null, n: 0, basis: null }
    const basis = key === 'fps' ? 'presented' : key === 'input' ? (this.scenario.estimate ? 'estimate' : 'presented') : 'probe'
    const n = run.samples[key].length
    if (n < 3) return { state: 'measuring', value: null, p50: null, p95: null, n, basis }
    if (key === 'fps') return { state: script.level, value: run.samples.fps[n - 1], p50: null, p95: null, n, basis }
    const sorted = [...run.samples[key]].sort((a, b) => a - b)
    const p50 = sorted[Math.ceil(n * 0.5) - 1]
    const p95 = n >= 20 ? sorted[Math.ceil(n * 0.95) - 1] : null
    return { state: script.level, value: p50, p50, p95, n, basis }
  }

  private publish(run: Run): void {
    const ready = run.samples.fps.length >= 3
    const health: Health = ready ? {
      ...this.scenario.health,
      fix_ids: this.scenario.health.link ? this.fixes(this.scenario.health.link) : [],
    } : { link: null, level: null, reason: 'Measuring session performance…', fix_ids: [] }
    const snapshot: MetricsSnapshot = {
      fps: { ...this.metric('fps', run), cap: this.fpsCap() }, network: this.metric('network', run),
      game: this.metric('game', run), input: this.metric('input', run), health,
    }
    for (const [id, sub] of [...this.subscriptions]) {
      if (this.run !== run) break
      if (this.subscriptions.has(id) && this.visible(sub)) sub.listener(snapshot)
    }
  }

  dispose(): void {
    this.disposed = true
    this.subscriptions.clear()
    this.unwatch()
    this.stop()
  }
}
