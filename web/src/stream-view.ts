import { createApp } from 'vue'
import { createRenderStreamClient, type RenderStreamClientOptions } from '@scenewire/render-stream-client'
import type { Core } from '../core'
import type { Settings, SettingsManifest } from './core-api'
import type { SessionHost, Descriptor } from './session-host'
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
  displayedRevision: number, dispatch: (event: object) => void, ready: () => void, canSample: () => boolean) {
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
  const api = new WasmCoreAdapter(core, manifest, {}, () => dispatch({ type: 'leave' }), undefined, {
    hostAccess: () => allowed, inputEcho: descriptor.inputEcho === true,
  })
  const input = attachInput(canvas, client, (action, tapMs) => {
    const inputEcho = descriptor.inputEcho && run && tapMs !== undefined ? client.nextTapEcho?.(tapMs) : null
    dispatch({ type: 'input', displayedRevision, action, inputEcho: inputEcho ?? undefined })
  }, signal, canSample)
  function refresh() { input(submitted && allowed && !blocked && focused && !document.hidden) }
  document.addEventListener('visibilitychange', refresh, { signal })
  window.addEventListener('blur', () => { focused = false; refresh() }, { signal })
  window.addEventListener('focus', () => { focused = true; refresh() }, { signal })

  api.addEventListener('metrics_changed', ({ detail }) => {
    run = detail
    observer.onPresent = run ? ({ tMs }) => api.report_draw(run, Math.round(tMs * 1000)) : undefined
    if (descriptor.inputEcho) client.setInputEcho?.(run)
  })
  api.addEventListener('settings_changed', ({ detail: { live } }) => {
    if (typeof live.keep_awake === 'boolean') api.set_keep_screen_on(live.keep_awake)
    if (allowed && typeof live.refresh_rate === 'number')
      dispatch({ type: 'settings', values: { refreshRate: live.refresh_rate } })
  })
  const app = createApp(App, { api, anchor, onBlocked(value: boolean) { blocked = value; refresh() } })
  root.style.visibility = 'hidden'
  document.body.append(root)
  app.mount(root)
  root.querySelector('.pack-view')!.append(canvas)
  function dispose() {
    lifetime.abort()
    app.unmount()
    client.dispose()
    root.remove()
  }
  try { client.connect() } catch (error) { dispose(); throw error }
  return {
    dispose,
    access(value: boolean) {
      allowed = value
      if (!allowed) input(false, false)
      refresh()
    },
    settings(values: Settings) {
      if (typeof values.refreshRate === 'number') api.acceptHostRate(values.refreshRate)
    },
  }
}
