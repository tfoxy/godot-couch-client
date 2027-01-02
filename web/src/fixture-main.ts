import { localizeDocument } from './i18n'
import { createApp } from 'vue'
import type { createRenderStreamClient, RenderStreamClient } from '@scenewire/render-stream-client'
import App from './App.vue'
import ReconnectOverlay from './ReconnectOverlay.vue'
import { recoveryView } from './join/recovery'
import { loadCore, type Core } from '../core'
import wasmUrl from '../core/pkg/couch_client_core_wasm_bg.wasm?url'
import { WasmCoreAdapter } from './wasm-core'
import { parseMetricsScenario } from './fixture-metrics'
import { fixtureGame, sessionFixtureProfile } from './fixture-game'
import { SessionHost } from './session-host'
import { SessionProfile } from './session-profile'
import { streamView } from './stream-view'
import './style.css'

localizeDocument()

const query = new URLSearchParams(location.search)
const core = await loadCore(wasmUrl)
// `?session` shows the live view of a session with a profile, `?session=live`
// without one. `&access=view` is a session that was not given the host.
// `&labels=es|zh` translates the profile, `&profile=short|help|wide|word` is a short one.
if (query.has('session')) sessionFixture(core)
else {
  const scenario = parseMetricsScenario(query.get('metrics'))
  const api = new WasmCoreAdapter(core, fixtureGame.manifest, {}, () => app.unmount(), scenario)
  const app = createApp(App, { fixture: fixtureGame, api })
  app.mount('#app')
}

/** The real stream view and profile, with a stub in place of the receiver and of the control connection. */
function sessionFixture(core: Core) {
  const picture: [number, number] = [1280, 720]
  // Draws a still picture, and maps a tap as the receiver does: through the
  // canvas's box on the page to the picture letterboxed in it.
  const receiver = (({ canvas, onPresentation }: Parameters<typeof createRenderStreamClient>[0]) => {
    const page = canvas as HTMLCanvasElement
    let turn: 0 | 1 = 0
    return {
      connect() {
        ;[page.width, page.height] = picture
        draw(page)
        queueMicrotask(() => onPresentation?.([...picture], 'view'))
      },
      dispose() {},
      setInputEcho() {},
      setPictureTurn(quarterTurns: 0 | 1) { turn = quarterTurns },
      nextTapEcho: () => null,
      cssToPresentation(x: number, y: number) {
        const box = page.getBoundingClientRect()
        const width = turn ? box.height : box.width
        const height = turn ? box.width : box.height
        const [localX, localY] = turn ? [y - box.top, box.right - x] : [x - box.left, y - box.top]
        const scale = Math.min(width / picture[0], height / picture[1])
        const at = {
          x: (localX - (width - picture[0] * scale) / 2) / scale,
          y: (localY - (height - picture[1] * scale) / 2) / scale,
        }
        return at.x >= 0 && at.x < picture[0] && at.y >= 0 && at.y < picture[1] ? at : null
      },
    } as unknown as RenderStreamClient
  }) as typeof createRenderStreamClient

  const definition = sessionFixtureProfile(query)
  const readable = query.has('readability')
  const profile = query.get('session') === 'live' ? undefined
    : new SessionProfile(core, 1, JSON.stringify(readable ? {
      ...definition,
      settings: [...definition.settings, { key: 'contrast_large', type: 'bool', label: 'Large text',
        default: false, group: 'readability', applies: 'live' }],
    } : definition), false, readable ? 1 : undefined)
  // Everything the view asked the control connection to send, for the browser checks.
  const sent: object[] = []
  Object.assign(window, { fixtureSent: sent })
  let requests = 0
  const resource = '/render-stream/' + '0'.repeat(32)
  const host = new SessionHost('https://fixture.invalid')
  host.hostShaders = query.has('shaders')
  const view = streamView(core, host, 'top-right', {
    protocol: 24, url: resource + '/ws', resourceBase: resource, token: '0'.repeat(64), presentation: picture,
  }, 1, (event, bind) => {
    sent.push(event)
    const message = event as { type: string; values?: Record<string, boolean | number | string> }
    if (bind) {
      const requestId = ++requests
      bind(requestId)
      queueMicrotask(() => profile?.result({ requestId, outcome: 'ok', hostFrame: 1 }))
    }
    if (message.type === 'settings') queueMicrotask(() => view.settings(message.values!))
    if (message.type === 'leave') view.dispose()
  }, () => {
    if (!query.has('reconnect')) return
    view.hold()
    const entry = document.querySelector<HTMLElement>('#app')!
    entry.className = 'entry'
    const stop = () => {
      recovery.stop()
      settings.unmount()
    }
    const recovery = recoveryView('top-right', view.dispose, 500, stop)
    const settings = createApp(ReconnectOverlay, { entry, onLeave: stop })
    const panel = settings.mount(entry) as InstanceType<typeof ReconnectOverlay>
    panel.returning = recovery.overlay
  }, () => true, profile, () => {}, () => {}, () => {}, undefined, false, undefined, receiver)

  const allowed = query.get('access') !== 'view'
  profile?.access(allowed)
  view.access(allowed)
  if (!profile || !allowed) return
  // A choices grant lasts half a second.
  let revision = 0
  const grant = () => profile.route(JSON.stringify({
    type: 'choices', viewGeneration: 1, revision: ++revision,
    actions: definition.actions.map(item => item.id), seats: definition.seats.map(item => item.id),
  }))
  grant()
  setInterval(grant, 200)
}

function draw(canvas: HTMLCanvasElement) {
  const context = canvas.getContext('2d')
  if (!context) return
  const style = getComputedStyle(document.documentElement)
  const colour = (name: string) => style.getPropertyValue(`--color-${name}`).trim()
  context.fillStyle = colour('selected')
  context.fillRect(0, 0, canvas.width, canvas.height)
  context.strokeStyle = colour('accent')
  context.lineWidth = 8
  context.strokeRect(4, 4, canvas.width - 8, canvas.height - 8)
  for (let x = 160; x < canvas.width; x += 160) context.strokeRect(x, 0, 0, canvas.height)
  for (let y = 120; y < canvas.height; y += 120) context.strokeRect(0, y, canvas.width, 0)
  context.fillStyle = colour('text')
  context.font = '64px system-ui'
  context.textAlign = 'center'
  context.fillText('Fixture game picture', canvas.width / 2, canvas.height / 2)
}
