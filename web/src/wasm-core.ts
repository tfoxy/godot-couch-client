import type { Core } from '../core'
import type {
  CoreAdapter, CoreEvents, CoreListener, HealthHints, MetricsListener, Settings,
  SettingsManifest, SettingsResult, SettingsState,
} from './core-api'
import type { MetricsScenario } from './fixture-metrics'
import { MetricsFeed } from './metrics'
import type { SessionProfile } from './session-profile'
import { changesHost, namedSettings, sentToHost } from './setting-kinds'
import { WasmSession } from './wasm-session'

type SessionState = SettingsState & { effective: Settings }

export class WasmCoreAdapter implements CoreAdapter {
  readonly core_api = 2 as const
  readonly shell_version = '0.1.0'
  readonly host_origin = ''
  readonly player_name = 'Couch player'
  private readonly events = new EventTarget()
  private readonly session: WasmSession
  private state: SessionState
  private readonly metrics: MetricsFeed
  private disposed = false
  private wakeLock: WakeLockSentinel | null = null
  private wakeLockPending = false
  private keepScreenOn = false

  constructor(
    core: Core,
    readonly settings_manifest: SettingsManifest,
    saved: Readonly<Record<string, unknown>> = {},
    private readonly onLeave: (reason: string) => void = () => {},
    scenario?: MetricsScenario,
    private readonly stream?: {
      hostAccess: () => boolean; inputEcho: boolean; profile?: WasmSession
      /** What a session profile keeps of the player's choices. */
      player?: Pick<SessionProfile, 'available' | 'chosen'>
    },
  ) {
    this.session = stream?.profile ?? new WasmSession(core)
    try {
      const { settings, presets } = settings_manifest
      // profile_start already validated and started these settings. Another
      // settings_start would detach movement and the current choice grant.
      this.state = stream?.profile ? this.session.require<SessionState>('settings_state', {})
        : this.session.require<SessionState>('settings_start', {
          format: 3, platform: 'web', settings, presets, saved,
        })
      this.metrics = new MetricsFeed(this.session, run => this.emit('metrics_changed', run), () => {
        const rate = this.state.effective.refresh_rate
        return typeof rate === 'number' && rate > 0 ? rate : null
      }, scenario, stream && (stream.inputEcho ? ['network', 'game'] : ['network', 'game', 'input']))
    } catch (error) {
      if (!this.stream?.profile) this.session.free()
      throw error
    }
  }

  get settings(): Settings { return { ...this.state.effective } }

  settings_state(): SettingsState {
    const { saved, visible_keys, preset_ids } = this.state
    return { saved: { ...saved }, visible_keys: [...visible_keys], preset_ids: [...preset_ids] }
  }

  change_settings(patch: Settings, confirm_host = false): SettingsResult {
    if (this.refused(patch)) return this.viewOnly()
    return this.edit('change', { patch, confirm_host }, patch)
  }

  apply_preset(id: string, confirm_host = false): SettingsResult {
    const values = this.presetValues(id)
    if (this.refused(this.available(values))) return this.viewOnly()
    return this.edit('apply_preset', { id, confirm_host }, values)
  }

  apply_health_fix(id: string, confirm_host = false): SettingsResult {
    const values = this.presetValues(id)
    if (this.refused(this.available(values))) return this.viewOnly()
    return this.edit('apply_health_fix', { id, confirm_host }, values)
  }

  available(values: Settings): Settings {
    return this.stream?.player?.available(values) ?? values
  }

  /** The core took a record of the host: show what it holds now. */
  reload(): void {
    this.state = this.session.require<SessionState>('settings_state', {})
    this.emit('settings_changed', { live: {}, reconnect: {}, session: {} })
  }

  private presetValues(id: string): Settings {
    return this.settings_manifest.presets.find(item => item.id === id)?.values ?? {}
  }

  private refused(patch: Settings): boolean {
    return !!this.stream && !this.stream.hostAccess() &&
      changesHost(this.settings_manifest.settings, this.state.saved, patch)
  }

  private viewOnly(): SettingsResult {
    return { ok: false, error: 'Host settings are unavailable while you have view-only access.' }
  }

  private edit(method: 'change' | 'apply_preset' | 'apply_health_fix', input: object,
    values: Settings): SettingsResult {
    const result = this.session.call<SettingsResult>(method, input)
    if ('error' in result) return { ok: false, error: result.error }
    if (!result.ok) return result
    // Also a value that was already so is the player's choice.
    this.stream?.player?.chosen(values)
    const previous = this.state.saved
    this.state = this.session.require<SessionState>('settings_state', {})
    if (Object.keys(previous).some(key => previous[key] !== this.state.saved[key])) {
      const { live, reconnect, session } = result
      this.emit('settings_changed', { live, reconnect, session })
    }
    return result
  }

  begin_reconnect(): Settings {
    const { reconnect } = this.session.require<{ reconnect: Settings }>('begin_reconnect', {})
    this.state = this.session.require<SessionState>('settings_state', {})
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

  track_ping(run: number, tick: number, main: boolean): void {
    this.metrics.trackPing(run, tick, main)
  }
  report_ping(run: number, tick: number, main: boolean, rtt_ms: number): void {
    this.metrics.reportPing(run, tick, main, rtt_ms)
  }
  report_draw(run: number, t_us: number): void { this.metrics.reportDraw(run, t_us) }
  reportTap(run: number, tap_us: number, t_us: number, basis: 'presented' | 'estimate'): void {
    this.session.require('report_tap', { run, tap_us, t_us, basis })
  }

  acceptHostRate(rate: number): void { this.acceptHostSettings({ refresh_rate: rate }) }

  acceptHostSettings(values: Settings): void {
    // The core refuses a whole patch that names a setting of another platform.
    const patch = Object.fromEntries(namedSettings(this.settings_manifest.settings, values)
      .filter(s => sentToHost(s) && this.state.effective[s.key] !== values[s.key])
      .map(s => [s.key, values[s.key]]))
    if (!Object.keys(patch).length) return
    const result = this.session.require<SettingsResult>('change', { patch, confirm_host: true })
    if (!result.ok) return
    this.state = this.session.require<SessionState>('settings_state', {})
    this.emit('settings_changed', { live: {}, reconnect: {}, session: {} })
  }
  measure_tap(_run: number, _tap_us: number, _send_us: number): null { return null }
  set_health_hints(hints: HealthHints): void {
    this.session.require('set_health_hints', { hints })
  }

  dispose(): void {
    if (this.disposed) return
    this.disposed = true
    this.metrics.dispose()
    this.set_keep_screen_on(false)
    if (!this.stream?.profile) this.session.free()
  }
}
