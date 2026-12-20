import type {
  CoreAdapter, CoreEvents, CoreListener, HealthHints, MetricKey, MetricsListener, Preset,
  Setting, Settings, SettingsDelta, SettingsManifest, SettingsResult, SettingsState,
  SettingValue,
} from './core-api'
import { FakeMetricsFeed, type MetricsScenario } from './fake-metrics'

export function supportsWeb(setting: Setting): boolean {
  return !setting.platforms || setting.platforms.includes('web')
}

type RangeSetting = Extract<Setting, { type: 'range' }>

function rangeTicks(setting: RangeSetting, value: number): number {
  const offset = value - setting.min
  return Number.isFinite(offset) ? offset / setting.step : value / setting.step - setting.min / setting.step
}

function validValue(setting: Setting, value: unknown): value is SettingValue {
  switch (setting.type) {
    case 'bool': return typeof value === 'boolean'
    case 'enum': return setting.options.some(option => option.value === value)
    case 'range': {
      if (typeof value !== 'number' || !Number.isFinite(value) || value < setting.min || value > setting.max) return false
      const ticks = rangeTicks(setting, value)
      const nearest = Math.round(ticks)
      const maxTicks = rangeTicks(setting, setting.max)
      const lastTick = Math.abs(maxTicks - Math.round(maxTicks)) <= 1e-9 ? Math.round(maxTicks) : Math.floor(maxTicks)
      if (!Number.isFinite(ticks) || nearest < 0 || nearest > lastTick) return false
      if (Math.abs(ticks - nearest) <= 1e-9) return true
      const offset = nearest * setting.step
      const stepped = Number.isFinite(offset) ? setting.min + offset : (nearest + setting.min / setting.step) * setting.step
      const candidate = Math.min(setting.max, Math.max(setting.min, stepped))
      const tolerance = Math.min(Math.max(Math.abs(value), Math.abs(setting.min)) * 4 * Number.EPSILON, setting.step * 0.001)
      return Math.abs(value - candidate) <= tolerance
    }
  }
}

function matches(setting: Setting, a: SettingValue, b: SettingValue): boolean {
  if (setting.type === 'range' && typeof a === 'number' && typeof b === 'number') {
    return Math.round(rangeTicks(setting, a)) === Math.round(rangeTicks(setting, b))
  }
  return a === b
}

// Temporary resolver for trusted, bundled fixture manifests. The shared core owns schema validation.
export class FakeCoreAdapter implements CoreAdapter {
  readonly core_api = 2 as const
  readonly shell_version = '0.1.0'
  readonly host_origin = ''
  readonly player_name = 'Couch player'
  private readonly events = new EventTarget()
  private readonly definitions: Map<string, Setting>
  private readonly webPresets = new Map<string, Settings>()
  private saved: Record<string, SettingValue> = {}
  private effective: Record<string, SettingValue>
  private wakeLock: WakeLockSentinel | null = null
  private wakeLockPending = false
  private keepScreenOn = false
  private readonly metrics: FakeMetricsFeed
  private healthHints: HealthHints = {}

  constructor(
    readonly settings_manifest: SettingsManifest,
    saved: Readonly<Record<string, unknown>> = {},
    private readonly onLeave: (reason: string) => void = () => {},
    scenario: MetricsScenario = 'good',
  ) {
    this.metrics = new FakeMetricsFeed(scenario, run => this.emit('metrics_changed', run), key => this.healthFixes(key), () => {
      const rate = this.effective.refresh_rate
      return typeof rate === 'number' && rate > 0 ? rate : null
    })
    this.definitions = new Map(settings_manifest.settings.filter(supportsWeb).map(setting => [setting.key, setting]))
    for (const [key, setting] of this.definitions) {
      const value = saved[key]
      this.saved[key] = validValue(setting, value) ? value : setting.default
    }
    this.effective = { ...this.saved }
    for (const preset of settings_manifest.presets) {
      const webValues = this.platformValues(preset)
      if (Object.keys(webValues).length) this.webPresets.set(preset.id, webValues)
    }
  }

  private platformValues(preset: Preset): Settings {
    return Object.fromEntries(Object.entries(preset.values).filter(([key]) => this.definitions.has(key)))
  }

  get settings(): Settings { return { ...this.effective } }

  settings_state(): SettingsState {
    const visible = new Set<string>()
    for (const [key, setting] of this.definitions) {
      const condition = setting.visibleWhen
      if (!condition || (visible.has(condition.key) && matches(this.definitions.get(condition.key)!, this.saved[condition.key], condition.equals))) {
        visible.add(key)
      }
    }
    const preset_ids = [...this.webPresets].filter(([, values]) =>
      Object.entries(values).every(([key, value]) => matches(this.definitions.get(key)!, this.saved[key], value)),
    ).map(([id]) => id)
    return { saved: { ...this.saved }, visible_keys: [...visible], preset_ids }
  }

  private pending(): Pick<SettingsDelta, 'reconnect' | 'session'> {
    const reconnect: Record<string, SettingValue> = {}
    const session: Record<string, SettingValue> = {}
    for (const [key, setting] of this.definitions) {
      if (matches(setting, this.saved[key], this.effective[key])) continue
      if (setting.applies === 'reconnect') reconnect[key] = this.saved[key]
      if (!setting.applies || setting.applies === 'session') session[key] = this.saved[key]
    }
    return { reconnect, session }
  }

  change_settings(patch: Settings, confirm_host = false): SettingsResult {
    const hostKeys: string[] = []
    for (const [key, value] of Object.entries(patch)) {
      const setting = this.definitions.get(key)
      if (!setting || !validValue(setting, value)) return { ok: false, error: `Invalid setting: ${key}` }
      if (setting.scope === 'host') hostKeys.push(key)
    }
    if (hostKeys.length && !confirm_host) return { ok: false, needs_host_confirm: true, keys: hostKeys }

    const live: Record<string, SettingValue> = {}
    let changed = false
    for (const [key, value] of Object.entries(patch)) {
      const setting = this.definitions.get(key)!
      if (matches(setting, this.saved[key], value)) continue
      changed = true
      this.saved[key] = value
      if (setting.applies === 'live') {
        this.effective[key] = value
        live[key] = value
      }
    }
    const delta = { live, ...this.pending() }
    if (changed) this.emit('settings_changed', delta)
    return { ok: true, ...delta }
  }

  apply_preset(id: string, confirm_host = false): SettingsResult {
    const values = this.webPresets.get(id)
    return values ? this.change_settings(values, confirm_host) : { ok: false, error: `Unknown preset: ${id}` }
  }

  begin_reconnect(): Settings {
    const { reconnect } = this.pending()
    Object.assign(this.effective, reconnect)
    return reconnect
  }

  private emit<K extends keyof CoreEvents>(type: K, detail: CoreEvents[K]): void {
    this.events.dispatchEvent(new CustomEvent(type, { detail }))
  }

  addEventListener<K extends keyof CoreEvents>(type: K, listener: CoreListener<K>): void {
    this.events.addEventListener(type, listener as EventListener)
  }

  removeEventListener<K extends keyof CoreEvents>(type: K, listener: CoreListener<K>): void {
    this.events.removeEventListener(type, listener as EventListener)
  }

  config(_key: string, fallback = ''): string { return fallback }
  safe_area(): DOMRectReadOnly { return new DOMRectReadOnly(0, 0, window.innerWidth, window.innerHeight) }
  private onVisibilityChange = (): void => {
    if (this.keepScreenOn && document.visibilityState === 'visible') this.set_keep_screen_on(true)
  }

  set_keep_screen_on(on: boolean): void {
    this.keepScreenOn = on
    if (!on) {
      document.removeEventListener('visibilitychange', this.onVisibilityChange)
      void this.wakeLock?.release().catch(() => {})
      this.wakeLock = null
      return
    }
    document.addEventListener('visibilitychange', this.onVisibilityChange)
    if (!navigator.wakeLock || document.visibilityState !== 'visible' || this.wakeLockPending ||
      (this.wakeLock && !this.wakeLock.released)) return

    this.wakeLockPending = true
    void navigator.wakeLock.request('screen').then(lock => {
      this.wakeLockPending = false
      if (!this.keepScreenOn || document.visibilityState !== 'visible' || (this.wakeLock && !this.wakeLock.released)) {
        void lock.release().catch(() => {})
        return
      }
      this.wakeLock = lock
      lock.addEventListener('release', () => {
        if (this.wakeLock === lock) this.wakeLock = null
      }, { once: true })
    }).catch(() => { this.wakeLockPending = false })
  }
  leave(reason: string): void {
    this.dispose()
    this.onLeave(reason)
  }
  log(text: string): void { console.info(`[pack] ${text}`) }
  data_dir(_name: string): string { return '' }
  create_render_stream_view(_options: Record<string, string>): HTMLElement { return document.createElement('div') }

  get metricsState() { return this.metrics.state }
  subscribe_metrics(surface: HTMLElement, listener: MetricsListener): number {
    return this.metrics.subscribe(surface, listener)
  }
  unsubscribe_metrics(id: number): void { this.metrics.unsubscribe(id) }

  // The bundled fixture supplies scripted samples; live reports belong to the real adapter.
  report_ping(_run: number, _tick: number, _main: boolean, _rtt_ms: number): void {}
  report_draw(_run: number, _t_us: number): void {}
  measure_tap(_run: number, _tap_us: number, _send_us: number): null { return null }
  set_health_hints(hints: HealthHints): void {
    this.healthHints = {}
    for (const key of ['fps', 'network', 'game', 'input'] as const) {
      this.healthHints[key] = [...new Set((hints[key] ?? []).filter(id => this.webPresets.has(id)))]
    }
  }

  private healthFixes(key: MetricKey): readonly string[] {
    const visible = new Set(this.settings_state().visible_keys)
    return (this.healthHints[key] ?? []).filter(id => {
      const values = this.webPresets.get(id)!
      return Object.keys(values).some(setting => visible.has(setting)) &&
        Object.entries(values).some(([key, value]) => !matches(this.definitions.get(key)!, value, this.effective[key]))
    })
  }

  dispose(): void {
    this.metrics.dispose()
    this.set_keep_screen_on(false)
  }
}
