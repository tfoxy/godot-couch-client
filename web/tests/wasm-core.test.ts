import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { afterEach, beforeEach, describe, expect, it, onTestFinished, vi } from 'vitest'
import { WasmSession } from '../src/wasm-session'
import vectors from '../../docs/vectors/settings-3.json'
import type { SettingsManifest } from '../src/core-api'
import { WasmCoreAdapter } from '../src/wasm-core'
import { core, live_sessions } from './test-core'
import { fixturePack } from '../src/fixture-pack'

interface Step {
  method: string
  input: unknown
  expected: unknown
}

for (const suite of ['settings', 'metrics', 'health']) {
  const path = join(import.meta.dirname, '../../docs/vectors/core', suite + '.json')
  const cases: Record<string, Step[]> = JSON.parse(readFileSync(path, 'utf8'))
  describe('web adapter / ' + suite, () => {
    for (const [name, steps] of Object.entries(cases)) {
      it(name, () => {
        expect(steps.length).toBeGreaterThan(0)
        const session = new WasmSession(core)
        try {
          for (const [index, step] of steps.entries()) {
            const result = session.call(step.method, step.input)
            expect(result, `call ${index + 1} ${step.method}`).toEqual(step.expected)
          }
        } finally {
          session.free()
        }
        expect(live_sessions()).toBe(0)
      })
    }
  })
}

const rich = vectors['valid-rich'] as unknown as SettingsManifest

function start(manifest: SettingsManifest, saved?: Record<string, unknown>) {
  const api = new WasmCoreAdapter(core, manifest, saved)
  onTestFinished(() => api.dispose())
  return api
}

describe('fixture settings session', () => {
  it('isolates pack sessions and releases each handle exactly once', () => {
    expect(live_sessions()).toBe(0)
    const first = start(fixturePack.manifest)
    const second = start(fixturePack.manifest)
    expect(live_sessions()).toBe(2)
    expect(first.settings_state().preset_ids).toEqual(['balanced'])
    first.apply_preset('quality')
    expect(first.settings.refresh_rate).toBe(60)
    expect(second.settings.refresh_rate).toBe(30)
    first.leave('done')
    first.dispose()
    expect(live_sessions()).toBe(1)
    second.dispose()
    expect(live_sessions()).toBe(0)
  })

  it('resolves the valid-rich vector for web, dropping unknown and invalid values', () => {
    const api = start(rich, { smooth: false, quality: 'invalid', scale: 2, extra: true })
    expect(api.settings_state()).toEqual({
      saved: { smooth: false, quality: 'high', web_hints: true, music: true, diagnostics: true },
      visible_keys: ['smooth', 'web_hints', 'music', 'diagnostics'],
      preset_ids: ['browser'],
    })
  })

  it('applies the valid-rich preset on web and preserves hidden values', () => {
    const api = start(rich, { smooth: false, quality: 'low' })
    expect(api.apply_preset('balanced').ok).toBe(true)
    expect(api.settings_state()).toEqual({
      saved: { smooth: true, quality: 'high', web_hints: true, music: true, diagnostics: true },
      visible_keys: ['smooth', 'quality', 'web_hints', 'music', 'diagnostics'],
      preset_ids: ['balanced', 'browser'],
    })
    api.change_settings({ smooth: false })
    expect(api.settings_state().saved.quality).toBe('high')
    expect(api.settings_state().visible_keys).not.toContain('quality')
  })

  it('follows visibleWhen transitively in declaration order even across groups', () => {
    const api = start({
      settings: [
        { key: 'first', type: 'bool', label: 'First', default: true, group: 'advanced' },
        { key: 'second', type: 'bool', label: 'Second', default: true, visibleWhen: { key: 'first', equals: true } },
        { key: 'third', type: 'bool', label: 'Third', default: true, visibleWhen: { key: 'second', equals: true } },
      ], presets: [],
    })
    expect(api.settings_state().visible_keys).toEqual(['first', 'second', 'third'])
    api.change_settings({ first: false })
    expect(api.settings_state().visible_keys).toEqual(['first'])
    expect(api.settings_state().saved.second).toBe(true)
  })

  it('accepts the preset-large-offset-valid vector and compares decimal steps', () => {
    const manifest = vectors['preset-large-offset-valid'] as unknown as SettingsManifest
    const api = start(manifest)
    expect(api.apply_preset('preset').ok).toBe(true)
    expect(api.settings_state().saved).toEqual(manifest.presets[0].values)
    expect(api.settings_state().preset_ids).toEqual(['preset'])
    expect(api.change_settings({ decimal: 1000000 + 2 * 0.01 }).ok).toBe(true)
    expect(api.settings_state().preset_ids).toEqual(['preset'])
  })

  it.each(['preset-large-offset-off-step', 'preset-large-offset-below-min', 'preset-large-offset-above-max'] as const)(
    'rejects a patch with the invalid value from %s', name => {
      const manifest = vectors[name] as unknown as SettingsManifest
      expect(() => start(manifest)).toThrow('invalid_presets')
      expect(live_sessions()).toBe(0)
      const api = start({ settings: manifest.settings, presets: [] })
      const previous = api.settings_state()
      expect(api.change_settings(manifest.presets[0].values).ok).toBe(false)
      expect(api.settings_state()).toEqual(previous)
    },
  )

  it('handles the empty and maximum size valid fixture vectors', () => {
    for (const name of ['valid-empty', 'valid-64-items', 'valid-6-presets'] as const) {
      const manifest = vectors[name] as unknown as SettingsManifest
      const api = start(manifest)
      expect(Object.keys(api.settings_state().saved)).toHaveLength(manifest.settings.length)
      expect(api.settings_state().visible_keys).toHaveLength(manifest.settings.length)
    }
  })

  it('rejects changes requiring host confirmation atomically', () => {
    const api = start(fixturePack.manifest)
    const previous = api.settings_state()
    const listener = vi.fn()
    api.addEventListener('settings_changed', listener)
    expect(api.change_settings({ refresh_rate: 60, freeze_background: true })).toEqual({
      ok: false, needs_host_confirm: true, keys: ['freeze_background'],
    })
    expect(api.settings_state()).toEqual(previous)
    expect(listener).not.toHaveBeenCalled()
    expect(api.change_settings({ refresh_rate: 60, freeze_background: true }, true)).toEqual({
      ok: true, live: { refresh_rate: 60 }, reconnect: { freeze_background: true }, session: {},
    })
    expect(listener).toHaveBeenCalledTimes(1)
  })

  it('leaves state unchanged for mixed valid and invalid patches and platform-only presets', () => {
    const api = start(fixturePack.manifest)
    const previous = api.settings_state()
    expect(api.change_settings({ refresh_rate: 60, effects_quality: 'invalid' })).toEqual({ ok: false, error: 'invalid_value' })
    expect(api.change_settings({ native_renderer: false })).toEqual({ ok: false, error: 'unsupported_platform' })
    expect(api.apply_preset('missing')).toEqual({ ok: false, error: 'unknown_preset' })
    const listener = vi.fn()
    api.addEventListener('settings_changed', listener)
    expect(api.apply_preset('native_only')).toEqual({ ok: true, live: {}, reconnect: {}, session: {} })
    expect(listener).not.toHaveBeenCalled()
    expect(api.settings_state()).toEqual(previous)
  })

  it('updates effective live values before signaling, promotes reconnect and clears pending reverts', () => {
    const api = start(fixturePack.manifest)
    const listener = vi.fn(() => expect(api.settings.refresh_rate).toBe(60))
    api.addEventListener('settings_changed', listener)
    expect(api.change_settings({ refresh_rate: 60, frame_pacing: 'low_delay', cache_assets: false })).toEqual({
      ok: true, live: { refresh_rate: 60 }, reconnect: { frame_pacing: 'low_delay' }, session: { cache_assets: false },
    })
    expect(listener).toHaveBeenCalledTimes(1)
    expect(api.settings.frame_pacing).toBe('balanced')
    expect(api.settings.cache_assets).toBe(true)
    expect(api.begin_reconnect()).toEqual({ frame_pacing: 'low_delay' })
    expect(api.settings.frame_pacing).toBe('low_delay')
    api.removeEventListener('settings_changed', listener)
    expect(api.change_settings({ cache_assets: true })).toEqual({ ok: true, live: {}, reconnect: {}, session: {} })
    expect(listener).toHaveBeenCalledTimes(1)
    expect(api.begin_reconnect()).toEqual({})
  })
})

class TestWakeLock extends EventTarget {
  released = false
  release = vi.fn(async () => {
    this.released = true
    this.dispatchEvent(new Event('release'))
  })
}

describe('session screen wake lock', () => {
  let api: WasmCoreAdapter
  let visible: boolean
  const request = vi.fn<() => Promise<TestWakeLock>>()

  async function settleRequest() {
    await Promise.resolve()
    await Promise.resolve()
    await Promise.resolve()
  }

  function setVisible(on: boolean) {
    visible = on
    document.dispatchEvent(new Event('visibilitychange'))
  }

  beforeEach(() => {
    visible = true
    request.mockReset()
    vi.stubGlobal('navigator', { wakeLock: { request } })
    vi.spyOn(document, 'visibilityState', 'get').mockImplementation(() => visible ? 'visible' : 'hidden')
    api = new WasmCoreAdapter(core, fixturePack.manifest)
  })

  afterEach(() => {
    api.dispose()
    vi.restoreAllMocks()
    vi.unstubAllGlobals()
  })

  it('retries on an explicit request after rejection, without duplicating held locks', async () => {
    const lock = new TestWakeLock()
    request.mockRejectedValueOnce(new DOMException('Permission denied', 'NotAllowedError')).mockResolvedValue(lock)
    api.set_keep_screen_on(true)
    await settleRequest()
    api.set_keep_screen_on(true)
    await settleRequest()
    expect(request).toHaveBeenCalledTimes(2)
    expect(request).toHaveBeenLastCalledWith('screen')
    api.set_keep_screen_on(true)
    expect(request).toHaveBeenCalledTimes(2)
    expect(lock.released).toBe(false)
    api.set_keep_screen_on(false)
    expect(lock.released).toBe(true)
  })

  it('avoids duplicate pending requests and releases a late result after disposal', async () => {
    let resolve!: (lock: TestWakeLock) => void
    request.mockReturnValue(new Promise<TestWakeLock>(done => { resolve = done }))
    api.set_keep_screen_on(true)
    api.set_keep_screen_on(true)
    setVisible(true)
    expect(request).toHaveBeenCalledTimes(1)
    api.dispose()
    const lock = new TestWakeLock()
    resolve(lock)
    await settleRequest()
    expect(lock.released).toBe(true)
    setVisible(true)
    expect(request).toHaveBeenCalledTimes(1)
  })

  it('reacquires a released lock on return to a visible tab and stops when disabled', async () => {
    const first = new TestWakeLock(), second = new TestWakeLock()
    request.mockResolvedValueOnce(first).mockResolvedValueOnce(second)
    api.set_keep_screen_on(true)
    await settleRequest()
    setVisible(false)
    await first.release()
    expect(request).toHaveBeenCalledTimes(1)
    setVisible(true)
    await settleRequest()
    expect(request).toHaveBeenCalledTimes(2)
    expect(second.released).toBe(false)
    api.set_keep_screen_on(false)
    expect(second.released).toBe(true)
    setVisible(false)
    setVisible(true)
    expect(request).toHaveBeenCalledTimes(2)
  })

  it('retries after a sentinel release and removes the visibility listener on dispose', async () => {
    const add = vi.spyOn(document, 'addEventListener')
    const remove = vi.spyOn(document, 'removeEventListener')
    const first = new TestWakeLock(), second = new TestWakeLock()
    request.mockResolvedValueOnce(first).mockResolvedValueOnce(second)
    api.set_keep_screen_on(true)
    await settleRequest()
    await first.release()
    api.set_keep_screen_on(true)
    await settleRequest()
    expect(request).toHaveBeenCalledTimes(2)
    const visibilityListener = add.mock.calls.find(([type]) => type === 'visibilitychange')?.[1]
    expect(visibilityListener).toBeDefined()
    api.dispose()
    expect(second.released).toBe(true)
    expect(remove).toHaveBeenCalledWith('visibilitychange', visibilityListener)
  })
})
