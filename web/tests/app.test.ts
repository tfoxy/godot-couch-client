import { createApp, nextTick } from 'vue'
import { expect, it, vi } from 'vitest'
import App from '../src/App.vue'
import { WasmCoreAdapter } from '../src/wasm-core'
import { core, live_sessions } from './test-core'
import { fixturePack } from '../src/fixture-pack'

it('mounts and unmounts the fixture pack through its DOM entry point', async () => {
  const api = new WasmCoreAdapter(core, fixturePack.manifest)
  const dispose = vi.spyOn(api, 'dispose')
  const host = document.createElement('div')
  document.body.append(host)
  const app = createApp(App, { pack: fixturePack, api })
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
  const api = new WasmCoreAdapter(core, fixturePack.manifest)
  const host = document.createElement('div')
  document.body.append(host)
  const view = () => host.querySelector<HTMLElement>('.pack-view')!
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
