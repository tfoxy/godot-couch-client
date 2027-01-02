import { nextTick, type App as VueApp } from 'vue'
import { afterEach, expect, it, vi } from 'vitest'
import type { SettingsManifest } from '../src/core-api'

let app: VueApp | undefined
let host: HTMLElement

afterEach(() => {
  app?.unmount()
  app = undefined
  host.remove()
  window.history.replaceState(null, '', '/')
  vi.resetModules()
})

// How the language ends a sentence, and what it puts between two.
it.each([
  ['ja', '。', ''], ['zh-Hans', '。', ''], ['th', '', ' '], ['de', '.', ' '], ['en', '.', ' '],
])('ends and parts the sentences of the help strip as %s writes', async (tag, end, gap) => {
  window.history.replaceState(null, '', `?lang=${tag}`)
  vi.resetModules()
  const { createApp } = await import('vue')
  const { t } = await import('../src/i18n')
  const { default: App } = await import('../src/App.vue')
  const { WasmCoreAdapter } = await import('../src/wasm-core')
  const { core } = await import('./test-core')
  const { fixtureGame } = await import('../src/fixture-game')
  const manifest: SettingsManifest = {
    ...fixtureGame.manifest, presets: [],
    settings: [{ key: 'shared', label: 'Shared', type: 'bool', default: false, scope: 'host',
      applies: 'session', help: 'Help words' }],
  }
  const api = new WasmCoreAdapter(core, manifest, {})
  host = document.createElement('div')
  document.body.append(host)
  app = createApp(App, { fixture: { ...fixtureGame, manifest }, api })
  app.mount(host)
  await nextTick()
  host.querySelector<HTMLButtonElement>('.settings-button')!.click()
  await nextTick()
  host.querySelector<HTMLElement>('[data-setting-key="shared"] button')!.focus()
  await nextTick()
  const parts = [t('settings.all_seats'), 'Help words', t('settings.next_session')]
    .map(part => /[.。]$/.test(part) ? part : part + end)
  expect(host.querySelector('.panel-help')!.textContent!.trim()).toBe(parts.join(gap))
})
