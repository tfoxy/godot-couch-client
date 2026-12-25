import type { RenderStreamClient } from '@scenewire/render-stream-client'
import type { SessionProfile } from './session-profile'

type Point = { x: number; y: number }
type Mark = { pointer?: 'touch' }
type Action =
  | ({ kind: 'move' } & Point & Mark)
  | ({ kind: 'button'; button: string; pressed: boolean } & Point & Mark)
  | ({ kind: 'wheel'; ticks: number } & Point)
  | { kind: 'key'; key: string; pressed: boolean }
  | { kind: 'pad'; input: string; pressed: boolean }

type Sample = Extract<Action, { kind: 'move' | 'wheel' }>

// Tells the host that a touch made the action. A pen counts as a finger, as in
// the gestures. The control handle drops the mark for a host that reads none.
const mark = ({ pointerType }: PointerEvent): Mark =>
  pointerType === 'touch' || pointerType === 'pen' ? { pointer: 'touch' } : {}

const buttons = ['left', 'middle', 'right']
const controls = ['faceSouth', 'faceEast', 'faceWest', 'faceNorth', 'leftBumper', 'rightBumper',
  'leftTrigger', 'rightTrigger', 'select', 'start', 'stickPress', null, 'dpadUp', 'dpadDown', 'dpadLeft', 'dpadRight']

export function attachInput(canvas: HTMLCanvasElement, client: RenderStreamClient,
  transmit: (action: Action, tapMs?: number) => void, signal: AbortSignal, canSample: () => boolean, profile?: SessionProfile) {
  let enabled = false
  let frame = 0
  let held: { id: number; button: string; point: Point; mark: Mark } | undefined
  const keys = new Set<string>()
  const pad = new Set<string>()
  const options = { signal }

  // Reinsert the newest sample so interleaved moves and wheel ticks keep their order.
  const samples = new Map<Sample['kind'], Sample>()
  const sentThisFrame = new Set<Sample['kind']>()
  function sample(action: Sample) {
    samples.delete(action.kind)
    samples.set(action.kind, action)
  }

  function flushSamples() {
    for (const [kind, action] of samples) {
      if (!canSample() || sentThisFrame.has(kind)) break
      samples.delete(kind)
      sentThisFrame.add(kind)
      transmit(action)
    }
  }

  function send(action: Exclude<Action, Sample>, tapMs?: number) {
    // Edges never wait behind continuous input. An older unsent motion must
    // not replay after a release, which already carries the final position.
    flushSamples()
    samples.clear()
    transmit(action, tapMs)
  }

  function releasePointer(tapMs?: number) {
    if (!held) return
    const { id, point, button, mark } = held
    held = undefined
    if (canvas.hasPointerCapture(id)) canvas.releasePointerCapture(id)
    send({ kind: 'button', button, ...point, pressed: false, ...mark }, tapMs)
  }

  function reset(balance: boolean) {
    enabled = false
    cancelAnimationFrame(frame)
    samples.clear()
    if (balance) {
      profile?.cancel('blocked')
      releasePointer()
      for (const key of keys) send({ kind: 'key', key, pressed: false })
      for (const input of pad) send({ kind: 'pad', input, pressed: false })
    } else if (held && canvas.hasPointerCapture(held.id)) canvas.releasePointerCapture(held.id)
    held = undefined
    keys.clear()
    pad.clear()
  }

  function onFrame() {
    if (!enabled) return
    sentThisFrame.clear()
    flushSamples()
    if (!enabled) return
    // Existing input frames drive optional work, independently of metrics.
    if (profile?.predicting) profile.predictionFrame()
    if (!enabled) return
    let device: Gamepad | null | undefined
    try {
      device = navigator.getGamepads?.().find(item => item?.mapping === 'standard')
    } catch {
      // An embedding document can disable gamepads through Permissions Policy.
      device = null
    }
    for (const [index, input] of controls.entries()) {
      if (!input) continue
      const pressed = !!device?.buttons[index]?.pressed
      if (pressed === pad.has(input)) continue
      if (pressed) pad.add(input)
      else pad.delete(input)
      send({ kind: 'pad', input, pressed })
      if (!enabled) return
    }
    frame = requestAnimationFrame(onFrame)
  }

  canvas.addEventListener('contextmenu', event => event.preventDefault(), options)
  canvas.addEventListener('pointerdown', event => {
    if (!enabled || held || !buttons[event.button]) return
    const point = client.cssToPresentation(event.clientX, event.clientY)
    if (!point) return
    canvas.focus({ preventScroll: true })
    if (profile?.pointer('down', event, point)) {
      samples.clear()
      return
    }
    if (!event.isPrimary) return
    canvas.setPointerCapture(event.pointerId)
    held = { id: event.pointerId, point, button: buttons[event.button], mark: mark(event) }
    send({ kind: 'button', ...point, button: held.button, pressed: true, ...held.mark })
  }, options)
  canvas.addEventListener('pointermove', event => {
    if (!enabled || (held && held.id !== event.pointerId)) return
    const point = client.cssToPresentation(event.clientX, event.clientY)
    if (!held && profile) {
      // Preserve every measured position while captured, including contacts
      // the browser batched together. Ordinary hover still yields to edges.
      const owned = profile.owns(event.pointerId)
      if (!owned && event.pointerType === 'mouse' && !event.buttons && !canSample()) return
      const batch = owned ? event.getCoalescedEvents?.() : undefined
      if (batch?.length) {
        samples.clear()
        for (const sample of batch) {
          if (!profile.owns(event.pointerId)) break
          profile.pointer('move', sample, client.cssToPresentation(sample.clientX, sample.clientY))
        }
        return
      }
      if (profile.pointer('move', event, point)) {
        samples.clear()
        return
      }
    }
    if (!point || !event.isPrimary) return
    if (held) held.point = point
    sample({ kind: 'move', ...point, ...mark(event) })
  }, options)
  canvas.addEventListener('pointerup', event => {
    if (!held && enabled && profile) {
      profile.pointer('up', event, client.cssToPresentation(event.clientX, event.clientY))
      return
    }
    if (held?.id !== event.pointerId) return
    held.point = client.cssToPresentation(event.clientX, event.clientY) ?? held.point
    releasePointer(event.timeStamp)
  }, options)
  for (const type of ['pointercancel', 'lostpointercapture'] as const) {
    canvas.addEventListener(type, event => {
      if (held?.id === event.pointerId) releasePointer()
      else profile?.lost(event.pointerId)
    }, options)
  }
  canvas.addEventListener('wheel', event => {
    if (!enabled || !event.deltaY) return
    event.preventDefault()
    const point = client.cssToPresentation(event.clientX, event.clientY)
    if (point) sample({ kind: 'wheel', ...point, ticks: -Math.sign(event.deltaY) })
  }, { signal, passive: false })

  window.addEventListener('keydown', event => {
    if (!enabled || event.repeat || event.code === 'Tab' || !event.code || keys.has(event.code) ||
        (event.target !== canvas && event.target !== document.body)) return
    event.preventDefault()
    keys.add(event.code)
    send({ kind: 'key', key: event.code, pressed: true })
  }, options)
  window.addEventListener('keyup', event => {
    if (keys.delete(event.code)) send({ kind: 'key', key: event.code, pressed: false })
  }, options)
  signal.addEventListener('abort', () => reset(false), { once: true })
  return (active: boolean, balance = true) => {
    if (active === enabled || signal.aborted) return
    if (!active) reset(balance)
    else {
      enabled = true
      frame = requestAnimationFrame(onFrame)
    }
  }
}
