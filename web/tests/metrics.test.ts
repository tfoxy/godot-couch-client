import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import type { MetricsSnapshot } from '../src/core-api'
import { WasmCoreAdapter } from '../src/wasm-core'
import { core, live_sessions } from './test-core'
import { fixturePack } from '../src/fixture-pack'
import { IntersectionDouble } from './intersection-double'

let api: WasmCoreAdapter
let root: HTMLElement
let foreground: boolean

function surface() {
  const el = document.createElement('div')
  root.append(el)
  return el
}
function show(el: HTMLElement, visible = true) { IntersectionDouble.show(el, visible) }
function setForeground(visible: boolean) {
  foreground = visible
  document.dispatchEvent(new Event('visibilitychange'))
}
function expectStopped(subscriptions: number) {
  expect(api.metricsState).toEqual({ run: 0, buffers: 0, samples: 0, subscriptions })
  expect(vi.getTimerCount()).toBe(0)
}

beforeEach(() => {
  vi.useFakeTimers()
  IntersectionDouble.install()
  foreground = true
  vi.spyOn(document, 'visibilityState', 'get').mockImplementation(() => foreground ? 'visible' : 'hidden')
  root = document.createElement('div')
  document.body.append(root)
  api = new WasmCoreAdapter(core, fixturePack.manifest, {}, undefined, 'good')
})
afterEach(() => {
  api.dispose()
  root.remove()
  vi.useRealTimers()
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
})

describe('visibility-bound core metrics', () => {
  it('does no work until an intersection, frees samples on hide and restarts fresh', () => {
    const runs = vi.fn()
    const listener = vi.fn<(snapshot: MetricsSnapshot) => void>()
    api.addEventListener('metrics_changed', runs)
    expectStopped(0)
    const el = surface()
    api.subscribe_metrics(el, listener)
    expectStopped(1)
    vi.advanceTimersByTime(10_000)
    expect(listener).not.toHaveBeenCalled()
    show(el)
    const run = api.metricsState.run
    expect(run).toBeGreaterThan(0)
    expect(api.metricsState.buffers).toBe(1240)
    api.track_ping(run, 100, false)
    api.report_ping(run, 100, false, 30)
    expect(api.metricsState.samples).toBe(0)
    expect(vi.getTimerCount()).toBe(1)
    expect(runs.mock.calls.map(([event]) => event.detail)).toEqual([run])
    vi.advanceTimersByTime(750)
    expect(listener.mock.lastCall?.[0].network).toMatchObject({ n: 3, state: 'good' })
    expect(api.metricsState.samples).toBeGreaterThan(0)
    show(el, false)
    expectStopped(1)
    expect(runs.mock.calls.map(([event]) => event.detail)).toEqual([run, 0])
    const calls = listener.mock.calls.length
    vi.advanceTimersByTime(10_000)
    expect(listener).toHaveBeenCalledTimes(calls)
    show(el)
    expect(api.metricsState.run).toBeGreaterThan(run)
    expect(api.metricsState.samples).toBe(0)
    expect(listener.mock.lastCall?.[0].network).toMatchObject({ n: 0, state: 'measuring' })
    vi.advanceTimersByTime(250)
    expect(listener.mock.lastCall?.[0].network.n).toBe(1)
  })

  it('reports drawn frames only to the active run without fixture samples', () => {
    api.dispose()
    api = new WasmCoreAdapter(core, fixturePack.manifest)
    const el = surface()
    const listener = vi.fn<(snapshot: MetricsSnapshot) => void>()
    api.subscribe_metrics(el, listener)
    show(el)
    const run = api.metricsState.run
    api.report_draw(run, 100_000)
    api.report_draw(run, 150_000)
    vi.advanceTimersByTime(2_000)
    expect(listener.mock.lastCall?.[0].fps).toMatchObject({ value: 1, n: 2, state: 'bad', basis: 'drawn' })
    expect(listener.mock.lastCall?.[0].network.n).toBe(0)
    show(el, false)
    api.report_draw(run, 2_000_000)
    expectStopped(1)
    show(el)
    api.report_draw(run, 2_000_000)
    vi.advanceTimersByTime(2_000)
    expect(listener.mock.lastCall?.[0].fps).toMatchObject({ value: 0, n: 0, state: 'bad' })
  })

  it('counts only registered ping replies from the active live run', () => {
    api.dispose()
    api = new WasmCoreAdapter(core, fixturePack.manifest)
    const el = surface()
    const listener = vi.fn<(snapshot: MetricsSnapshot) => void>()
    api.subscribe_metrics(el, listener)
    show(el)
    const stale = api.metricsState.run
    show(el, false)
    vi.advanceTimersByTime(3_000)
    show(el)
    const run = api.metricsState.run
    for (let tick = 1; tick <= 3; tick++) {
      api.track_ping(run, tick, false)
      api.track_ping(run, tick, true)
      api.report_ping(run, tick, false, 30)
      api.report_ping(run, tick, true, 45)
    }
    vi.advanceTimersByTime(250)
    const expected = {
      network: { value: 30, n: 3, basis: 'probe' },
      game: { value: 15, n: 3, basis: 'probe' },
    }
    expect(listener.mock.lastCall?.[0]).toMatchObject(expected)

    api.report_ping(run, 4, false, 60) // Unregistered
    api.report_ping(run, 1, false, 30) // Duplicate
    api.track_ping(stale, 5, false)
    api.report_ping(stale, 5, false, 60)
    vi.advanceTimersByTime(250)
    expect(listener.mock.lastCall?.[0]).toMatchObject(expected)

    // Probe expiry uses the registration clock even when the reported RTT is short.
    api.track_ping(run, 6, false)
    vi.advanceTimersByTime(2_250)
    api.report_ping(run, 6, false, 30)
    vi.advanceTimersByTime(250)
    expect(listener.mock.lastCall?.[0]).toMatchObject(expected)
  })

  it('shares a single run while notifying only the intersecting subscribers', () => {
    const first = surface(), second = surface()
    const a = vi.fn(), b = vi.fn()
    const idA = api.subscribe_metrics(first, a)
    const idB = api.subscribe_metrics(second, b)
    show(first)
    vi.advanceTimersByTime(250)
    const run = api.metricsState.run
    expect(a).toHaveBeenCalled()
    expect(b).not.toHaveBeenCalled()
    show(second)
    show(first, false)
    const aCalls = a.mock.calls.length
    vi.advanceTimersByTime(500)
    expect(a).toHaveBeenCalledTimes(aCalls)
    expect(b).toHaveBeenCalled()
    expect(api.metricsState.run).toBe(run)
    expect(vi.getTimerCount()).toBe(1)
    api.unsubscribe_metrics(idA)
    api.unsubscribe_metrics(idB)
    api.unsubscribe_metrics(idB)
    expectStopped(0)
    expect(IntersectionDouble.instances.size).toBe(0)
  })

  it('releases independent subscriptions to the same element and removes hidden detached owners', async () => {
    const el = surface()
    const a = vi.fn(), b = vi.fn()
    const first = api.subscribe_metrics(el, a)
    show(el)
    api.subscribe_metrics(el, b)
    api.unsubscribe_metrics(first)
    vi.advanceTimersByTime(250)
    expect(b).toHaveBeenCalled()
    expect(api.metricsState.subscriptions).toBe(1)
    show(el, false)
    expectStopped(1)
    el.remove()
    await Promise.resolve()
    expectStopped(0)
    expect(IntersectionDouble.instances.size).toBe(0)
  })

  it('offers only current web-visible, unapplied hinted presets', () => {
    api.dispose()
    const manifest = {
      ...fixturePack.manifest,
      presets: [...fixturePack.manifest.presets, { id: 'hidden_scale', label: 'Scale', values: { render_scale: 0.7 } }],
    }
    api = new WasmCoreAdapter(core, manifest, {}, undefined, 'bad-network')
    api.set_health_hints({ network: ['missing', 'native_only', 'balanced', 'hidden_scale', 'smooth', 'smooth'] })
    const el = surface()
    const listener = vi.fn<(snapshot: MetricsSnapshot) => void>()
    api.subscribe_metrics(el, listener)
    show(el)
    vi.advanceTimersByTime(750)
    expect(listener.mock.lastCall?.[0].health.fix_ids).toEqual(['smooth'])
    api.change_settings({ custom_scale: true })
    api.apply_preset('smooth')
    vi.advanceTimersByTime(250)
    expect(listener.mock.lastCall?.[0].health.fix_ids).toEqual(['balanced', 'hidden_scale'])
    api.change_settings({ custom_scale: false })
    const before = api.settings_state()
    const changed = vi.fn()
    api.addEventListener('settings_changed', changed)
    expect(api.apply_health_fix('hidden_scale', true)).toEqual({ ok: false, error: 'fix_not_eligible' })
    expect(api.settings_state()).toEqual(before)
    expect(changed).not.toHaveBeenCalled()
    expect(api.apply_health_fix('balanced', true).ok).toBe(true)
    expect(changed).toHaveBeenCalledOnce()
  })

  it('pauses on page background and never starts in a hidden tab', () => {
    const el = surface()
    const listener = vi.fn()
    setForeground(false)
    api.subscribe_metrics(el, listener)
    show(el)
    expectStopped(1)
    expect(listener).not.toHaveBeenCalled()
    setForeground(true)
    const run = api.metricsState.run
    vi.advanceTimersByTime(1_000)
    setForeground(false)
    expectStopped(1)
    setForeground(true)
    expect(api.metricsState.run).toBeGreaterThan(run)
    expect(api.metricsState.samples).toBe(0)
  })

  it('drops detached owners without an intersection or explicit release', async () => {
    const el = surface()
    const listener = vi.fn()
    api.subscribe_metrics(el, listener)
    show(el)
    vi.advanceTimersByTime(500)
    root.remove()
    await Promise.resolve()
    expectStopped(0)
    expect(IntersectionDouble.instances.size).toBe(0)
    const calls = listener.mock.calls.length
    vi.advanceTimersByTime(1_000)
    expect(listener).toHaveBeenCalledTimes(calls)
  })

  it('stops for CSS-hidden surfaces even with a stale positive intersection', async () => {
    const el = surface()
    api.subscribe_metrics(el, vi.fn())
    show(el)
    vi.advanceTimersByTime(500)
    root.style.visibility = 'hidden'
    await Promise.resolve()
    expectStopped(1)
    root.style.visibility = 'visible'
    await Promise.resolve()
    expect(api.metricsState.run).toBeGreaterThan(0)
    api.dispose()
    expectStopped(0)
  })

  it('reconciles computed visibility on resize and removes the listener when no surfaces remain', () => {
    const el = surface()
    const listener = vi.fn<(snapshot: MetricsSnapshot) => void>()
    const add = vi.spyOn(window, 'addEventListener')
    const remove = vi.spyOn(window, 'removeEventListener')
    // Model a media query changing visibility without changing geometry or DOM attributes.
    let visibility = 'hidden'
    const computedStyle = getComputedStyle
    vi.spyOn(globalThis, 'getComputedStyle').mockImplementation((element, pseudo) => {
      const style = computedStyle(element, pseudo)
      return element === el ? new Proxy(style, {
        get: (target, key) => key === 'visibility' ? visibility : Reflect.get(target, key),
      }) : style
    })
    const id = api.subscribe_metrics(el, listener)
    show(el)
    expectStopped(1)
    visibility = 'visible'
    window.dispatchEvent(new Event('resize'))
    expect(api.metricsState.run).toBeGreaterThan(0)
    vi.advanceTimersByTime(750)
    expect(listener.mock.lastCall?.[0].fps).toMatchObject({ n: 21, state: 'measuring', value: null })
    visibility = 'hidden'
    window.dispatchEvent(new Event('resize'))
    expectStopped(1)
    const resizeListener = add.mock.calls.find(([type]) => type === 'resize')?.[1]
    expect(resizeListener).toBeDefined()
    api.unsubscribe_metrics(id)
    expect(remove).toHaveBeenCalledWith('resize', resizeListener)
    expectStopped(0)
    remove.mockClear()
    api.subscribe_metrics(el, listener)
    api.dispose()
    expect(remove).toHaveBeenCalledWith('resize', resizeListener)
    expectStopped(0)
  })

  it('reports the two-second FPS window and the effective refresh cap when known', () => {
    const el = surface()
    const listener = vi.fn<(snapshot: MetricsSnapshot) => void>()
    api.subscribe_metrics(el, listener)
    show(el)
    vi.advanceTimersByTime(1_750)
    expect(listener.mock.lastCall?.[0].fps).toMatchObject({ state: 'measuring', value: null })
    vi.advanceTimersByTime(250)
    expect(listener.mock.lastCall?.[0].fps).toMatchObject({ state: 'good', value: 29, cap: 30, n: 58 })
    api.change_settings({ refresh_rate: 60 })
    vi.advanceTimersByTime(250)
    expect(listener.mock.lastCall?.[0].fps).toMatchObject({ state: 'bad', value: 29, cap: 60, n: 58 })

    api.dispose()
    api = new WasmCoreAdapter(core, { settings: [], presets: [] }, {}, undefined, 'good')
    api.subscribe_metrics(el, listener)
    show(el)
    vi.advanceTimersByTime(2_000)
    expect(listener.mock.lastCall?.[0].fps).toMatchObject({ state: 'ready', value: 29, cap: null })
  })

  it('bounds the samples, waits for 20 before p95, and clears buffers on leave', () => {
    const el = surface()
    const listener = vi.fn<(snapshot: MetricsSnapshot) => void>()
    api.subscribe_metrics(el, listener)
    show(el)
    vi.advanceTimersByTime(4_750)
    expect(listener.mock.lastCall?.[0].input).toMatchObject({ n: 19, p95: null })
    vi.advanceTimersByTime(250)
    expect(listener.mock.lastCall?.[0].input.p95).not.toBeNull()
    vi.advanceTimersByTime(20_000)
    expect(listener.mock.lastCall?.[0].input.n).toBe(50)
    expect(api.metricsState.samples).toBe(58 + 3 * 50)
    expect(live_sessions()).toBe(1)
    api.leave('done')
    expect(live_sessions()).toBe(0)
    expectStopped(0)
  })
})

it('marks unsupported stream timings unavailable and still allows device edits without host access', () => {
  api.dispose()
  api = new WasmCoreAdapter(core, fixturePack.manifest, {}, undefined, undefined, {
    hostAccess: () => false, inputEcho: false,
  })
  const listener = vi.fn<(snapshot: MetricsSnapshot) => void>()
  const el = surface()
  api.subscribe_metrics(el, listener)
  show(el)
  const value = listener.mock.calls[0][0]
  for (const key of ['network', 'game', 'input'] as const) expect(value[key].state).toBe('unavailable')
  expect(api.change_settings({ volume: 40 }).ok).toBe(true)
  expect(api.settings.volume).toBe(40)
  show(el, false)
  expectStopped(1)
})
