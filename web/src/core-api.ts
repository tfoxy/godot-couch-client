export type SettingValue = boolean | string | number
export type Settings = Readonly<Record<string, SettingValue>>

export const groups = ['performance', 'display', 'readability', 'controls', 'sound', 'advanced'] as const
export type SettingGroup = typeof groups[number]
export type Impact = 'fps' | 'delay' | 'sharpness' | 'battery'
export type Applies = 'live' | 'reconnect' | 'session'
export type SettingScope = 'device' | 'host' | 'seat'
/** The session minor a host and this client agreed on. A host that predates minors has none. */
export type SessionMinor = number

interface SettingBase {
  key: string
  label: string
  group?: SettingGroup
  impact?: Impact[]
  scope?: SettingScope
  applies?: Applies
  platforms?: ('native' | 'web')[]
  help?: string
  visibleWhen?: { key: string; equals: SettingValue }
}

export type Setting = SettingBase & (
  | { type: 'bool'; default: boolean }
  | { type: 'enum'; default: string; options: { value: string; label: string }[] }
  | { type: 'range'; default: number; min: number; max: number; step: number }
)

export interface Preset {
  id: string
  label: string
  hint?: string
  values: Settings
}

export interface SettingsManifest {
  settings: readonly Setting[]
  presets: readonly Preset[]
}

/** What a signed pack may declare. The seat scope and the readability group come only from a session profile. */
export type PackSetting = Setting & {
  scope?: Exclude<SettingScope, 'seat'>
  group?: Exclude<SettingGroup, 'readability'>
}

export interface WebPackManifest extends SettingsManifest {
  settings: readonly PackSetting[]
  format: 3
  game: string
  packId: string
  packVersion: string
  coreApi: { min: number; max: number }
}

export interface SettingsState {
  saved: Settings
  visible_keys: readonly string[]
  preset_ids: readonly string[]
}

export interface SettingsDelta {
  live: Settings
  reconnect: Settings
  session: Settings
}

export type SettingsResult =
  | ({ ok: true } & SettingsDelta)
  | { ok: false; needs_host_confirm: true; keys: string[] }
  | { ok: false; error: string }

export type MetricKey = 'fps' | 'network' | 'game' | 'input'
export type MetricLevel = 'good' | 'warn' | 'bad'
export interface Metric {
  state: MetricLevel | 'ready' | 'measuring' | 'unavailable' | null
  value: number | null
  p50: number | null
  p95: number | null
  n: number
  basis: 'presented' | 'drawn' | 'probe' | 'estimate' | null
}
export interface Health {
  link: MetricKey | null
  level: MetricLevel | 'unknown'
  reason: MetricKey | 'healthy' | 'unavailable'
  fix_ids: readonly string[]
}
export interface MetricsSnapshot {
  fps: Metric & { cap?: number | null }
  network: Metric
  game: Metric
  input: Metric
  health: Health
}
export type HealthHints = Partial<Record<MetricKey, readonly string[]>>
export type MetricsListener = (snapshot: MetricsSnapshot) => void

export interface CoreEvents {
  settings_changed: SettingsDelta
  metrics_changed: number
}
export type CoreListener<K extends keyof CoreEvents> = (event: CustomEvent<CoreEvents[K]>) => void

export interface CoreApi {
  readonly core_api: 2
  readonly shell_version: string
  readonly host_origin: string
  readonly player_name: string
  config(key: string, fallback?: string): string
  readonly settings: Settings
  safe_area(): DOMRectReadOnly
  set_keep_screen_on(on: boolean): void
  leave(reason: string): void
  log(text: string): void
  data_dir(name: string): string
  create_render_stream_view(options: Record<string, string>): HTMLElement | null
  readonly settings_manifest: SettingsManifest
  settings_state(): SettingsState
  change_settings(patch: Settings, confirm_host?: boolean): SettingsResult
  apply_preset(id: string, confirm_host?: boolean): SettingsResult
  apply_health_fix(id: string, confirm_host?: boolean): SettingsResult
  begin_reconnect(): Settings
  subscribe_metrics(surface: HTMLElement, listener: MetricsListener): number
  unsubscribe_metrics(id: number): void
  /** Call immediately before sending each probe. The shell records the monotonic send time. */
  track_ping(run: number, tick: number, main: boolean): void
  report_ping(run: number, tick: number, main: boolean, rtt_ms: number): void
  report_draw(run: number, t_us: number): void
  measure_tap(run: number, tap_us: number, send_us: number): unknown | null
  set_health_hints(hints: HealthHints): void
  addEventListener<K extends keyof CoreEvents>(type: K, listener: CoreListener<K>): void
  removeEventListener<K extends keyof CoreEvents>(type: K, listener: CoreListener<K>): void
}

// The shell uses this session boundary.
export interface CoreAdapter extends CoreApi {
  /** The values of a patch or preset that do something in this game now. */
  available(values: Settings): Settings
  dispose(): void
}

export interface WebPack {
  manifest: WebPackManifest
  mount(el: HTMLElement, api: CoreApi): () => void
}
