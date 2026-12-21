import { createApp } from 'vue'
import { createRenderStreamClient, type RenderStreamClientOptions } from '@scenewire/render-stream-client'
import type { Core } from '../core'
import type { Settings, SettingsManifest } from './core-api'
import type { SessionHost, Descriptor } from './session-host'
import type { SessionProfile } from './session-profile'
import { attachInput } from './session-input'
import { WasmCoreAdapter } from './wasm-core'
import App from './App.vue'

const manifest: SettingsManifest = {
  settings: [
    { key: 'refresh_rate', label: 'Host frame limit', type: 'range', min: 4, max: 60, step: 1, default: 60,
      scope: 'host', applies: 'live', help: 'Maximum frames per second for everyone on this host.' },
    { key: 'keep_awake', label: 'Keep screen on', type: 'bool', default: false, group: 'display', applies: 'live' },
  ],
  presets: [],
}

export function streamView(core: Core, host: SessionHost, anchor: string, descriptor: Descriptor,
  displayedRevision: number, dispatch: (event: object, bind?: (id: number) => void) => void,
  ready: () => void, canSample: () => boolean, profile: SessionProfile | undefined,
  fallback: () => void, disablePrediction: () => void, switchSeat: (id: string) => void) {
  const options = host.receiverOptions(descriptor)
  const lifetime = new AbortController()
  const { signal } = lifetime
  const root = document.createElement('div')
  const canvas = document.createElement('canvas')
  canvas.className = 'stream'
  canvas.tabIndex = -1
  let allowed = false
  let submitted = false
  let blocked = false
  let focused = document.hasFocus()
  let run = 0
  const observer: NonNullable<RenderStreamClientOptions['pacingObserver']> = {}
  const client = createRenderStreamClient({
    ...options, canvas, pacingObserver: observer,
    extensions: profile ? [profile.receiver] : undefined,
    onStatus(status) {
      if (['failed', 'ended', 'reconnecting'].includes(status.kind))
        queueMicrotask(() => dispatch({ type: 'disconnect' }))
    },
    onPresentation(size) {
      if (signal.aborted) return
      if (submitted || size.some((n, index) => n !== descriptor.presentation[index])) {
        queueMicrotask(() => dispatch({ type: 'disconnect' }))
        return
      }
      submitted = true
      dispatch({ type: 'submitted', displayedRevision })
      if (signal.aborted) return
      ready()
      root.style.visibility = ''
      refresh()
    },
    onInputPresented(id, _seq, tap, present, basis) {
      if (run && run === id) api.reportTap(id, tap, present, basis)
    },
  })
  function send(action: object, bind?: (id: number) => void, tapMs?: number) {
    const inputEcho = descriptor.inputEcho && run && tapMs !== undefined ? client.nextTapEcho?.(tapMs) : null
    dispatch({ type: 'input', displayedRevision, action, inputEcho: inputEcho ?? undefined }, bind)
  }
  profile?.attach({ canvas, presentation: descriptor.presentation, send, fallback, disablePrediction, switchSeat })
  const input = attachInput(canvas, client, (action, tapMs) => send(action, undefined, tapMs), signal, canSample, profile)
  function refresh() { input(submitted && allowed && !blocked && focused && !document.hidden) }
  document.addEventListener('visibilitychange', refresh, { signal })
  window.addEventListener('blur', () => { focused = false; refresh() }, { signal })
  window.addEventListener('focus', () => { focused = true; refresh() }, { signal })
  if (profile) {
    const resized = () => profile?.cancel('resize')
    window.addEventListener('resize', resized, { signal })
    document.addEventListener('fullscreenchange', resized, { signal })
  }

  function mountControls() {
    const adapter = new WasmCoreAdapter(core, profile?.definition ?? manifest, {},
      () => dispatch({ type: 'leave' }), undefined, {
        hostAccess: () => allowed, inputEcho: descriptor.inputEcho === true, profile: profile?.session,
      })
    adapter.addEventListener('metrics_changed', ({ detail }) => {
      run = detail
      observer.onPresent = run ? ({ tMs }) => adapter.report_draw(run, Math.round(tMs * 1000)) : undefined
      if (descriptor.inputEcho) client.setInputEcho?.(run)
    })
    adapter.addEventListener('settings_changed', ({ detail: { live } }) => {
      if (profile) {
        const values = Object.fromEntries(profile.definition.settings
          .filter(s => s.scope === 'host' && Object.hasOwn(live, s.key))
          .map(s => [s.key, live[s.key]]))
        if (allowed && Object.keys(values).length) dispatch({ type: 'settings', values })
        return
      }
      if (typeof live.keep_awake === 'boolean') adapter.set_keep_screen_on(live.keep_awake)
      if (allowed && typeof live.refresh_rate === 'number')
        dispatch({ type: 'settings', values: { refreshRate: live.refresh_rate } })
    })
    const app = createApp(App, { api: adapter, profile, anchor,
      onBlocked(value: boolean) { blocked = value; refresh() } })
    app.mount(root)
    root.querySelector('.pack-view')!.append(canvas)
    return { adapter, app }
  }
  root.style.visibility = 'hidden'
  document.body.append(root)
  let { adapter: api, app } = mountControls()
  function dispose() {
    lifetime.abort()
    app.unmount()
    client.dispose()
    root.remove()
  }
  try { client.connect() } catch (error) { dispose(); throw error }
  return {
    dispose,
    fallback() {
      if (!profile || signal.aborted) return
      app.unmount()
      profile = undefined
      blocked = false
      ;({ adapter: api, app } = mountControls())
      refresh()
    },
    access(value: boolean) {
      allowed = value
      if (!allowed) input(false, false)
      refresh()
    },
    settings(values: Settings) {
      if (profile) api.acceptHostSettings(values)
      else if (typeof values.refreshRate === 'number') api.acceptHostRate(values.refreshRate)
    },
  }
}
