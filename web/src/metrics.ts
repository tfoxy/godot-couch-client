import type { MetricsListener, MetricsSnapshot } from './core-api'
import { sampleFixture, type MetricsScenario } from './fixture-metrics'
import type { WasmSession } from './wasm-session'

function nowUs(): number { return Math.round(performance.now() * 1000) }

interface Subscription {
  surface: HTMLElement
  listener: MetricsListener
  intersecting: boolean
}
interface Run {
  id: number
  timer: ReturnType<typeof setInterval>
  tick: number
  frame: number
}

export class MetricsFeed {
  private readonly subscriptions = new Map<number, Subscription>()
  private intersection: IntersectionObserver | null = null
  private mutations: MutationObserver | null = null
  private run: Run | null = null
  private nextSubscription = 0
  private nextRun = 0
  private disposed = false

  constructor(
    private readonly session: WasmSession,
    private readonly changed: (run: number) => void,
    private readonly fpsCap: () => number | null,
    private readonly scenario?: MetricsScenario,
    private readonly unavailable: readonly ('network' | 'game' | 'input')[] = [],
  ) {}

  get state() {
    const { buffers, retained } = this.disposed
      ? { buffers: 0, retained: 0 }
      : this.session.require<{ buffers: number; retained: number }>('footprint', {})
    return { run: this.run?.id ?? 0, buffers, samples: retained, subscriptions: this.subscriptions.size }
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
    this.session.require('metrics_start', {
      run: id, t_us: this.scenario ? 0 : nowUs(), frame_basis: this.scenario ? 'presented' : 'drawn',
    })
    this.run = {
      id, tick: 0, frame: 0,
      timer: setInterval(() => this.sample(id), 250),
    }
    this.changed(id)
    if (this.run?.id === id) this.publish(this.run)
  }

  private stop(): void {
    if (!this.run) return
    clearInterval(this.run.timer)
    this.session.require('metrics_stop', { run: this.run.id })
    this.run = null
    this.changed(0)
  }

  reportDraw(run: number, t_us: number): void {
    if (this.run?.id !== run || this.scenario) return
    this.session.require('report_frame', { run, t_us, frame_id: ++this.run.frame, basis: 'drawn' })
  }

  trackPing(run: number, tick: number, main: boolean): void {
    if (this.run?.id !== run || this.scenario) return
    this.session.require('track_ping', { run, t_us: nowUs(), tick, variant: main ? 'main' : 'plain' })
  }

  reportPing(run: number, tick: number, main: boolean, rtt_ms: number): void {
    if (this.run?.id !== run || this.scenario) return
    this.session.require('report_ping', { run, t_us: nowUs(), tick, variant: main ? 'main' : 'plain', rtt_ms })
  }

  private sample(id: number): void {
    this.reconcile()
    const run = this.run
    if (!run || run.id !== id) return
    run.tick++
    this.publish(run)
  }

  private publish(run: Run): void {
    const t_us = this.scenario ? sampleFixture(this.session, this.scenario, run.id, run.tick) : nowUs()
    const cap = this.fpsCap()
    const { fps, network, game, input, health } = this.session.require<MetricsSnapshot>('metrics_snapshot', {
      run: run.id, t_us, caps: { display: null, client: cap, host: null }, idle: false,
    })
    const snapshot: MetricsSnapshot = { fps: { ...fps, cap }, network, game, input, health }
    for (const key of this.unavailable) snapshot[key] = { ...snapshot[key], state: 'unavailable', basis: null }
    if (this.scenario === 'input-unavailable') {
      snapshot.input = { ...input, state: 'unavailable', basis: null }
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
