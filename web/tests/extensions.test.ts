import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import type { RenderStreamClient, RenderStreamClientOptions } from '@scenewire/render-stream-client'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { extensions, startExtensions, type Extension } from '../src/extensions'
import { SessionHost } from '../src/session-host'
import type { SessionProfile } from '../src/session-profile'
import { streamView } from '../src/stream-view'
import { play } from '../src/session'
import { core } from './test-core'

// The receiver of `play`; a test of `streamView` passes its own.
const receivers: RenderStreamClientOptions[] = []
const receiver = () => ({
  connect: vi.fn(), dispose: vi.fn(), stats: () => ({ deferredPayloads: 0 }),
}) as unknown as RenderStreamClient
vi.mock('@scenewire/render-stream-client', () => ({
  createRenderStreamClient: (options: RenderStreamClientOptions) => { receivers.push(options); return receiver() },
}))

// A fork that runs these tests can have files of its own; each test injects its modules.
const own = [...extensions]
const inject = (...modules: Extension[]) => { extensions.splice(0, extensions.length, ...modules) }
const views: ReturnType<typeof streamView>[] = []
const layers = () => [...document.querySelectorAll<HTMLElement>('.extension-view')]

beforeEach(() => {
  document.body.replaceChildren()
  receivers.length = 0
})
afterEach(() => {
  for (const view of views.splice(0)) view.dispose()
  inject(...own)
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
})

const resourceBase = '/render-stream/' + 'a'.repeat(32)
const descriptor = {
  protocol: 24 as const, token: 'a'.repeat(64), resourceBase, url: resourceBase + '/ws', presentation: [800, 600] as [number, number],
}
const profile = () => ({
  definition: { settings: [], presets: [] }, attach: vi.fn(), cancel: vi.fn(), available: (values: object) => values,
  chosen: vi.fn(),
}) as unknown as SessionProfile

function view(selected?: SessionProfile, create = receiver) {
  let options!: RenderStreamClientOptions
  const made = streamView(core, new SessionHost('https://extensions.example'), 'top-right', descriptor, 1, vi.fn(), vi.fn(),
    () => true, selected, vi.fn(), vi.fn(), vi.fn(), undefined, false, undefined,
    value => { options = value; return create() })
  views.push(made)
  return { made, present: () => options.onPresentation!([800, 600], 'view') }
}

it.each(['main', 'hosted'])('starts each module once from the %s entry', async name => {
  vi.resetModules()
  vi.stubGlobal('fetch', () => new Promise(() => {}))
  const html = readFileSync(join(import.meta.dirname, `../${name === 'main' ? 'index' : 'hosted'}.html`), 'utf8')
  document.body.replaceChildren(...new DOMParser().parseFromString(html, 'text/html').querySelectorAll('main, dialog'))
  const start = vi.fn()
  const fresh = await import('../src/extensions')
  fresh.extensions.splice(0, fresh.extensions.length, { start })
  await (name === 'main' ? import('../src/main') : import('../src/hosted'))
  // A page kept for Back starts its host again, not the extensions.
  window.dispatchEvent(Object.assign(new Event('pageshow'), { persisted: true }))
  expect(start).toHaveBeenCalledExactlyOnceWith({ entry: document.querySelector('#hosts') })
  window.dispatchEvent(new Event('pagehide'))
})

it('adds no element when no module draws on views', () => {
  inject()
  view()
  const without = document.body.childElementCount
  inject({ start: vi.fn() })
  view()
  expect(document.body.childElementCount).toBe(without * 2)
  expect(layers()).toEqual([])
})

it('gives a view a hidden layer over the picture until the picture is shown', () => {
  const done = vi.fn()
  const draw = vi.fn(({ root }: { root: HTMLElement }) => {
    expect(root.isConnected).toBe(true)
    return done
  })
  inject({ view: draw })
  const { made, present } = view()
  expect(draw).toHaveBeenCalledOnce()
  const [layer] = layers()
  expect(draw.mock.lastCall![0]).toEqual({ root: layer })
  expect(layer.parentElement).toBe(document.querySelector('.shell'))
  expect(layer.previousElementSibling!.querySelector('canvas.stream')).not.toBeNull()
  expect([layer.style.pointerEvents, layer.style.visibility, layer.inert])
    .toEqual(['none', 'hidden', true])
  present()
  expect([layer.style.visibility, layer.inert]).toEqual(['', false])
  expect(done).not.toHaveBeenCalled()
  made.dispose()
  made.dispose()
  expect(done).toHaveBeenCalledOnce()
  expect(layer.isConnected).toBe(false)
})

it('keeps the layer and its elements through a fallback, and removes them once', () => {
  const added = document.createElement('p')
  const done = vi.fn()
  const draw = vi.fn(({ root }: { root: HTMLElement }) => {
    root.append(added)
    return done
  })
  inject({ view: draw })
  const { made, present } = view(profile())
  present()
  const [layer] = layers()
  const shell = layer.parentElement
  made.fallback()
  // The shell was mounted again, with the same layer beside the picture.
  expect(layer.parentElement).toBe(document.querySelector('.shell'))
  expect(layer.parentElement).not.toBe(shell)
  expect(layer.previousElementSibling!.classList.contains('game-view')).toBe(true)
  expect(layers()).toEqual([layer])
  expect(added.parentElement).toBe(layer)
  expect(draw).toHaveBeenCalledOnce()
  expect(done).not.toHaveBeenCalled()
  const remove = vi.spyOn(layer, 'remove')
  made.dispose()
  expect(done).toHaveBeenCalledOnce()
  expect(remove).toHaveBeenCalledOnce()
  expect(added.isConnected).toBe(false)
})

it('makes the replacement view before it disposes the held one', () => {
  const calls: string[] = []
  let count = 0
  inject({ view() {
    const number = ++count
    calls.push(`view ${number}`)
    return () => calls.push(`gone ${number}`)
  } })
  const first = view()
  first.present()
  first.made.hold()
  const second = view()
  const [held, next] = layers()
  expect([held.style.visibility, held.inert, next.style.visibility]).toEqual(['', true, 'hidden'])
  second.present()
  first.made.dispose()
  expect(next.style.visibility).toBe('')
  expect(layers()).toEqual([next])
  expect(calls).toEqual(['view 1', 'view 2', 'gone 1'])
})

it('calls the disposer when the view of a retained picture is released, not when its attempt closes', () => {
  vi.stubGlobal('WebSocket', class {
    static OPEN = 1
    static current: { onopen(): void; onclose(): void; onmessage(event: { data: string }): void }
    readyState = 1
    constructor() { (this.constructor as unknown as { current: unknown }).current = this }
    close() {}
    send() {}
  })
  const done = vi.fn()
  inject({ view: () => done })
  const session = core.createSession()
  const offer = JSON.stringify({ sessionVersion: 1, gameId: 'example', autoSeat: true, hostLobby: false,
    streamVersions: [24], layers: [{ layer: 'C', features: [{ id: 'stream', label: 'Stream' }],
      fallback: 'Stream required', requires: ['stream'] }] })
  const { viewGeneration, settingsAnchor } = JSON.parse(session.call('session_start', JSON.stringify({ offer, installed: ['stream'] })))
  const attempt = play(core, session, new SessionHost('https://extensions.example'), viewGeneration, settingsAnchor,
    vi.fn(), vi.fn(), vi.fn())
  attempt.join('Alex')
  const socket = (WebSocket as unknown as { current: { onopen(): void; onclose(): void; onmessage(event: { data: string }): void } }).current
  const receive = (record: object) => socket.onmessage({ data: JSON.stringify({ viewGeneration: 1, ...record }) })
  socket.onopen()
  receive({ type: 'seat', seatId: 'one' })
  receive({ type: 'stream', presentationRevision: 7, descriptor })
  receivers.at(-1)!.onPresentation!([800, 600], 'view')
  const release = attempt.retainPicture()!
  socket.onclose()
  expect(done).not.toHaveBeenCalled()
  expect(layers()).toHaveLength(1)
  release()
  release()
  expect(done).toHaveBeenCalledOnce()
  expect(layers()).toEqual([])
  session.free()
})

it('disposes a view whose receiver does not connect', () => {
  const done = vi.fn()
  inject({ view: () => done })
  expect(() => view(undefined, () => ({
    ...receiver(), connect: () => { throw new Error('no connection') },
  }))).toThrow('no connection')
  expect(done).toHaveBeenCalledOnce()
  expect(layers()).toEqual([])
})

it('goes on past a module that throws, at the start, for a view and for its removal', () => {
  const errors = vi.spyOn(console, 'error').mockImplementation(() => {})
  const fail = () => { throw new Error('broken extension') }
  const good = { start: vi.fn(), done: vi.fn(), view: vi.fn(() => good.done) }
  inject({ start: fail, view: fail }, { view: () => fail }, good)
  const entry = document.createElement('form')
  startExtensions(entry)
  expect(good.start).toHaveBeenCalledExactlyOnceWith({ entry })
  const { made, present } = view()
  present()
  made.dispose()
  expect(good.view).toHaveBeenCalledOnce()
  expect(good.done).toHaveBeenCalledOnce()
  expect(layers()).toEqual([])
  // The start, the view and the removal.
  expect(errors).toHaveBeenCalledTimes(3)
})
