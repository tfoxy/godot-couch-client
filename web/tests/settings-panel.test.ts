import { createApp, nextTick, type App as VueApp } from 'vue'
import { afterEach, beforeEach, describe, expect, it } from 'vitest'
import App from '../src/App.vue'
import { WasmCoreAdapter } from '../src/wasm-core'
import { core } from './test-core'
import { fixturePack } from '../src/fixture-pack'

let app: VueApp
let host: HTMLElement
let api: WasmCoreAdapter

function button(name: string): HTMLButtonElement {
  const match = [...host.querySelectorAll('button')].find(element =>
    (element.getAttribute('aria-label') ?? element.textContent?.trim()) === name,
  )
  expect(match, `button ${name}`).toBeDefined()
  return match!
}

async function click(element: HTMLButtonElement) {
  element.click()
  await nextTick()
}

function setting(key: string): HTMLElement | null {
  return host.querySelector(`[data-setting-key="${key}"]`)
}

function preset(id: string): HTMLButtonElement | null {
  return host.querySelector(`[data-preset-id="${id}"]`)
}

beforeEach(async () => {
  api = new WasmCoreAdapter(core, fixturePack.manifest)
  host = document.createElement('div')
  document.body.append(host)
  app = createApp(App, { pack: fixturePack, api })
  app.mount(host)
  await nextTick()
})

afterEach(() => {
  app.unmount()
  host.remove()
})

describe('settings panel', () => {
  it('opens over the mounted game with ordered groups, stats then presets and Advanced collapsed', async () => {
    const game = host.querySelector('.fixture-scene')
    expect(host.querySelector('.settings-panel')).toBeNull()
    await click(button('Settings'))
    expect(host.querySelector('.fixture-scene')).toBe(game)
    expect([...host.querySelectorAll('[data-group]')].map(section => section.getAttribute('data-group')))
      .toEqual(['performance', 'display', 'controls', 'sound', 'advanced'])
    expect(host.querySelector('.settings-scroll')?.firstElementChild?.classList.contains('stats-strip')).toBe(true)
    expect(host.querySelector('.stats-strip')?.nextElementSibling?.classList.contains('presets')).toBe(true)
    expect(button('Advanced').getAttribute('aria-expanded')).toBe('false')
    expect(setting('frame_pacing')).toBeNull()
    await click(button('Advanced'))
    expect(button('Advanced').getAttribute('aria-expanded')).toBe('true')
    expect(setting('frame_pacing')).not.toBeNull()
    await click(button('Close settings'))
    expect(host.querySelector('.settings-panel')).toBeNull()
    expect(host.querySelector('.fixture-scene')).toBe(game)
  })

  it('omits native-only rows and presets and keeps visibleWhen values when hidden', async () => {
    await click(button('Settings'))
    expect(setting('native_renderer')).toBeNull()
    expect(preset('native_only')).toBeNull()
    expect(setting('render_scale')).toBeNull()
    const toggle = setting('custom_scale')!.querySelector<HTMLButtonElement>('[role="switch"]')!
    await click(toggle)
    expect(setting('render_scale')).not.toBeNull()
    api.change_settings({ render_scale: 0.7 })
    await nextTick()
    expect(setting('render_scale')!.querySelector('input')?.value).toBe('0.7')
    await click(toggle)
    expect(setting('render_scale')).toBeNull()
    await click(toggle)
    expect(setting('render_scale')!.querySelector('input')?.value).toBe('0.7')
  })

  it('applies presets, shows all matching IDs and clears selection when values change', async () => {
    await click(button('Settings'))
    expect(preset('balanced')?.getAttribute('aria-pressed')).toBe('true')
    await click(preset('quality')!)
    expect(preset('quality')?.getAttribute('aria-pressed')).toBe('true')
    expect(preset('balanced')?.getAttribute('aria-pressed')).toBe('false')
    expect(api.settings_state().saved.refresh_rate).toBe(60)
    expect(setting('refresh_rate')?.querySelector('input')?.value).toBe('60')
    const input = setting('refresh_rate')!.querySelector<HTMLInputElement>('input')!
    input.value = '45'
    input.dispatchEvent(new Event('input'))
    await nextTick()
    expect(input.value).toBe('45')
    expect(setting('refresh_rate')?.querySelector('output')?.textContent).toBe('45')
    input.dispatchEvent(new Event('change'))
    await nextTick()
    expect(api.settings_state().saved.refresh_rate).toBe(45)
    expect(preset('quality')?.getAttribute('aria-pressed')).toBe('false')
    expect(preset('balanced')?.getAttribute('aria-pressed')).toBe('false')
  })

  it('shows help, impact, applies and host tags and asks before a host edit', async () => {
    await click(button('Settings'))
    expect(setting('refresh_rate')?.textContent).toContain('Smoother motion uses more power.')
    expect(setting('refresh_rate')?.textContent).toContain('FPS')
    expect(setting('refresh_rate')?.textContent).toContain('battery')
    expect(setting('refresh_rate')?.textContent).toContain('now')
    const row = setting('freeze_background')!
    expect(row.textContent).toContain('Everyone')
    expect(row.textContent).toContain('reconnects')
    await click(button('Advanced'))
    expect(setting('cache_assets')?.textContent).toContain('next session')
    await click(row.querySelector<HTMLButtonElement>('[role="switch"]')!)
    expect(api.settings_state().saved.freeze_background).toBe(false)
    await click(button('Cancel'))
    expect(api.settings_state().saved.freeze_background).toBe(false)
    await click(row.querySelector<HTMLButtonElement>('[role="switch"]')!)
    await click(button('Apply to everyone'))
    expect(api.settings_state().saved.freeze_background).toBe(true)
    expect(api.settings.freeze_background).toBe(false)
  })

  it('uses the enum selector and updates the mounted pack for live settings', async () => {
    await click(button('Settings'))
    const select = setting('effects_quality')!.querySelector('select')!
    select.value = 'low'
    select.dispatchEvent(new Event('change'))
    await nextTick()
    expect(api.settings.effects_quality).toBe('low')
    expect(host.querySelector('.effects-low')).not.toBeNull()
    expect(preset('smooth')?.getAttribute('aria-pressed')).toBe('true')
  })
})
