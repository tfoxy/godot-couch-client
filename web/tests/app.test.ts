import { createApp, nextTick, ref } from 'vue'
import { expect, it, vi } from 'vitest'
import App from '../src/App.vue'
import ReconnectOverlay from '../src/ReconnectOverlay.vue'
import { CloseWatcherDouble } from './close-watcher-double'
import { WasmCoreAdapter } from '../src/wasm-core'
import { core, live_sessions } from './test-core'
import { fixtureGame } from '../src/fixture-game'

it('mounts and unmounts the fixture fixture through its DOM entry point', async () => {
  const api = new WasmCoreAdapter(core, fixtureGame.manifest)
  const dispose = vi.spyOn(api, 'dispose')
  const host = document.createElement('div')
  document.body.append(host)
  const app = createApp(App, { fixture: fixtureGame, api })
  app.mount(host)
  expect(live_sessions()).toBe(1)
  expect(host.querySelector('.fixture-scene')).not.toBeNull()
  expect(host.querySelector('.effects-balanced')).not.toBeNull()
  api.apply_preset('quality')
  await nextTick()
  expect(host.querySelector('.effects-high')).not.toBeNull()
  app.unmount()
  expect(live_sessions()).toBe(0)
  expect(host.querySelector('.fixture-scene')).toBeNull()
  expect(dispose).toHaveBeenCalledOnce()
  host.remove()
})

it('moves the picture only while settings are open, and has it back before input is', async () => {
  const api = new WasmCoreAdapter(core, fixtureGame.manifest)
  const host = document.createElement('div')
  document.body.append(host)
  const view = () => host.querySelector<HTMLElement>('.game-view')!
  const moved = () => view().classList.contains('under-sheet')
  const heard: [blocked: boolean, moved: boolean][] = []
  const app = createApp(App, { api, picture: [1280, 720], onBlocked: (blocked: boolean) => heard.push([blocked, moved()]) })
  app.mount(host)
  Object.defineProperties(view(), { clientWidth: { value: 400 }, clientHeight: { value: 900 } })
  host.querySelector<HTMLButtonElement>('[aria-label="Settings"]')!.click()
  await nextTick()
  expect(moved()).toBe(true)
  expect(view().style.getPropertyValue('--picture-height')).toBe('25%')
  host.querySelector<HTMLButtonElement>('[aria-label="Resume"]')!.click()
  await nextTick()
  await nextTick()
  expect(heard).toEqual([[true, false], [false, false]])
  expect(moved()).toBe(false)
  app.unmount()
  host.remove()
})

it('keeps focus in Controls when a resize splits the one-page settings', async () => {
  const api = new WasmCoreAdapter(core, fixtureGame.manifest)
  const host = document.body.appendChild(document.createElement('div'))
  const app = createApp(App, { api, unencrypted: true })
  app.mount(host)
  try {
    host.querySelector<HTMLButtonElement>('.settings-button')!.click()
    const name = () => host.querySelector<HTMLInputElement>('[data-group=controls] input[type=text]')!
    await vi.waitFor(() => expect(host.contains(document.activeElement)).toBe(true))
    expect(host.querySelector('.connection-warning')?.textContent).toBe('Unencrypted local connection')
    name().focus()
    const list = host.querySelector('#settings-list')!
    Object.defineProperties(list, { scrollHeight: { value: 800 }, clientHeight: { value: 300 } })
    window.dispatchEvent(new Event('resize'))
    await vi.waitFor(() => expect(host.querySelector('[data-tab=controls]')?.getAttribute('aria-selected')).toBe('true'))
    expect(document.activeElement).toBe(name())
    expect(name().closest('.off')).toBeNull()
  } finally {
    app.unmount()
    host.remove()
  }
})

it.each(['before a session', 'when reconnecting'])('releases settings listeners, Back and focus %s', async when => {
  CloseWatcherDouble.install()
  const host = document.body.appendChild(document.createElement('div'))
  const gear = host.appendChild(document.createElement('button'))
  const root = host.appendChild(document.createElement('div'))
  const held = ref(false)
  const app = when === 'before a session'
    ? createApp(ReconnectOverlay, { entry: host })
    : createApp(App, { api: new WasmCoreAdapter(core, fixtureGame.manifest), held, picture: [1280, 720] })
  const added = vi.spyOn(window, 'addEventListener')
  const removed = vi.spyOn(window, 'removeEventListener')
  try {
    const overlay = app.mount(root)
    if (when === 'before a session') (overlay as InstanceType<typeof ReconnectOverlay>).open(gear)
    else root.querySelector<HTMLButtonElement>('.settings-button')!.click()
    const panel = () => document.querySelector('#settings-panel')
    await vi.waitFor(() => expect(panel()?.contains(document.activeElement)).toBe(true))
    expect(CloseWatcherDouble.open).toHaveLength(1)
    if (when === 'before a session') expect(CloseWatcherDouble.back()).toBe(true)
    else held.value = true
    await nextTick()
    await nextTick()
    expect(panel()).toBeNull()
    expect(CloseWatcherDouble.back()).toBe(false)
    expect(document.activeElement).toBe(when === 'before a session' ? gear : document.body)
    expect(host.inert).toBeFalsy()
    for (const [type, listener] of added.mock.calls)
      if (type === 'resize') expect(removed).toHaveBeenCalledWith(type, listener)
  } finally {
    app.unmount()
    host.remove()
    added.mockRestore()
    removed.mockRestore()
    vi.unstubAllGlobals()
  }
})
