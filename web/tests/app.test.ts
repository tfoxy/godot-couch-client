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
