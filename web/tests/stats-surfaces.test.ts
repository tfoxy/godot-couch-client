import { createApp, nextTick, ref, type App as VueApp, type Ref } from 'vue'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import App from '../src/App.vue'
import { WasmCoreAdapter } from '../src/wasm-core'
import { core } from './test-core'
import type { GameFixture } from '../src/core-api'
import type { MetricsScenario } from '../src/fixture-metrics'
import { fixtureGame } from '../src/fixture-game'
import { IntersectionDouble } from './intersection-double'

let host: HTMLElement
let app: VueApp
let api: WasmCoreAdapter

async function mount(scenario: MetricsScenario = 'good', fixture: GameFixture = fixtureGame, access?: Ref<boolean>) {
  api = new WasmCoreAdapter(core, fixture.manifest, {}, undefined, scenario)
  app = createApp(App, { fixture, api, access })
  app.mount(host)
  await nextTick()
}
function element(selector: string): HTMLElement {
  const el = host.querySelector<HTMLElement>(selector)
  expect(el, selector).not.toBeNull()
  return el!
}
async function click(selector: string) {
  element(selector).click()
  await nextTick()
}
async function show(selector: string, visible = true) {
  IntersectionDouble.show(element(selector), visible)
  await nextTick()
}
async function advance(time: number) {
  vi.advanceTimersByTime(time)
  await nextTick()
}
async function openHealth() {
  await click('.settings-button')
  await click('[data-setting-key="shell:show_stats_pill"] [role="switch"]')
  await click('.panel-resume')
  await show('.stats-pill')
  await click('.stats-pill')
  await show('.health-card')
}

beforeEach(() => {
  vi.useFakeTimers()
  IntersectionDouble.install()
  vi.spyOn(document, 'visibilityState', 'get').mockReturnValue('visible')
  host = document.createElement('div')
  document.body.append(host)
})
afterEach(() => {
  app?.unmount()
  host.remove()
  vi.useRealTimers()
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
})

describe('stats surfaces', () => {
  it('keeps the pill off by default, samples the visible settings strip only, then enables the pill on request', async () => {
    await mount()
    expect(host.querySelector('.stats-pill')).toBeNull()
    // Vue development builds have a one-shot devtools discovery timeout.
    await advance(3_000)
    expect(api.metricsState).toEqual({ run: 0, buffers: 0, samples: 0, subscriptions: 0 })
    expect(vi.getTimerCount()).toBe(0)
    await click('.settings-button')
    await show('.stats-strip')
    expect(api.metricsState.run).toBeGreaterThan(0)
    expect(element('.stats-strip').textContent).toContain('Measuring…')
    await advance(750)
    expect([...element('.stats-strip').querySelectorAll('.metric-label')].map(el => el.textContent)).toEqual(['FPS', 'Network', 'Game', 'Input'])
    expect(element('.stats-strip').textContent).toContain('18 ms')
    await show('.stats-strip', false)
    expect(api.metricsState).toEqual({ run: 0, buffers: 0, samples: 0, subscriptions: 1 })
    expect(vi.getTimerCount()).toBe(0)
    await click('[data-setting-key="shell:show_stats_pill"] [role="switch"]')
    expect(host.querySelector('.stats-pill')).toBeNull()
    await click('.panel-resume')
    await show('.stats-pill')
    await advance(500)
    expect(element('.stats-pill').textContent).toMatch(/^FPS Measuring…\s*·\s*Input Measuring…$/)
    await advance(250)
    expect(element('.stats-pill').textContent).toContain('FPS Measuring…')
    await advance(1_250)
    expect(element('.stats-pill').textContent).toMatch(/^29 FPS\s*·\s*Input 74 ms$/)
    await click('.settings-button')
    expect(host.querySelector('.stats-pill')).toBeNull()
    await click('[data-setting-key="shell:show_stats_pill"] [role="switch"]')
    await click('.panel-resume')
    expect(host.querySelector('.stats-pill')).toBeNull()
    expect(api.metricsState).toEqual({ run: 0, buffers: 0, samples: 0, subscriptions: 0 })
    // Only the timer that frees the closed panel is left.
    expect(vi.getTimerCount()).toBe(1)
    await advance(120_000)
    expect(vi.getTimerCount()).toBe(0)
  })

  it('shows current FPS with its cap and latency percentiles, then opens all settings', async () => {
    await mount('bad-network')
    await openHealth()
    const run = api.metricsState.run
    // The readings' and the one that frees the closed panel.
    expect(vi.getTimerCount()).toBe(2)
    expect(element('.health-card').textContent).toContain('Measuring…')
    await advance(750)
    expect(element('.health-card h2').textContent).toContain('Your network is the slow link.')
    expect([...element('.health-card').querySelectorAll('.metric-label')].map(el => el.textContent)).toEqual(['FPS', 'Network', 'Game', 'Input'])
    const fps = element('.health-card [data-metric="fps"]')
    expect(fps.textContent).toContain('Measuring…')
    await advance(1_250)
    expect(fps.querySelector('.metric-reading')?.textContent).toContain('29')
    expect(fps.textContent).toContain('of 30')
    expect(fps.textContent).toContain('58 samples')
    expect(fps.textContent).not.toMatch(/p50|p95/)
    const network = element('.health-card [data-metric="network"]')
    expect(network.textContent).toContain('132 ms')
    expect(network.textContent).toContain('p50')
    expect(network.textContent).toContain('8 samples')
    await advance(3_000)
    expect(network.textContent).toContain('p95')
    expect(network.textContent).toContain('134 ms')
    expect(network.textContent).toContain('20 samples')
    expect(fps.textContent).toContain('58 samples')
    expect(fps.textContent).not.toMatch(/p50|p95/)
    await click('.health-close')
    expect(host.querySelector('.health-card')).toBeNull()
    expect(api.metricsState.run).toBe(run)
    await click('.stats-pill')
    await show('.health-card')
    await click('.health-settings')
    expect(host.querySelector('.settings-panel')).not.toBeNull()
    expect(host.querySelector('.health-card')).toBeNull()
  })

  it('offers network guidance without a frame-rate preset in the bad-network scenario', async () => {
    await mount('bad-network')
    await openHealth()
    await advance(750)
    expect(host.querySelector('.health-fixes')).toBeNull()
    expect(element('.health-guidance').textContent).toContain('Move closer to your router')
  })

  it('applies the Smooth preset when FPS is the slow link', async () => {
    await mount('low-fps')
    await openHealth()
    await advance(2_000)
    await click('.health-card [data-fix-id="smooth"]')
    expect(api.settings_state().preset_ids).toContain('smooth')
    await advance(250)
    expect(host.querySelector('.health-card [data-fix-id="smooth"]')).toBeNull()
  })

  it('offers a view-only player a health fix for what it does now, as soon as the host says so', async () => {
    const fixture: GameFixture = {
      ...fixtureGame,
      manifest: {
        ...fixtureGame.manifest,
        presets: [...fixtureGame.manifest.presets, {
          id: 'host_fix', label: 'Host fix', values: { freeze_background: true },
        }],
      },
    }
    const unavailable = new Set<string>()
    api = new WasmCoreAdapter(core, fixture.manifest, {}, undefined, 'slow-game', {
      hostAccess: () => false, inputEcho: false,
      player: {
        available: values => Object.fromEntries(Object.entries(values).filter(([key]) => !unavailable.has(key))),
        chosen: () => {},
      },
    })
    app = createApp(App, { fixture, api, access: ref(false) })
    app.mount(host)
    api.set_health_hints({ game: ['host_fix'] })
    await openHealth()
    await advance(750)
    const fix = () => element('[data-fix-id="host_fix"]') as HTMLButtonElement
    expect(fix().disabled).toBe(true)
    unavailable.add('freeze_background')
    api.reload()
    await nextTick()
    expect(fix().disabled).toBe(false)
    unavailable.clear()
    api.reload()
    await nextTick()
    expect(fix().disabled).toBe(true)
  })

  it('requests host confirmation when a health hint includes a host setting', async () => {
    const fixture: GameFixture = {
      ...fixtureGame,
      manifest: {
        ...fixtureGame.manifest,
        presets: [...fixtureGame.manifest.presets, {
          id: 'host_fix', label: 'Host fix', values: { freeze_background: true },
        }],
      },
    }
    await mount('slow-game', fixture)
    api.set_health_hints({ game: ['host_fix'] })
    await openHealth()
    await advance(750)
    await click('[data-fix-id="host_fix"]')
    expect(element('.health-card [role="alertdialog"]').textContent).toContain('Change this for all seats?')
    expect(api.settings_state().saved.freeze_background).toBe(false)
    await click('.health-card .confirm-actions button:first-child')
    expect(api.settings_state().saved.freeze_background).toBe(false)
    await click('[data-fix-id="host_fix"]')
    api.set_health_hints({})
    await advance(250)
    await click('.health-card .confirm-primary')
    expect(api.settings_state().saved.freeze_background).toBe(false)
    expect(element('.health-card').textContent).toContain('no longer available')
    api.set_health_hints({ game: ['host_fix'] })
    await advance(250)
    await click('[data-fix-id="host_fix"]')
    await click('.health-card .confirm-primary')
    expect(api.settings_state().saved.freeze_background).toBe(true)
    expect(api.settings.freeze_background).toBe(false)
  })

  it('asks again about a health fix whose list changed under the open dialog', async () => {
    const fixture: GameFixture = {
      ...fixtureGame,
      manifest: {
        ...fixtureGame.manifest,
        settings: [...fixtureGame.manifest.settings,
          { key: 'host_skip', type: 'bool', label: 'Skip frames', default: false, scope: 'host' }],
        presets: [{ id: 'host_fix', label: 'Host fix', values: { freeze_background: true, host_skip: false } }],
      },
    }
    await mount('slow-game', fixture)
    api.set_health_hints({ game: ['host_fix'] })
    await openHealth()
    await advance(750)
    await click('[data-fix-id="host_fix"]')
    const lines = () => [...host.querySelectorAll('.health-card [role="alertdialog"] li')].map(line => line.textContent)
    expect(lines()).toEqual(['Freeze background on host: Off → On'])
    api.change_settings({ host_skip: true }, true)
    await click('.health-card .confirm-primary')
    await nextTick()
    expect(api.settings_state().saved).toMatchObject({ freeze_background: false, host_skip: true })
    expect(lines()).toEqual(['Freeze background on host: Off → On', 'Skip frames: On → Off'])
    expect(document.activeElement).toBe(element('.health-card .confirm-actions button:first-child'))
    await click('.health-card .confirm-primary')
    expect(api.settings_state().saved).toMatchObject({ freeze_background: true, host_skip: false })
  })

  it('says Measuring once, then a dash for what is missing', async () => {
    await mount('input-unavailable')
    await click('.settings-button')
    await show('.stats-strip')
    const reading = (key: string) => element(`.stats-strip [data-metric="${key}"]`).textContent
    expect(element('.stats-strip').textContent).toBe('Measuring…')
    await advance(750)
    expect(reading('fps')).toBe('FPS —')
    expect(reading('network')).toBe('Network 18 ms')
    // A dash is shown, and the word is only there to be read out.
    expect(element('.stats-strip [data-metric="input"] b').textContent).toBe('—')
    expect(element('.stats-strip [data-metric="input"] b').getAttribute('aria-hidden')).toBe('true')
    expect(element('.stats-strip [data-metric="input"] .visually-hidden').textContent).toBe('Unavailable')
    expect(reading('input')).toBe('Input —Unavailable')
    await advance(1_500)
    expect(reading('fps')).toBe('FPS 29')
    expect(element('.stats-strip').textContent).not.toContain('Measuring')
  })

  it('refuses a host fix without control and closes its dialog when control is lost', async () => {
    const fixture: GameFixture = {
      ...fixtureGame,
      manifest: { ...fixtureGame.manifest, presets: [{ id: 'host_fix', label: 'Host fix', values: { freeze_background: true } }] },
    }
    const access = ref(true)
    await mount('slow-game', fixture, access)
    api.set_health_hints({ game: ['host_fix'] })
    await openHealth()
    await advance(750)
    await click('[data-fix-id="host_fix"]')
    expect(element('.health-card [role="alertdialog"] li').textContent).toBe('Freeze background on host: Off → On')
    access.value = false
    await nextTick()
    await nextTick()
    expect(host.querySelector('[role="alertdialog"]')).toBeNull()
    expect((element('[data-fix-id="host_fix"]') as HTMLButtonElement).disabled).toBe(true)
    expect(element('.health-card .view-only').textContent).toContain('View only.')
    expect(api.settings_state().saved.freeze_background).toBe(false)
  })

  it.each([
    ['good', 'Your session is running smoothly.', '74 ms'],
    ['slow-game', 'The host game is slow to respond.', '191 ms'],
    ['low-fps', 'Your device is drawing frames slowly.', '74 ms'],
    ['input-estimate', 'Your session is running smoothly.', '≈85 ms'],
    ['input-unavailable', 'Your session is running smoothly.', 'Unavailable'],
    ['measuring', 'Measuring session performance…', 'Measuring…'],
  ] as const)('shows %s scenario in the health card', async (scenario, reason, input) => {
    await mount(scenario)
    await openHealth()
    await advance(2_000)
    expect(element('.health-card h2').textContent).toContain(reason)
    expect(element('.health-card [data-metric="input"]').textContent).toContain(input)
    expect(element('.stats-pill').textContent).toContain(`Input ${input}`)
  })
})
