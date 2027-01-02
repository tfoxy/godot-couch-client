import { t } from './i18n'
import { createApp, ref, watch, type Ref } from 'vue'
import { createRenderStreamClient, type RenderStreamClientOptions, type ResourceMemory } from '@scenewire/render-stream-client'
import { carrierTransport } from '@scenewire/render-stream-client/transport'
import type { Core } from '../core'
import type { Settings, SettingsManifest } from './core-api'
import type { SessionHost, Descriptor } from './session-host'
import type { SessionProfile } from './session-profile'
import { attachInput } from './session-input'
import { WasmCoreAdapter } from './wasm-core'
import App from './App.vue'
import { unlockSound, type viewSound } from './browser-sound'
import { followMotion, motionOptions } from './moving-effects'
import { followPictureResolution, pictureResolution } from './picture-resolution'
import { forThisSeat, sentToHost } from './setting-kinds'
import { panelMemory } from './panel-place'
import { extensionView } from './extensions'
import { pictureSideways } from './picture-turn'

/** How long a finished old picture stays in front of one that still misses images. */
const imageWaitMs = 2000

const manifest: SettingsManifest = {
  settings: [
    forThisSeat({ key: 'refresh_rate', label: t('settings.frame_limit'), type: 'range', min: 4, max: 60, step: 1, default: 60,
      scope: 'host', applies: 'live', help: t('settings.frame_limit_help') }),
  ],
  presets: [],
}

export function streamView(core: Core, host: SessionHost, anchor: string, descriptor: Descriptor,
  displayedRevision: number, dispatch: (event: object, bind?: (id: number) => void) => void,
  ready: () => void, canSample: () => boolean, profile: SessionProfile | undefined,
  fallback: () => void, disablePrediction: () => void, switchSeat: (id: string) => void,
  sharedScreen: Ref<boolean> = ref(false), streamIdentity = false,
  sound?: ReturnType<typeof viewSound>, createReceiver = createRenderStreamClient,
  replacing = false, drawn: () => void = () => {}, resourceMemory?: ResourceMemory) {
  const options = host.receiverOptions(descriptor)
  const lifetime = new AbortController()
  const { signal } = lifetime
  const root = document.createElement('div')
  const canvas = document.createElement('canvas')
  canvas.className = 'stream'
  canvas.tabIndex = -1
  const access = ref(false)
  const held = ref(false)
  let submitted = false
  let presented = false
  let streamId = ''
  let scheduledStream: string | undefined
  let blocked = false
  // Set while the first picture is drawn and waits for its images behind the old one.
  let imageWait: ReturnType<typeof setTimeout> | undefined
  let waitingStream: string | undefined
  signal.addEventListener('abort', () => clearTimeout(imageWait))
  let focused = document.hasFocus()
  let run = 0
  const observer: NonNullable<RenderStreamClientOptions['pacingObserver']> = {}
  // The receiver takes just one extension. Observe its session announcement
  // while keeping the movement grant and applied-picture callback intact.
  const movement = profile?.receiver
  if (streamIdentity && movement) {
    const onSession = movement.onSession.bind(movement)
    movement.onSession = session => {
      streamId = session.streamId
      onSession(session)
    }
  }
  function submit(stream?: string) {
    dispatch(streamIdentity ? { type: 'submitted', displayedRevision, streamId: stream }
      : { type: 'submitted', displayedRevision })
    if (signal.aborted || submitted) return
    submitted = true
    root.style.visibility = ''
    root.inert = false
    overlay?.show()
    ready()
    refresh()
  }
  /** A picture was drawn. It replaces a held one only once its images are there, or after the wait. */
  function picture(stream?: string) {
    if (signal.aborted) return
    if (submitted || !replacing) return submit(stream)
    waitingStream = stream
    if (imageWait === undefined) {
      drawn()
      imageWait = setTimeout(reveal, imageWaitMs)
      observePresent()
    }
    revealComplete()
  }
  function revealComplete() {
    if (!signal.aborted && presented && !submitted && !client.stats().deferredPayloads) reveal()
  }
  function reveal() {
    clearTimeout(imageWait)
    imageWait = undefined
    submit(waitingStream)
    observePresent()
  }
  function observePresent() {
    observer.onPresent = streamIdentity || run || imageWait !== undefined ? ({ tMs, seqs }) => {
      if (streamIdentity && streamId !== scheduledStream && seqs.length) {
        const drawnStream = streamId
        scheduledStream = drawnStream
        // Let the receiver finish the draw's accounting and presentation check.
        queueMicrotask(() => {
          if (!signal.aborted && presented) picture(drawnStream)
        })
      }
      // A late image draws again, without a new transaction.
      if (imageWait !== undefined) queueMicrotask(revealComplete)
      if (run) api.report_draw(run, Math.round(tMs * 1000))
    } : undefined
  }
  observePresent()
  // A host may admit only one reader on the seat relay. Release it when
  // the control attempt ends, without losing the canvas's WebGL context.
  const open = carrierTransport(options.carrier, options)
  let relay: ReturnType<typeof open> | undefined
  const client = createReceiver({
    ...options, canvas, pacingObserver: observer, resourceMemory, ...motionOptions(), backingScale: pictureResolution.value,
    // An image still on its way draws a small preview of itself, or nothing, instead of a white shape.
    loadingPlaceholder: 'preview', loadingPreview: { page: 64, region: 32 },
    transport(endpoint, subprotocol, on) {
      signal.throwIfAborted()
      relay = open(endpoint, subprotocol, {
        ...on,
        open() {
          on.open()
          if (!signal.aborted) sound?.session.connectionOpened({
            kind: options.carrier, url: options.endpoint.url, resourceBase: options.endpoint.resourceBase,
          })
        },
        close(code, reason) {
          // The next attempt owns the new relay. Do not let the receiver
          // reopen this one, even if control already delivered ending.
          if (code === 4000 && reason === 'presentation') {
            if (!signal.aborted) dispatch({ type: 'presentation' })
            return
          }
          on.close(code, reason)
        },
      })
      return relay
    },
    extensions: movement ? [movement] : undefined,
    onStatus(status) {
      if (status.kind === 'failed' && status.reason === 'no-webgl2')
        queueMicrotask(() => dispatch({ type: 'no-webgl2' }))
      else if (status.kind === 'reconnecting' ||
          (status.kind === 'failed' && ['host-error', 'live-connect-failed'].includes(status.reason)))
        queueMicrotask(() => dispatch({ type: 'dropped' }))
      else if (['failed', 'ended'].includes(status.kind))
        queueMicrotask(() => dispatch({ type: 'disconnect' }))
    },
    onPresentation(size) {
      if (signal.aborted) return
      if (presented || size.some((n, index) => n !== descriptor.presentation[index])) {
        presented = false
        queueMicrotask(() => dispatch({ type: 'presentation' }))
        return
      }
      presented = true
      if (!streamIdentity) picture()
    },
    onInputPresented(id, _seq, tap, present, basis) {
      if (run && run === id) api.reportTap(id, tap, present, basis)
    },
  })
  const stopMotion = followMotion(client)
  const stopResolution = followPictureResolution(client)
  function send(action: object, bind?: (id: number) => void, tapMs?: number) {
    if (!submitted || signal.aborted) return
    const inputEcho = descriptor.inputEcho && run && tapMs !== undefined ? client.nextTapEcho?.(tapMs) : null
    dispatch({ type: 'input', displayedRevision, action, inputEcho: inputEcho ?? undefined }, bind)
  }
  profile?.attach({ canvas, presentation: descriptor.presentation, send, fallback, disablePrediction, switchSeat })
  const input = attachInput(canvas, client, (action, tapMs) => send(action, undefined, tapMs), signal, canSample, profile)
  function refresh() { input.active(submitted && access.value && !blocked && focused && !document.hidden) }
  // Follow the turn even while the last picture is held during a reconnect.
  const stopTurn = watch(pictureSideways, (sideways, previous) => {
    if (previous !== undefined && !signal.aborted) {
      input.cancelTurn()
      profile?.cancel('resize')
    }
    client.setPictureTurn?.(sideways ? 1 : 0)
  }, { immediate: true, flush: 'sync' })
  canvas.addEventListener('touchstart', event => {
    // Safari's back swipe starts at the page's left edge, the bottom of the
    // sideways picture. Prevent that gesture without consuming pointer events.
    if (pictureSideways.value && Array.from(event.changedTouches).some(touch => touch.clientX <= 30))
      event.preventDefault()
  }, { signal, passive: false })
  // A touch grants activation on release, a mouse on press. Observe both
  // without consuming the input, including on a view without control.
  canvas.addEventListener('pointerdown', unlockSound, { signal })
  canvas.addEventListener('pointerup', unlockSound, { signal })
  window.addEventListener('keydown', event => {
    if (submitted && !blocked && (event.target === canvas || event.target === document.body)) unlockSound()
  }, { signal })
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
        hostAccess: () => access.value, inputEcho: descriptor.inputEcho === true, profile: profile?.session,
        player: profile,
      })
    adapter.addEventListener('metrics_changed', ({ detail }) => {
      run = detail
      observePresent()
      if (descriptor.inputEcho) client.setInputEcho?.(run)
    })
    adapter.addEventListener('settings_changed', ({ detail: { live } }) => {
      if (profile) {
        const values = Object.fromEntries(profile.definition.settings
          .filter(s => sentToHost(s) && Object.hasOwn(live, s.key))
          .map(s => [s.key, live[s.key]]))
        if (access.value && Object.keys(values).length) dispatch({ type: 'settings', values })
        return
      }
      if (access.value && typeof live.refresh_rate === 'number')
        dispatch({ type: 'settings', values: { refreshRate: live.refresh_rate } })
    })
    const app = createApp(App, { api: adapter, held, profile, anchor, access, sharedScreen, unencrypted: !host.secure,
      otherPage: host.otherPage, secureWays: host.secureWays,
      picture: descriptor.presentation, soundReason: sound?.reason,
      hostShaders: host.hostShaders, panelMemory: panelMemory(host.origin),
      onBlocked(value: boolean) { blocked = value; refresh() } })
    app.mount(root)
    root.querySelector('.game-view')!.append(canvas)
    return { adapter, app }
  }
  root.inert = true
  root.style.visibility = 'hidden'
  document.body.append(root)
  let { adapter: api, app } = mountControls()
  const overlay = extensionView(root.querySelector('.game-view')!)
  function hold() {
    root.inert = true
    overlay?.hold()
    held.value = true
    lifetime.abort()
    stopMotion()
    stopResolution()
    relay?.close(1000, 'Session ended')
  }
  function dispose() {
    lifetime.abort()
    stopTurn()
    stopMotion()
    stopResolution()
    overlay?.dispose()
    app.unmount()
    client.dispose()
    root.remove()
  }
  try { client.connect() } catch (error) { dispose(); throw error }
  return {
    dispose, hold,
    fallback() {
      if (signal.aborted) return
      streamIdentity = false
      observePresent()
      if (!profile) return
      app.unmount()
      profile = undefined
      blocked = false
      ;({ adapter: api, app } = mountControls())
      overlay?.place(root.querySelector('.game-view')!)
      refresh()
    },
    access(value: boolean) {
      access.value = value
      if (!value) input.active(false, false)
      refresh()
    },
    /** The profile's settings took a record of the host. */
    reload() { api.reload() },
    settings(values: Settings) {
      if (profile) api.acceptHostSettings(values)
      else if (typeof values.refreshRate === 'number') api.acceptHostRate(values.refreshRate)
    },
  }
}
