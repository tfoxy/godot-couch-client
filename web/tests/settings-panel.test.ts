import { createApp, nextTick, ref, type App as VueApp, type Ref } from 'vue'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import App from '../src/App.vue'
import SettingsPanel from '../src/SettingsPanel.vue'
import { preferences } from '../src/join/preferences'
import type { SettingsManifest, GameFixture } from '../src/core-api'
import { WasmCoreAdapter } from '../src/wasm-core'
import { core } from './test-core'
import { CloseWatcherDouble } from './close-watcher-double'
import { fixtureGame } from '../src/fixture-game'
import { panelMemory } from '../src/panel-place'

let app: VueApp | undefined
let host: HTMLElement
let api: WasmCoreAdapter

// Height of the list; every row is 44 high. Unset, nothing has a size.
let room: number | undefined
// Height of the help strip's text; the strip itself holds 60.
let helpHeight: number
// Width of a row, and of its segments on one line. Unset, nothing has a width.
let rowWidth: number | undefined
let segmentsWidth: number
// Width of a row's label and mark on one line, and what a stepper adds to the list's height.
let labelWidth: number
let stepperExtra: number

function element<T extends HTMLElement = HTMLElement>(selector: string): T {
  const found = host.querySelector<T>(selector)
  expect(found, selector).not.toBeNull()
  return found!
}
async function click(selector: string) {
  element(selector).click()
  await nextTick()
}
async function settle() {
  for (let turn = 0; turn < 3; turn++) await nextTick()
}
function setting(key: string): HTMLElement | null {
  return host.querySelector(`[data-setting-key="${key}"]`)
}
function preset(id: string): HTMLElement | null {
  return host.querySelector(`[data-preset-id="${id}"]`)
}
function tabs(): string[] {
  return [...host.querySelectorAll('[role="tab"]')].map(tab => tab.getAttribute('aria-label')!)
}
function currentTab() {
  return host.querySelector('[role="tab"][aria-selected="true"]')?.getAttribute('aria-label')
}
function shownRows(): string[] {
  return [...host.querySelectorAll('.setting-group:not(.off) :is(.setting-row, .preset-row)')]
    .map(row => row.getAttribute('data-setting-key') ?? 'presets')
}
function selectedRow() {
  const row = host.querySelector('[data-selected]')
  return row && (row.getAttribute('data-setting-key') ?? 'presets')
}
function key(target: Element, name: string) {
  target.dispatchEvent(new KeyboardEvent('keydown', { key: name, bubbles: true }))
}
function help() { return element('.panel-help').textContent }

async function mount(manifest: SettingsManifest = fixtureGame.manifest, fixture: GameFixture | null = fixtureGame,
  stream?: ConstructorParameters<typeof WasmCoreAdapter>[5], access?: Ref<boolean>) {
  api = new WasmCoreAdapter(core, manifest, {}, undefined, undefined, stream)
  app = createApp(App, { fixture: fixture ? { ...fixture, manifest: { ...fixture.manifest, ...manifest } } : undefined, api, access })
  app.mount(host)
  await nextTick()
}
async function open(...args: Parameters<typeof mount>) {
  await mount(...args)
  await click('.settings-button')
  await settle()
}
async function resize(height?: number) {
  room = height
  window.dispatchEvent(new Event('resize'))
  await settle()
}

beforeEach(() => {
  room = undefined
  helpHeight = 40
  rowWidth = undefined
  segmentsWidth = 0
  labelWidth = 0
  stepperExtra = 0
  host = document.createElement('div')
  document.body.append(host)
  Object.defineProperties(HTMLElement.prototype, {
    clientWidth: { configurable: true, get() {
      // A row on another page has no width.
      if (this.closest('.setting-group.off') && !this.closest('.measuring')) return 0
      return this.matches('.setting-row, .preset-row') ? rowWidth ?? 0 : 0
    } },
    offsetWidth: { configurable: true, get() {
      if (this.parentElement?.classList.contains('beside-measure')) return labelWidth
      return this.parentElement?.classList.contains('segment-measure') ? segmentsWidth : 0
    } },
    clientHeight: { configurable: true, get() {
      if (this.classList.contains('panel-help')) return 60
      return this.classList.contains('settings-scroll') ? room ?? 0 : 0
    } },
    scrollHeight: { configurable: true, get() {
      if (this.classList.contains('panel-help')) return helpHeight
      if (!this.classList.contains('settings-scroll') || room === undefined) return 0
      return Math.max(room, this.querySelectorAll('.setting-row, .preset-row').length * 44 +
        this.querySelectorAll('.stepper').length * stepperExtra)
    } },
  })
})

afterEach(() => {
  app?.unmount()
  app = undefined
  host.remove()
  for (const name of ['clientHeight', 'clientWidth', 'offsetWidth'])
    delete (HTMLElement.prototype as unknown as Record<string, unknown>)[name]
  delete (HTMLElement.prototype as unknown as Record<string, unknown>).scrollHeight
  vi.unstubAllGlobals()
  vi.useRealTimers()
})

describe('settings panel', () => {
  it('opens over the mounted game on one page with ordered headings', async () => {
    await mount()
    const game = host.querySelector('.fixture-scene')
    expect(host.querySelector('.settings-panel')).toBeNull()
    await click('.settings-button')
    await settle()
    expect(host.querySelector('.fixture-scene')).toBe(game)
    expect(tabs()).toEqual(['Settings'])
    expect([...host.querySelectorAll('[data-group] h3')].map(heading => heading.textContent))
      .toEqual(['Performance', 'Display', 'Controls', 'Sound', 'Advanced'])
    // The preset row sits under the first heading.
    const [heading, preset_row] = element('[data-group]').children
    expect([heading!.tagName, preset_row!.classList.contains('preset-row')]).toEqual(['H3', true])
    expect(setting('frame_pacing')).not.toBeNull()
    expect(shownRows().slice(0, 2)).toEqual(['presets', 'refresh_rate'])
    expect(host.querySelector('select')).toBeNull()
    expect(document.activeElement).toBe(preset('balanced'))
    expect(selectedRow()).toBe('presets')
    await click('.panel-resume')
    await settle()
    expect(host.querySelector('.settings-panel')).toBeNull()
    expect(host.querySelector('.fixture-scene')).toBe(game)
    expect(document.activeElement).toBe(element('.settings-button'))
  })

  it('opens again where it was left, and measures nothing in between', async () => {
    const more = Array.from({ length: 6 }, (_, index) => ({ key: `more_${index}`, type: 'bool' as const,
      default: false, label: `More ${index}`, group: 'display' as const, applies: 'live' as const }))
    await open({ ...fixtureGame.manifest, settings: [...fixtureGame.manifest.settings, ...more] })
    await resize(100)
    // Rows of 44 from the list's top, moved by its scroll.
    vi.spyOn(HTMLElement.prototype, 'getBoundingClientRect').mockImplementation(function (this: HTMLElement) {
      const list = host.querySelector<HTMLElement>('.settings-scroll')
      const rows = [...host.querySelectorAll('.setting-group:not(.off) :is(.setting-row, .preset-row)')]
      const top = rows.includes(this) ? rows.indexOf(this) * 44 - (list?.scrollTop ?? 0) : 0
      return new DOMRect(0, top, 0, this === list ? 100 : 44)
    })
    await click('[data-tab="display"]')
    const rows = shownRows()
    expect(rows.length).toBeGreaterThan(3)
    setting(rows[2]!)!.querySelector<HTMLElement>('button, input')!.focus()
    await settle()
    element('.settings-scroll').scrollTop = 44
    const metrics = vi.spyOn(api, 'unsubscribe_metrics')
    await click('.panel-resume')
    await settle()
    expect(metrics).toHaveBeenCalled()
    expect(host.querySelector('.settings-panel')).toBeNull()
    await click('.settings-button')
    await settle()
    await settle()
    expect([currentTab(), selectedRow(), element('.settings-scroll').scrollTop]).toEqual(['Display', rows[2], 44])
    expect(setting(rows[2]!)!.contains(document.activeElement)).toBe(true)
    // Scrolled away from the selected row, the list stays and the focus comes to it.
    element('.settings-scroll').scrollTop = 0
    await click('.panel-resume')
    await click('.settings-button')
    await settle()
    await settle()
    expect([currentTab(), selectedRow(), element('.settings-scroll').scrollTop]).toEqual(['Display', rows[0], 0])
    vi.restoreAllMocks()
  })

  it('keeps its page for two minutes after closing, without measuring or taking Back', async () => {
    vi.useFakeTimers()
    CloseWatcherDouble.install()
    await mount()
    const subscribed = vi.spyOn(api, 'subscribe_metrics')
    const ended = vi.spyOn(api, 'unsubscribe_metrics')
    await click('.settings-button')
    await settle()
    const panel = element('.settings-panel')
    expect([subscribed.mock.calls.length, ended.mock.calls.length]).toEqual([1, 0])
    for (const [wait, same] of [[119_000, true], [120_000, false]] as const) {
      await click('.panel-resume')
      await settle()
      expect(host.querySelector('.settings-panel')).toBeNull()
      expect(subscribed.mock.calls.length).toBe(ended.mock.calls.length)
      expect(CloseWatcherDouble.open).toHaveLength(0)
      vi.advanceTimersByTime(wait)
      await settle()
      expect(subscribed.mock.calls.length).toBe(ended.mock.calls.length)
      await click('.settings-button')
      await settle()
      expect(element('.settings-panel') === panel).toBe(same)
      expect(subscribed.mock.calls.length).toBe(ended.mock.calls.length + 1)
      expect(CloseWatcherDouble.open).toHaveLength(1)
      // Time spent open does not count.
      vi.advanceTimersByTime(300_000)
      await settle()
      expect(host.querySelector('.settings-panel')).not.toBeNull()
    }
    expect(CloseWatcherDouble.back()).toBe(true)
    await settle()
    expect(host.querySelector('.settings-panel')).toBeNull()
  })

  it('shows what changed while its page was kept, and no edit that closing cut off', async () => {
    await open()
    const slider = () => setting('refresh_rate')!.querySelector<HTMLInputElement>('input')!
    const saved = slider().value
    slider().dispatchEvent(new Event('pointerdown'))
    slider().value = String(Number(saved) - 5)
    slider().dispatchEvent(new Event('input'))
    key(element('.settings-panel'), 'Escape')
    await settle()
    const rate = api.settings_state().saved.refresh_rate
    api.apply_preset('smooth', true)
    const next = api.settings_state().saved.refresh_rate
    await click('.settings-button')
    await settle()
    expect(slider().value).toBe(String(next))
    expect(preset('smooth')!.getAttribute('aria-pressed')).toBe('true')
    expect([rate, next].every(value => value !== undefined)).toBe(true)
  })

  it('remembers the place for one host', () => {
    const first = panelMemory('https://a.example')
    first.left = { tab: 'sound', row: 'x', scroll: 1, extent: '' }
    expect(panelMemory('https://a.example').left?.tab).toBe('sound')
    expect(panelMemory('https://b.example').left).toBeUndefined()
    expect(panelMemory('https://a.example').left).toBeUndefined()
  })

  it('has Close only as a sheet, and Escape closes', async () => {
    await open()
    expect(element('.settings-panel').classList.contains('wide')).toBe(true)
    expect(host.querySelector('.panel-close')).toBeNull()
    vi.stubGlobal('innerWidth', 400)
    vi.stubGlobal('innerHeight', 889)
    await resize()
    expect(element('.settings-panel').classList.contains('tall')).toBe(true)
    expect(element('[role="tablist"]').getAttribute('aria-orientation')).toBe('horizontal')
    await click('.panel-close')
    expect(host.querySelector('.settings-panel')).toBeNull()
    await click('.settings-button')
    key(element('.settings-panel'), 'Escape')
    await nextTick()
    expect(host.querySelector('.settings-panel')).toBeNull()
  })

  it('closes on Back, which then leaves the page as before', async () => {
    CloseWatcherDouble.install()
    await mount()
    expect(CloseWatcherDouble.back()).toBe(false)
    for (let round = 0; round < 2; round++) {
      await click('.settings-button')
      await settle()
      expect(CloseWatcherDouble.open).toHaveLength(1)
      expect(CloseWatcherDouble.back()).toBe(true)
      await settle()
      expect(host.querySelector('.settings-panel')).toBeNull()
      expect(document.activeElement).toBe(element('.settings-button'))
      expect(CloseWatcherDouble.back()).toBe(false)
    }
  })

  it.each(['Resume', 'Close', 'Escape', 'unmount'])('leaves nothing for Back to close after %s', async way => {
    CloseWatcherDouble.install()
    vi.stubGlobal('innerWidth', 400)
    vi.stubGlobal('innerHeight', 889)
    await open()
    expect(CloseWatcherDouble.open).toHaveLength(1)
    if (way === 'Resume') element('.panel-resume').click()
    else if (way === 'Close') element('.panel-close').click()
    else if (way === 'Escape') key(element('.settings-panel'), 'Escape')
    else {
      app!.unmount()
      app = undefined
    }
    await settle()
    expect(host.querySelector('.settings-panel')).toBeNull()
    expect(CloseWatcherDouble.back()).toBe(false)
  })

  it('offers Session first only when there is something in it', async () => {
    await open(fixtureGame.manifest, null)
    expect(tabs()).toEqual(['Session', 'Settings'])
    expect(currentTab()).toBe('Settings')
    await click('[data-tab="session"]')
    expect(element('.session-page').classList.contains('off')).toBe(false)
    expect(element('.leave').textContent).toBe('Leave session')
    expect(shownRows()).toEqual([])
  })

  it('pages by category when the rows do not fit, with presets in the first', async () => {
    room = 200
    await open()
    expect(tabs()).toEqual(['Performance', 'Display', 'Controls', 'Sound', 'Advanced'])
    expect(currentTab()).toBe('Performance')
    expect(shownRows()).toEqual(['presets', 'refresh_rate', 'effects_quality', 'freeze_background'])
    await click('[data-tab="display"]')
    expect(shownRows()).toEqual(['custom_scale', 'shell:show_stats_pill'])
    expect(selectedRow()).toBe('custom_scale')
  })

  it('moves along the categories with the arrow keys', async () => {
    room = 200
    await open()
    const list = element('[role="tablist"]')
    expect(list.getAttribute('aria-orientation')).toBe('vertical')
    key(list, 'ArrowDown')
    await nextTick()
    expect(currentTab()).toBe('Display')
    expect(document.activeElement).toBe(element('[data-tab="display"]'))
    key(list, 'End')
    await nextTick()
    expect(currentTab()).toBe('Advanced')
    key(list, 'ArrowDown')
    await nextTick()
    expect(currentTab()).toBe('Performance')
    expect([...list.querySelectorAll('[role="tab"]')].map(tab => tab.getAttribute('tabindex')))
      .toEqual(['0', '-1', '-1', '-1', '-1'])
  })

  it('keeps its pages when a row appears or goes, and decides again on a size change', async () => {
    // Exactly the rows shown on opening: presets and nine settings.
    room = 10 * 44
    await open()
    expect(tabs()).toEqual(['Settings'])
    element('[data-setting-key="custom_scale"] [role="switch"]').focus()
    await click('[data-setting-key="custom_scale"] [role="switch"]')
    expect(setting('render_scale')).not.toBeNull()
    await settle()
    expect(tabs()).toEqual(['Settings'])

    await resize(room)
    expect(tabs()).toEqual(['Performance', 'Display', 'Controls', 'Sound', 'Advanced'])
    expect(currentTab()).toBe('Display')
    expect(selectedRow()).toBe('custom_scale')
    expect(document.activeElement).toBe(element('[data-setting-key="custom_scale"] [role="switch"]'))

    await click('[data-setting-key="custom_scale"] [role="switch"]')
    await settle()
    expect(tabs()).toHaveLength(5)
    await resize(room)
    expect(tabs()).toEqual(['Settings'])
    expect(selectedRow()).toBe('custom_scale')
    expect(document.activeElement).toBe(element('[data-setting-key="custom_scale"] [role="switch"]'))
  })

  it('keeps visibleWhen values while hidden and omits native-only rows and presets', async () => {
    await open()
    expect(setting('native_renderer')).toBeNull()
    expect(preset('native_only')).toBeNull()
    expect(setting('render_scale')).toBeNull()
    await click('[data-setting-key="custom_scale"] [role="switch"]')
    api.change_settings({ render_scale: 0.7 })
    await nextTick()
    expect(setting('render_scale')!.querySelector('input')?.value).toBe('0.7')
    await click('[data-setting-key="custom_scale"] [role="switch"]')
    expect(setting('render_scale')).toBeNull()
    await click('[data-setting-key="custom_scale"] [role="switch"]')
    expect(setting('render_scale')!.querySelector('input')?.value).toBe('0.7')
  })

  it('applies presets and shows Custom when none matches', async () => {
    await open()
    expect(preset('balanced')?.getAttribute('aria-pressed')).toBe('true')
    await click('[data-preset-id="quality"]')
    expect(preset('quality')?.getAttribute('aria-pressed')).toBe('true')
    expect(preset('balanced')?.getAttribute('aria-pressed')).toBe('false')
    expect(api.settings_state().saved.refresh_rate).toBe(60)
    const input = element<HTMLInputElement>('[data-setting-key="refresh_rate"] input')
    expect(input.value).toBe('60')
    expect(element('.preset-row').textContent).not.toContain('Custom')
    input.value = '45'
    input.dispatchEvent(new Event('input'))
    await nextTick()
    expect(setting('refresh_rate')?.querySelector('output')?.textContent).toBe('45')
    input.dispatchEvent(new Event('change'))
    await nextTick()
    expect(api.settings_state().saved.refresh_rate).toBe(45)
    expect(preset('quality')?.getAttribute('aria-pressed')).toBe('false')
    expect(element('.preset-row').textContent).toContain('Custom')
  })

  it('shows one button for a single preset and every match among several', async () => {
    const { manifest } = fixtureGame
    await open({ settings: manifest.settings, presets: [manifest.presets[1]!] })
    expect(host.querySelectorAll('.preset-row button')).toHaveLength(1)
    expect(preset('balanced')?.getAttribute('aria-pressed')).toBe('true')
    app!.unmount()
    host.innerHTML = ''
    await open({ settings: manifest.settings, presets: [
      manifest.presets[1]!, { id: 'calm', label: 'Calm', values: { refresh_rate: 30 } },
    ] })
    expect([...host.querySelectorAll('.preset-row [aria-pressed="true"]')].map(button => button.textContent))
      .toEqual(['Balanced', 'Calm'])
  })

  it('steps through more than three choices and stops at the ends', async () => {
    const options = ['a', 'b', 'c', 'd'].map(value => ({ value, label: value.toUpperCase() }))
    await open({
      settings: [{ key: 'mode', type: 'enum', label: 'Mode', default: 'a', options, applies: 'live' }],
      presets: options.map(({ value }) => ({ id: value, label: value, values: { mode: value } })),
    })
    for (const row of ['[data-setting-key="mode"]', '.preset-row']) {
      const stepper = element(`${row} .stepper`)
      expect(stepper.getAttribute('role')).toBe('group')
      expect(stepper.getAttribute('aria-labelledby')).not.toBeNull()
    }
    const previous = element('[data-setting-key="mode"] [aria-label="Previous"]')
    const next = element('[data-setting-key="mode"] [aria-label="Next"]')
    expect(previous.getAttribute('aria-disabled')).toBe('true')
    expect(previous.hasAttribute('disabled')).toBe(false)
    previous.click()
    expect(api.settings.mode).toBe('a')
    for (let step = 0; step < 4; step++) await click('[data-setting-key="mode"] [aria-label="Next"]')
    expect(api.settings.mode).toBe('d')
    expect(next.getAttribute('aria-disabled')).toBe('true')
    expect(element('[data-setting-key="mode"] output').textContent).toBe('D')
    expect(preset('d')?.textContent).toBe('d')
  })

  it('uses segments only for two or three choices of at most twelve characters', async () => {
    const choice = (key: string, labels: string[]) => ({
      key, type: 'enum' as const, label: key, default: '0', applies: 'live' as const,
      options: labels.map((label, value) => ({ value: String(value), label })),
    })
    const presets = (labels: string[]) => labels.map((label, id) => ({ id: `p${id}`, label, values: { two: '0' } }))
    const settings = [
      choice('two', ['a'.repeat(12), '漢'.repeat(12)]), choice('long', ['a'.repeat(13), 'b']),
      choice('three', ['a', 'b', 'c']), choice('four', ['a', 'b', 'c', 'd']),
    ]
    const control = (row: string) => host.querySelector(`${row} .segments`) ? 'segments' : 'stepper'
    for (const [labels, expected] of [
      [['a'.repeat(13)], 'segments'], [['One', 'Two', 'Three'], 'segments'],
      [['One', 'a'.repeat(13)], 'stepper'], [['1', '2', '3', '4'], 'stepper'],
    ] as const) {
      await open({ settings, presets: presets([...labels]) })
      expect(control('.preset-row'), labels.join()).toBe(expected)
      expect(['two', 'long', 'three', 'four'].map(key => control(`[data-setting-key="${key}"]`)))
        .toEqual(['segments', 'stepper', 'segments', 'stepper'])
      app!.unmount()
      host.innerHTML = ''
    }
    app = undefined
  })

  it('updates the mounted fixture for live settings and names the control groups', async () => {
    await open()
    const group = element('[data-setting-key="effects_quality"] [role="group"]')
    expect(document.getElementById(group.getAttribute('aria-labelledby')!)?.textContent).toBe('Effects quality')
    expect(group.querySelector('[aria-pressed="true"]')?.textContent).toBe('Balanced')
    await click('[data-setting-key="effects_quality"] [data-value="low"]')
    expect(api.settings.effects_quality).toBe('low')
    expect(host.querySelector('.effects-low')).not.toBeNull()
    expect(preset('smooth')?.getAttribute('aria-pressed')).toBe('true')
  })

  it('selects the row that is tapped or focused and describes its control in the help strip', async () => {
    await open()
    await click('[data-setting-key="custom_scale"] .setting-label')
    expect(api.settings_state().saved.custom_scale).toBe(false)
    expect(selectedRow()).toBe('custom_scale')
    expect(help()).toBe('This device. Choose the resolution used for the game. Takes effect now.')
    const toggle = element('[data-setting-key="freeze_background"] [role="switch"]')
    toggle.focus()
    await nextTick()
    expect(help()).toBe('All seats. Reduce host work between frames. Reconnects the stream.')
    expect(toggle.getAttribute('aria-describedby')).toBe(element('.panel-help').id)
    expect(element('[data-setting-key="custom_scale"] [role="switch"]').hasAttribute('aria-describedby')).toBe(false)
    element('[data-setting-key="cache_assets"] [role="switch"]').focus()
    await nextTick()
    expect(help()).toContain('Takes effect next session.')
    expect(setting('refresh_rate')?.textContent).not.toMatch(/FPS|battery/)
  })

  it('marks All seats rows and asks before changing one', async () => {
    await open()
    expect(setting('freeze_background')!.querySelector('.kind-mark')?.textContent).toBe('All seats')
    expect(setting('custom_scale')!.querySelector('.kind-mark')).toBeNull()
    await click('[data-setting-key="freeze_background"] [role="switch"]')
    expect(element('[role="alertdialog"]').textContent).toContain('Change this for all seats?')
    expect(api.settings_state().saved.freeze_background).toBe(false)
    await click('.confirm-actions button:not(.confirm-primary)')
    expect(api.settings_state().saved.freeze_background).toBe(false)
    await click('[data-setting-key="freeze_background"] [role="switch"]')
    expect(element('.confirm-primary').textContent).toBe('Change')
    await click('.confirm-primary')
    expect(host.querySelector('[role="alertdialog"]')).toBeNull()
    expect(api.settings_state().saved.freeze_background).toBe(true)
    expect(api.settings.freeze_background).toBe(false)
    expect(host.textContent).not.toMatch(/everyone/i)
  })

  const mixed: SettingsManifest = {
    settings: [
      { key: 'shared', type: 'bool', label: 'Shared', default: false, scope: 'host', applies: 'live' },
      { key: 'rate', type: 'range', label: 'Rate', default: 0.8, min: 0.5, max: 1, step: 0.1, scope: 'host', applies: 'live' },
      { key: 'own', type: 'bool', label: 'Own', default: false, applies: 'live' },
      { key: 'native', type: 'bool', label: 'Native', default: false, scope: 'host', platforms: ['native'] },
    ],
    presets: [
      { id: 'changes', label: 'Changes', values: { shared: true, rate: 0.8, own: true } },
      { id: 'matches', label: 'Matches', values: { shared: false, rate: 0.5 + 0.1 + 0.1 + 0.1, own: true } },
      { id: 'elsewhere', label: 'Elsewhere', values: { native: true, own: true } },
    ],
  }

  it('asks about a mixed preset only when an All seats value changes', async () => {
    await open(mixed)
    expect(element('.preset-row .kind-mark').textContent).toBe('All seats')
    await click('[data-preset-id="matches"]')
    expect(host.querySelector('[role="alertdialog"]')).toBeNull()
    expect(api.settings.own).toBe(true)
    api.change_settings({ own: false })
    await click('[data-preset-id="elsewhere"]')
    expect(host.querySelector('[role="alertdialog"]')).toBeNull()
    expect(api.settings.own).toBe(true)
    api.change_settings({ own: false })
    await click('[data-preset-id="changes"]')
    const dialog = element('[role="alertdialog"]').textContent
    expect(dialog).toContain('Shared')
    expect(dialog).not.toContain('Rate')
    expect(dialog).not.toContain('Own')
    expect(api.settings.own).toBe(false)
    await click('.confirm-primary')
    expect(api.settings).toMatchObject({ shared: true, own: true })
  })

  async function openSession(manifest: SettingsManifest, allowed: boolean) {
    const access = ref(allowed)
    await open(manifest, fixtureGame, { hostAccess: () => access.value, inputEcho: false }, access)
    return access
  }
  const dialog = () => host.querySelector('[role="alertdialog"]')
  const button = (selector: string) => element<HTMLButtonElement>(selector)

  it('lets a view-only player apply a preset that changes nothing on the host', async () => {
    await openSession(mixed, false)
    for (const id of ['matches', 'elsewhere']) {
      api.change_settings({ own: false })
      await click(`[data-preset-id="${id}"]`)
      expect(api.settings.own).toBe(true)
      expect(host.querySelector('.settings-error')).toBeNull()
    }
    expect(button('[data-preset-id="changes"]').disabled).toBe(true)
    await click('[data-preset-id="changes"]')
    expect(api.settings.shared).toBe(false)
  })

  it('says a session is view only and disables only what goes to the host', async () => {
    const access = await openSession(fixtureGame.manifest, false)
    expect(element('.view-only').textContent).toBe('View only. The host has not given you control.')
    expect(button('[data-setting-key="freeze_background"] [role="switch"]').disabled).toBe(true)
    expect(button('[data-setting-key="custom_scale"] [role="switch"]').disabled).toBe(false)
    expect(button('[data-preset-id="quality"]').disabled).toBe(false)
    access.value = true
    await settle()
    expect(host.querySelector('.view-only')).toBeNull()
    expect(button('[data-setting-key="freeze_background"] [role="switch"]').disabled).toBe(false)
  })

  it('opens on the first control that can be used', async () => {
    await openSession({ settings: mixed.settings, presets: [mixed.presets[0]!] }, false)
    expect(document.activeElement).toBe(element('[data-setting-key="own"] [role="switch"]'))
    expect(selectedRow()).toBe('own')
  })

  it('lists the old and new values, keeps focus inside and cancels on Escape', async () => {
    await open(mixed)
    api.change_settings({ rate: 0.6 }, true)
    await nextTick()
    const opener = button('[data-preset-id="changes"]')
    opener.focus()
    opener.click()
    await settle()
    expect([...dialog()!.querySelectorAll('li')].map(line => line.textContent))
      .toEqual(['Shared: Off → On', 'Rate: 0.6 → 0.8'])
    const [cancel, confirm] = [...dialog()!.querySelectorAll('button')]
    expect(document.activeElement).toBe(cancel)
    key(cancel!, 'Tab')
    expect(document.activeElement).toBe(confirm)
    key(confirm!, 'Tab')
    expect(document.activeElement).toBe(cancel)
    key(cancel!, 'Escape')
    await settle()
    expect(dialog()).toBeNull()
    expect(host.querySelector('.settings-panel')).not.toBeNull()
    expect(document.activeElement).toBe(opener)
    expect(api.settings.shared).toBe(false)
    expect(api.settings.own).toBe(false)
  })

  it('closes the dialog when control of the host is lost', async () => {
    const access = await openSession(fixtureGame.manifest, true)
    const toggle = button('[data-setting-key="freeze_background"] [role="switch"]')
    toggle.focus()
    toggle.click()
    await settle()
    expect(dialog()).not.toBeNull()
    access.value = false
    await settle()
    expect(dialog()).toBeNull()
    expect(api.settings_state().saved.freeze_background).toBe(false)
    expect(element('.settings-panel').contains(document.activeElement)).toBe(true)
    expect(document.activeElement?.matches(':disabled')).toBe(false)
  })

  const rates = (scope: 'device' | 'host'): SettingsManifest => ({
    settings: [{ key: 'rate', type: 'range', label: 'Rate', default: 50, min: 0, max: 100, step: 1, scope, applies: 'live' }],
    presets: [],
  })
  async function slider(scope: 'device' | 'host' = 'device') {
    vi.useFakeTimers()
    await open(rates(scope))
    const input = element<HTMLInputElement>('input[type="range"]')
    input.focus()
    const changed = vi.spyOn(api, 'change_settings')
    return { input, changed, output: () => element('.range-control output').textContent }
  }
  const pointer = (target: Element, type: string) => target.dispatchEvent(new PointerEvent(type, { bubbles: true }))
  function drag(input: HTMLInputElement, value: number) {
    input.value = String(value)
    input.dispatchEvent(new Event('input'))
  }

  it('asks once for ten quick key presses, after a pause', async () => {
    const { input, changed, output } = await slider()
    for (let press = 0; press < 10; press++) {
      key(input, 'ArrowRight')
      vi.advanceTimersByTime(100)
    }
    await nextTick()
    expect(output()).toBe('60')
    expect(input.value).toBe('60')
    vi.advanceTimersByTime(499)
    expect(changed).not.toHaveBeenCalled()
    vi.advanceTimersByTime(1)
    await nextTick()
    expect(changed.mock.calls).toEqual([[{ rate: 60 }, false]])
    expect(input.value).toBe('60')
  })

  it('commits a key edit on Enter and when the row loses focus', async () => {
    const { input, changed } = await slider()
    key(input, 'End')
    key(input, 'Enter')
    expect(changed.mock.calls).toEqual([[{ rate: 100 }, false]])
    await nextTick()
    key(input, 'PageDown')
    element('.panel-resume').focus()
    expect(changed.mock.calls[1]).toEqual([{ rate: 90 }, false])
    vi.advanceTimersByTime(600)
    expect(changed).toHaveBeenCalledTimes(2)
  })

  async function escape(input: HTMLInputElement) {
    // The clock is faked, and Vue ignores an event as old as its listener.
    vi.advanceTimersByTime(1)
    key(input, 'Escape')
    await settle()
  }

  it('applies an unsent number on Escape when it would not ask, and closes', async () => {
    const { input, changed } = await slider()
    key(input, 'ArrowLeft')
    await escape(input)
    expect(changed.mock.calls).toEqual([[{ rate: 49 }, false]])
    expect(host.querySelector('.settings-panel')).toBeNull()
    expect(api.settings.rate).toBe(49)
  })

  it('drops an unsent number on Escape when it would ask, and closes', async () => {
    const { input, changed } = await slider('host')
    key(input, 'ArrowLeft')
    await escape(input)
    vi.advanceTimersByTime(600)
    expect(changed).not.toHaveBeenCalled()
    expect(host.querySelector('.settings-panel')).toBeNull()
    expect(api.settings_state().saved.rate).toBe(50)
  })

  it('asks about an unsent number on Back, and closes on a later Back', async () => {
    CloseWatcherDouble.install()
    const { input } = await slider('host')
    input.focus()
    key(input, 'ArrowLeft')
    expect(CloseWatcherDouble.back()).toBe(true)
    await settle()
    expect(host.querySelector('[role="alertdialog"]')).not.toBeNull()
    expect(host.querySelector('.settings-panel')).not.toBeNull()
    await click('.confirm-actions button:not(.confirm-primary)')
    await settle()
    expect(CloseWatcherDouble.back()).toBe(true)
    await settle()
    expect(host.querySelector('.settings-panel')).toBeNull()
    expect(CloseWatcherDouble.back()).toBe(false)
  })

  it('asks about an unsent number when the row loses focus, and stays open', async () => {
    const { input, changed } = await slider('host')
    key(input, 'ArrowLeft')
    element('.panel-resume').focus()
    element('.panel-resume').click()
    await settle()
    expect(changed.mock.calls).toEqual([[{ rate: 49 }, false]])
    expect(dialog()!.querySelector('li')!.textContent).toBe('Rate: 50 → 49')
    expect(host.querySelector('.settings-panel')).not.toBeNull()
  })

  it('keeps the value being edited when an update arrives', async () => {
    const { input, changed, output } = await slider()
    pointer(input, 'pointerdown')
    api.change_settings({ rate: 10 })
    await nextTick()
    expect(input.value).toBe('50')
    drag(input, 70)
    api.change_settings({ rate: 20 })
    await nextTick()
    expect([input.value, output()]).toEqual(['70', '70'])
    input.dispatchEvent(new Event('change'))
    pointer(input, 'pointerup')
    await nextTick()
    expect(api.settings.rate).toBe(70)

    key(input, 'ArrowRight')
    api.change_settings({ rate: 30 })
    await nextTick()
    expect([input.value, output()]).toEqual(['71', '71'])
    vi.advanceTimersByTime(600)
    await nextTick()
    expect(api.settings.rate).toBe(71)

    // A press that moves nothing takes the update when it ends.
    changed.mockClear()
    pointer(input, 'pointerdown')
    api.change_settings({ rate: 40 })
    await nextTick()
    expect(input.value).toBe('71')
    pointer(input, 'pointerup')
    await nextTick()
    expect(input.value).toBe('40')
    expect(changed).toHaveBeenCalledOnce()
    // A release without a change event still commits the drag.
    pointer(input, 'pointerdown')
    drag(input, 80)
    pointer(input, 'pointerup')
    await nextTick()
    expect(api.settings.rate).toBe(80)
  })

  it('puts who a change reaches first and lets a long help be focused', async () => {
    await open()
    await click('[data-setting-key="freeze_background"] .setting-label')
    expect(element('.panel-help b').textContent).toBe('All seats.')
    expect(element('.panel-help b').classList.contains('all-seats')).toBe(true)
    expect(element('.panel-help').hasAttribute('tabindex')).toBe(false)
    helpHeight = 200
    await click('[data-setting-key="custom_scale"] .setting-label')
    await settle()
    expect(element('.panel-help b').classList.contains('all-seats')).toBe(false)
    expect(element('.panel-help').getAttribute('tabindex')).toBe('0')
  })

  it('steps instead of wrapping segments that do not fit on one line, keeping focus', async () => {
    const observers: (() => void)[] = []
    vi.stubGlobal('ResizeObserver', class {
      constructor(changed: () => void) { observers.push(changed) }
      observe() {}
      disconnect() {}
    })
    vi.stubGlobal('requestAnimationFrame', (run: FrameRequestCallback) => { run(0); return 1 })
    const resized = async () => {
      for (const observed of observers) observed()
      await settle()
    }
    rowWidth = 300
    segmentsWidth = 200
    await open()
    const row = '[data-setting-key="effects_quality"]'
    element(`${row} [data-value="balanced"]`).focus()

    // The same labels at a larger text size.
    segmentsWidth = 320
    await resized()
    expect(host.querySelector(`${row} .segments`)).toBeNull()
    expect(element(`${row} .stepper output`).textContent).toBe('Balanced')
    expect(element('.preset-row .stepper output').textContent).toBe('Balanced')
    expect(document.activeElement).toBe(element(`${row} [aria-label="Previous"]`))

    rowWidth = 320
    await resized()
    expect(host.querySelector(`${row} .stepper`)).toBeNull()
    expect(document.activeElement).toBe(element(`${row} [data-value="balanced"]`))
  })

  it('decides the pages again when the text size changes, not when only the list does', async () => {
    let observed = () => {}
    vi.stubGlobal('ResizeObserver', class {
      constructor(changed: () => void) { observed = changed }
      observe() {}
      disconnect() {}
    })
    const frame = async () => {
      observed()
      await new Promise(done => requestAnimationFrame(done))
      await settle()
    }
    room = 10 * 44
    await open()
    // A grown help strip leaves less room for the list.
    room = 200
    await frame()
    expect(tabs()).toEqual(['Settings'])
    document.documentElement.style.fontSize = '32px'
    try {
      await frame()
      expect(tabs()).toHaveLength(5)
    } finally {
      document.documentElement.style.fontSize = ''
    }
  })

  it('asks again when the list changed under the open dialog, and never sends what it did not list', async () => {
    await open(mixed)
    api.change_settings({ rate: 0.8 }, true)
    await nextTick()
    await click('[data-preset-id="changes"]')
    const lines = () => [...dialog()!.querySelectorAll('li')].map(line => line.textContent)
    expect(lines()).toEqual(['Shared: Off → On'])
    // The host moves the setting that matched and was not listed.
    api.change_settings({ rate: 0.6 }, true)
    element('.confirm-primary').focus()
    await click('.confirm-primary')
    await settle()
    expect(api.settings_state().saved).toMatchObject({ shared: false, rate: 0.6, own: false })
    expect(lines()).toEqual(['Shared: Off → On', 'Rate: 0.6 → 0.8'])
    expect(document.activeElement).toBe(element('.confirm-actions button:not(.confirm-primary)'))
    await click('.confirm-primary')
    expect(dialog()).toBeNull()
    expect(api.settings_state().saved).toMatchObject({ shared: true, rate: 0.8, own: true })
  })

  it('applies the rest without asking once nothing would change for all seats', async () => {
    await open(mixed)
    api.change_settings({ rate: 0.8 }, true)
    await nextTick()
    await click('[data-preset-id="changes"]')
    api.change_settings({ shared: true }, true)
    await click('.confirm-primary')
    await settle()
    expect(dialog()).toBeNull()
    expect(api.settings_state().saved).toMatchObject({ shared: true, rate: 0.8, own: true })
  })

  const reach: SettingsManifest = {
    settings: [
      { key: 'own', type: 'bool', label: 'Own', default: false, applies: 'live' },
      { key: 'shared', type: 'bool', label: 'Shared', default: false, scope: 'host', applies: 'reconnect' },
    ],
    presets: [
      { id: 'mine', label: 'Mine', hint: 'Only here', values: { own: true } },
      { id: 'ours', label: 'Ours', hint: 'Every seat', values: { shared: true } },
    ],
  }
  const mark = () => host.querySelector('.preset-row .kind-mark')?.textContent

  it('says the kind and timing of the preset it shows or has focus on, not of all of them', async () => {
    await open(reach)
    // Custom, and opening focuses the first preset: a device one.
    expect(document.activeElement).toBe(preset('mine'))
    expect(mark()).toBeUndefined()
    expect(help()).toBe('This device. Only here. Takes effect now.')
    element('.panel-resume').focus()
    await nextTick()
    expect([mark(), help()]).toEqual([undefined, ''])
    preset('ours')!.focus()
    await nextTick()
    expect(mark()).toBe('All seats')
    expect(help()).toBe('All seats. Every seat. Reconnects the stream.')
    // The preset shown once focus has left.
    element('.panel-resume').focus()
    api.change_settings({ own: true })
    await nextTick()
    expect(mark()).toBeUndefined()
    expect(help()).toBe('This device. Only here. Takes effect now.')
  })

  it('reads a stepper\'s preset from the one it shows', async () => {
    const presets = [...reach.presets, { id: 'c', label: 'C', values: { own: true } }, { id: 'd', label: 'D', values: { own: true } }]
    await open({ settings: reach.settings, presets })
    expect(element('.preset-row .stepper output').textContent).toBe('Custom')
    expect(mark()).toBeUndefined()
    await click('.preset-row [aria-label="Next"]')
    expect(element('.preset-row .stepper output').textContent).toBe('Mine')
    expect(mark()).toBeUndefined()
    expect(help()).toBe('This device. Only here. Takes effect now.')
    // A host preset matches too, and the stepper does not show it.
    api.change_settings({ shared: true }, true)
    await nextTick()
    expect(mark()).toBeUndefined()
  })

  it('shows, submits and lists a very small range tick by tick', async () => {
    await open({ settings: [{
      key: 'tiny', type: 'range', label: 'Tiny', default: 0, min: 0, max: 1e-9, step: 1e-11,
      scope: 'host', applies: 'live',
    }], presets: [] })
    const input = element<HTMLInputElement>('[data-setting-key="tiny"] input')
    const output = () => element('[data-setting-key="tiny"] output').textContent
    input.focus()
    key(input, 'ArrowRight')
    await nextTick()
    expect(output()).toBe('0.00000000001')
    key(input, 'Enter')
    await nextTick()
    expect(element('[role="alertdialog"] li').textContent).toBe('Tiny: 0.00000000000 → 0.00000000001')
    await click('.confirm-primary')
    expect(api.settings.tiny).toBe(1e-11)
    expect(output()).toBe('0.00000000001')
  })

  it('opens and steps a range wider than a number can hold', async () => {
    await open({ settings: [{
      key: 'wide', type: 'range', label: 'Wide', default: 0, min: -1e308, max: 1e308, step: 1e308, applies: 'live',
    }], presets: [] })
    const input = element<HTMLInputElement>('[data-setting-key="wide"] input')
    input.focus()
    for (const [name, value] of [['End', 1e308], ['ArrowLeft', 0], ['Home', -1e308], ['ArrowRight', 0]] as const) {
      key(input, name)
      key(input, 'Enter')
      await nextTick()
      expect([name, api.settings.wide]).toEqual([name, value])
    }
    expect(host.querySelector('.settings-error')).toBeNull()
  })

  it('chooses a range endpoint that shortening would push out of bounds', async () => {
    const third = (key: string, min: number, max: number) => ({
      key, type: 'range' as const, label: key, min, max, step: 1 / 3, default: 1 / 3, applies: 'live' as const,
    })
    await open({ settings: [third('low', 1 / 3, 1), third('high', 0, 2 / 3)], presets: [] })
    for (const [setting, name, value] of [['low', 'End', 1], ['low', 'Home', 1 / 3], ['high', 'End', 2 / 3]] as const) {
      const input = element<HTMLInputElement>(`[data-setting-key="${setting}"] input`)
      input.focus()
      key(input, name)
      key(input, 'Enter')
      await nextTick()
      expect(host.querySelector('.settings-error'), `${setting} ${name}`).toBeNull()
      expect([setting, name, api.settings[setting]]).toEqual([setting, name, value])
    }
  })

  it('steps through every preset though earlier ones still match', async () => {
    const keys = ['one', 'two', 'three', 'four']
    await open({
      settings: keys.map(key => ({ key, label: key, type: 'bool' as const, default: false, applies: 'live' as const })),
      presets: keys.map(key => ({ id: key, label: key, hint: `Turns on ${key}`, values: { [key]: true } })),
    })
    const shown = () => element('.preset-row .stepper output').textContent
    const seen: string[] = []
    for (let step = 0; step < 4; step++) {
      await click('.preset-row [aria-label="Next"]')
      seen.push(shown()!)
      expect(help()).toContain(`Turns on ${shown()}.`)
    }
    expect(seen).toEqual(keys)
    expect(element('.preset-row [aria-label="Next"]').getAttribute('aria-disabled')).toBe('true')
    for (let step = 0; step < 3; step++) {
      await click('.preset-row [aria-label="Previous"]')
      seen.push(shown()!)
    }
    expect(seen.slice(4)).toEqual(['three', 'two', 'one'])
    // The one applied last stops matching: the first match is shown again.
    await click('.preset-row [aria-label="Next"]')
    api.change_settings({ two: false })
    await nextTick()
    expect(shown()).toBe('one')
  })

  it('keeps every matching preset pressed among segments', async () => {
    await open({
      settings: ['one', 'two'].map(key => ({ key, label: key, type: 'bool' as const, default: false, applies: 'live' as const })),
      presets: [{ id: 'one', label: 'One', values: { one: true } }, { id: 'two', label: 'Two', values: { two: true } }],
    })
    await click('[data-preset-id="one"]')
    await click('[data-preset-id="two"]')
    expect(host.querySelectorAll('.preset-row [aria-pressed="true"]')).toHaveLength(2)
  })

  for (const [where, order] of [
    ['at the beginning', ['shared', 'a', 'b', 'c']], ['in the middle', ['a', 'shared', 'b', 'c']],
    ['at the end', ['a', 'b', 'c', 'shared']],
  ] as const) {
    it(`steps past a preset a view-only player cannot apply ${where}`, async () => {
      const permitted = ['a', 'b', 'c']
      await openSession({
        settings: [
          ...permitted.map(key => ({ key, label: key, type: 'bool' as const, default: false, applies: 'live' as const })),
          { key: 'shared', label: 'Shared', type: 'bool' as const, default: false, scope: 'host' as const },
        ],
        presets: order.map(key => ({ id: key, label: key, values: { [key]: true } })),
      }, false)
      const arrow = (name: string) => button(`.preset-row [aria-label="${name}"]`)
      const shown = () => element('.preset-row .stepper output').textContent
      const off = (name: string) => [arrow(name).getAttribute('aria-disabled'), arrow(name).disabled]
      expect(shown()).toBe('Custom')
      expect(off('Previous')).toEqual(['true', false])
      expect(off('Next')).toEqual(['false', false])
      const seen: string[] = []
      for (let step = 0; step < 3; step++) {
        await click('.preset-row [aria-label="Next"]')
        seen.push(shown()!)
      }
      expect(seen).toEqual(permitted)
      expect(off('Next')).toEqual(['true', false])
      for (let step = 0; step < 2; step++) await click('.preset-row [aria-label="Previous"]')
      expect(shown()).toBe('a')
      expect(off('Previous')).toEqual(['true', false])
      expect(api.settings.shared).toBe(false)
      expect(host.querySelector('.settings-error')).toBeNull()
    })
  }

  it('selects one row when a setting is keyed like the preset row', async () => {
    await open({
      settings: [
        { key: 'presets', label: 'Shared', type: 'bool', default: false, scope: 'host', applies: 'live' },
        { key: 'own', label: 'Own', type: 'bool', default: false, applies: 'live' },
      ],
      presets: [{ id: 'mine', label: 'Mine', hint: 'Only here', values: { own: true } }],
    })
    const selected = () => host.querySelectorAll('[data-selected]').length
    expect([selected(), help()]).toEqual([1, 'This device. Only here. Takes effect now.'])
    element('[data-setting-key="presets"] [role="switch"]').focus()
    await nextTick()
    expect([selected(), help()]).toEqual([1, 'All seats. Takes effect now.'])
  })

  it('takes a preset\'s timing only from what this platform supports', async () => {
    await open({
      settings: [
        { key: 'own', label: 'Own', type: 'bool', default: false, applies: 'live' },
        { key: 'far', label: 'Far', type: 'bool', default: false, scope: 'host', applies: 'session', platforms: ['native'] },
      ],
      presets: [{ id: 'mine', label: 'Mine', values: { own: true, far: true } }],
    })
    expect(help()).toBe('This device. Takes effect now.')
  })

  it('counts the label beside segments, and gives a control below it the whole line', async () => {
    const row = '[data-setting-key="effects_quality"]'
    rowWidth = 400
    segmentsWidth = 300
    labelWidth = 150
    await open()
    expect(host.querySelector(`${row} .stepper`)).not.toBeNull()
    app!.unmount()
    host.innerHTML = ''
    // Not even a stepper fits beside this label, so the control goes below it.
    labelWidth = 450
    await open()
    expect(host.querySelector(`${row} .segments`)).not.toBeNull()
  })

  for (const [change, from, to] of [['wider', 200, 400], ['narrower', 400, 200]] as const) {
    it(`decides the pages from the rows as a ${change} panel draws them`, async () => {
      // No observer runs: only the panel itself can bring the rows up to date.
      vi.stubGlobal('ResizeObserver', class { observe() {} disconnect() {} })
      segmentsWidth = 300
      stepperExtra = 2000
      room = 2000
      rowWidth = from
      await open()
      element('[data-setting-key="freeze_background"] [role="switch"]').focus()
      // Its page may hide other rows with segments.
      await nextTick()
      rowWidth = to
      await resize(2000)
      const tabsAfter = tabs()
      expect(tabsAfter.length).toBe(to > from ? 1 : 5)
      expect(selectedRow()).toBe('freeze_background')
      expect(document.activeElement).toBe(element('[data-setting-key="freeze_background"] [role="switch"]'))
      app!.unmount()
      host.innerHTML = ''
      await open()
      expect(tabs()).toEqual(tabsAfter)
    })
  }

  it('keeps focus on a category tab when the pages merge or split', async () => {
    room = 200
    await open(fixtureGame.manifest, null)
    await click('[data-tab="display"]')
    element('[data-tab="display"]').focus()
    // Still paged: the same page's tab.
    await resize(250)
    expect(document.activeElement).toBe(element('[data-tab="display"]'))
    // Merged: the current page's tab.
    await resize()
    expect(tabs()).toEqual(['Session', 'Settings'])
    expect(document.activeElement).toBe(element('[data-tab="settings"]'))
    await resize(200)
    expect(currentTab()).not.toBe('Settings')
    expect(document.activeElement).toBe(host.querySelector('[role="tab"][aria-selected="true"]'))
    await click('[data-tab="session"]')
    element('[data-tab="session"]').focus()
    await resize()
    expect(document.activeElement).toBe(element('[data-tab="session"]'))
  })

  it('leaves the player on the page a vanished category sent them to', async () => {
    const flag = (key: string, more: object = {}) =>
      ({ key, label: key, type: 'bool' as const, default: false, group: 'display' as const, applies: 'live' as const, ...more })
    room = 200
    await open({ settings: [
      flag('mode', { scope: 'host', default: true }),
      ...Array.from({ length: 7 }, (_, index) => flag(`own${index + 1}`)),
      flag('perf', { group: 'performance', visibleWhen: { key: 'mode', equals: true } }),
    ], presets: [] })
    const control = (key: string) => element(`[data-setting-key="${key}"] [role="switch"]`)
    const host_mode = async (on: boolean) => {
      api.acceptHostSettings({ mode: on })
      await settle()
    }
    expect(currentTab()).toBe('Performance')
    await host_mode(false)
    expect([currentTab(), selectedRow()]).toEqual(['Display', 'mode'])
    control('own1').focus()
    await nextTick()
    await host_mode(true)
    expect([currentTab(), selectedRow()]).toEqual(['Display', 'own1'])
    expect(document.activeElement).toBe(control('own1'))

    // The focused row goes with its page: focus stays in the panel.
    await click('[data-tab="performance"]')
    control('perf').focus()
    await nextTick()
    await host_mode(false)
    expect([currentTab(), selectedRow()]).toEqual(['Display', 'mode'])
    expect(document.activeElement).toBe(control('mode'))
    await host_mode(true)
    expect([currentTab(), selectedRow()]).toEqual(['Display', 'mode'])
    expect(document.activeElement).toBe(control('mode'))

    // The same for the focused tab.
    await click('[data-tab="performance"]')
    element('[data-tab="performance"]').focus()
    await host_mode(false)
    expect(document.activeElement).toBe(element('[data-tab="display"]'))
  })

  it('shows each row\'s help, and each preset\'s, from its start', async () => {
    const flag = (key: string) => ({ key, label: key, type: 'bool' as const, default: false, applies: 'live' as const, help: key })
    helpHeight = 200
    await open({
      settings: [flag('one'), flag('two')],
      presets: ['a', 'b'].map(id => ({ id, label: id, hint: id, values: { one: id === 'a' } })),
    })
    const strip = element('.panel-help')
    for (const target of ['[data-setting-key="one"] [role="switch"]', '[data-preset-id="a"]',
      '[data-preset-id="b"]', '[data-setting-key="two"] [role="switch"]']) {
      strip.scrollTop = 40
      element(target).focus()
      await settle()
      expect(strip.scrollTop, target).toBe(0)
    }
    // The same row keeps the reader's place.
    strip.scrollTop = 40
    await click('[data-setting-key="two"] [role="switch"]')
    await settle()
    expect(strip.scrollTop).toBe(40)
  })

  it('names the group of an oversized list that has only one', async () => {
    room = 30
    await open({ settings: [{ key: 'contrast', type: 'bool', label: 'High contrast', default: false, group: 'display' }], presets: [] })
    expect(tabs()).toEqual(['Display'])
  })
})

it.each([true, false])('groups independent device motion switches under Performance (shaders %s)', async hostShaders => {
  api = new WasmCoreAdapter(core, fixtureGame.manifest, {})
  app = createApp(SettingsPanel, { api, joining: true, statsPillOn: false, viewOnly: true, hostShaders })
  app.mount(host)
  await settle()
  const resolution = element('[data-setting-key="shell:picture_resolution"]')
  expect(resolution.closest('[data-group]')?.getAttribute('data-group')).toBe('performance')
  expect(resolution.nextElementSibling?.getAttribute('data-setting-key')).toBe(hostShaders ? 'shell:moving_effects' : 'shell:moving_particles')
  expect(resolution.querySelector('.setting-label')!.textContent).toBe('Picture resolution')
  const choices = [...resolution.querySelectorAll<HTMLButtonElement>('[data-value]')]
  expect(choices.map(choice => choice.textContent)).toEqual(['100%', '75%', '50%'])
  expect(choices[0].getAttribute('aria-pressed')).toBe('true')
  choices[1].click()
  await settle()
  expect(choices[1].getAttribute('aria-pressed')).toBe('true')
  expect(localStorage.getItem('picture-resolution')).toBe('0.75')
  expect(api.settings_state().saved).not.toHaveProperty('shell:picture_resolution')
  choices[0].click()
  await settle()
  const rows = [...host.querySelectorAll('[data-setting-key^="shell:moving_"]')]
  expect(rows.map(row => row.closest('[data-group]')?.getAttribute('data-group')))
    .toEqual(Array(hostShaders ? 3 : 2).fill('performance'))
  expect(rows.map(row => row.querySelector('.setting-label')!.textContent))
    .toEqual([...(hostShaders ? ['Moving effects'] : []), 'Moving particles', 'Moving background'])
  for (const row of rows) {
    const button = row.querySelector('button')!
    expect(button.disabled).toBe(false)
    expect(button.getAttribute('aria-checked')).toBe('true')
    button.click()
    await settle()
    expect(button.getAttribute('aria-checked')).toBe('false')
    expect(rows.filter(other => other.querySelector('button')!.getAttribute('aria-checked') === 'false')).toEqual([row])
    expect(api.settings_state().saved).not.toHaveProperty(row.getAttribute('data-setting-key')!)
    button.click()
    await settle()
  }
})

it('puts this device’s sound before the game’s and lets a viewer use it', async () => {
  await open({ settings: [
    { key: 'effects', type: 'bool', default: false, label: 'Effects', group: 'sound', scope: 'host' },
  ], presets: [] }, null, undefined, ref(false))
  const rows = element('[data-group="sound"]')
  expect([...rows.querySelectorAll('.setting-label')].map(row => row.textContent))
    .toEqual(['Sound', 'Sound volume', 'Effects'])
  const sound = '[data-setting-key="shell:sound"] button'
  const volume = element<HTMLInputElement>('[data-setting-key="shell:sound-volume"] input')
  expect(volume.disabled).toBe(true)
  expect(volume.step).toBe('5')
  expect(volume.value).toBe('100')
  await click(sound)
  expect(volume.disabled).toBe(false)
  expect(element<HTMLButtonElement>('[data-setting-key="effects"] button').disabled).toBe(true)
  await click(sound)
  expect(volume.disabled).toBe(true)
})

it.each([
  'Tap to start the sound',
  'The host cannot send sound now. Turn Sound off and on to try again.',
  'The sound connection was lost. Turn Sound off and on to try again.',
])('keeps the sound notice visible independently of row help: %s', async reason => {
  preferences.sound = true
  try {
    const soundReason = ref(reason)
    api = new WasmCoreAdapter(core, { settings: [], presets: [] }, {})
    app = createApp(App, { api, soundReason })
    app.mount(host)
    await click('.settings-button')
    await settle()
    expect(selectedRow()).toBe('shell:picture_resolution')
    expect(element('.panel-banner').textContent).toContain(reason)
    element('[data-setting-key="shell:sound-volume"] input').focus()
    await settle()
    expect(selectedRow()).toBe('shell:sound-volume')
    expect(element('.panel-banner').textContent).toContain(reason)
    expect(help()).toBe('This device. Takes effect now.')
    element('[data-setting-key="shell:sound"] button').focus()
    await settle()
    expect(help()).toContain(reason)
    expect(help()).not.toContain('Takes effect now.')
    soundReason.value = ''
    await settle()
    expect(host.textContent).not.toContain(reason)
  } finally { preferences.sound = false }
})

it('explains that both sound controls apply next session outside play', async () => {
  app = createApp(SettingsPanel, { joining: true, statsPillOn: false })
  app.mount(host)
  await settle()
  await settle()
  await click('[data-tab="sound"]')
  const sound = '[data-setting-key="shell:sound"] button'
  element(sound).focus()
  await settle()
  expect(help()).toBe('This device. Takes effect next session.')
  await click(sound)
  try {
    element('[data-setting-key="shell:sound-volume"] input').focus()
    await settle()
    expect(selectedRow()).toBe('shell:sound-volume')
    expect(help()).toBe('This device. Takes effect next session.')
  } finally { preferences.sound = false }
})
