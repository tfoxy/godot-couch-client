import { ref } from 'vue'
import type { Core, CoreSession } from '../core'
import type { Settings } from './core-api'
import type { Descriptor, SessionHost } from './session-host'
import type { InputResult, SessionProfile } from './session-profile'
import { streamView } from './stream-view'

export interface JoinTarget { name: string; seatId?: string }

type Effect =
  | { type: 'send'; message: { type: string; requestId: number; values?: Settings } }
  | { type: 'access'; allowed: boolean }
  | { type: 'progress' | 'denied'; text: string }
  | { type: 'stream'; descriptor: Descriptor; presentationRevision: number }
  | { type: 'settings'; values: Settings; unavailable?: string[]; sharedScreen?: boolean; inUse?: boolean; gestures?: object
    chosen?: string[] }
  | { type: 'result' } & InputResult
  | { type: 'discardAbove'; layer: 'B' | 'C' }
  | { type: 'release' | 'seat' }
  | { type: 'close'; reason: string }

export function play(core: Core, session: CoreSession, host: SessionHost, viewGeneration: number, anchor: string,
  status: (text: string) => void, ready: () => void, closed: (reason: string, message: string, reconnect?: JoinTarget) => void,
  switchSeat?: (target: JoinTarget) => void, onDowngrade?: (layer: 'B' | 'C') => void, streamIdentity = false) {
  let socket: WebSocket | undefined
  let view: ReturnType<typeof streamView> | undefined
  let profile: SessionProfile | undefined
  let target: JoinTarget | undefined
  let playing = false
  let downgraded = false
  let predictionDisabled = false
  // Only the core emits results for outstanding requests. Keep most of the 64
  // request slots free for button, keyboard and gamepad transitions.
  let inFlight = 0
  const canSample = () => inFlight < 8
  let allowed = false
  let done = false
  let message = ''
  // A record can precede the view, so the attempt keeps what the panel says.
  const sharedScreen = ref(false)

  function sendWishes() {
    const values = profile?.takeSettings()
    if (values) dispatch({ type: 'settings', values })
  }

  function disablePrediction() {
    if (!done && !downgraded && !predictionDisabled) dispatch({ type: 'fallback', layer: 'B' })
  }

  function fallback() {
    if (done || downgraded) return
    if (target?.seatId || profile?.changingSeat) {
      message = 'The requested seat is no longer available.'
      return dispatch({ type: 'disconnect' })
    }
    profile?.cancel('fallback')
    dispatch({ type: 'fallback', layer: 'C' })
  }

  function dispatch(event: object, bind?: (id: number) => void): void {
    if (done) return
    const { effects, error } = JSON.parse(session.call('session_event', JSON.stringify({ viewGeneration, event })))
    if (error) {
      if (streamIdentity && 'type' in event && event.type === 'submitted') dispatch({ type: 'disconnect' })
      return
    }
    for (const effect of effects as Effect[]) {
      switch (effect.type) {
        case 'send':
          try {
            if (socket?.readyState !== WebSocket.OPEN) throw new Error()
            if (effect.message.type === 'input') {
              bind?.(effect.message.requestId)
              inFlight++
            }
            socket.send(JSON.stringify(effect.message))
            if (effect.message.type === 'settings') profile?.sentSettings(effect.message.values!)
          } catch {
            // A terminal leave has already closed the core handle.
            if (!effects.some((item: Effect) => item.type === 'close')) return dispatch({ type: 'disconnect' })
          }
          break
        case 'progress': status(effect.text); break
        case 'denied': message = effect.text; break
        case 'access':
          allowed = effect.allowed
          profile?.access(allowed)
          view?.access(allowed)
          sendWishes()
          break
        case 'stream':
          try {
            view = streamView(core, host, anchor, effect.descriptor, effect.presentationRevision, dispatch,
              () => { playing = true; ready() }, canSample, profile, fallback, disablePrediction, seatId => {
                if (target) switchSeat?.({ name: target.name, seatId })
              }, sharedScreen, streamIdentity)
            view.access(allowed)
          } catch {
            message = 'The host stream is unavailable. Check the seat relay and browser support.'
            return dispatch({ type: 'disconnect' })
          }
          break
        case 'settings':
          sharedScreen.value = effect.sharedScreen ?? sharedScreen.value
          if (profile?.minor === undefined) {
            view?.settings(effect.values)
            break
          }
          // With a minor the core settles the record, also before there is a view.
          profile.hostSettings(effect.values, effect.unavailable, effect.gestures, effect.chosen, effect.inUse)
          view?.reload()
          sendWishes()
          break
        case 'result':
          inFlight--
          profile?.result(effect)
          break
        case 'discardAbove':
          onDowngrade?.(effect.layer)
          if (effect.layer === 'B') {
            // Keep the control generation, capture, choices and settings mounted.
            predictionDisabled = true
            profile?.stopPrediction()
            break
          }
          downgraded = true
          streamIdentity = false
          view?.fallback()
          profile?.dispose()
          profile = undefined
          break
        case 'release':
          inFlight = 0
          // release precedes close and clears outstanding selections. Preserve
          // the uncertainty rather than silently retrying automatic assignment.
          if (profile?.changingSeat) message = 'Seat change interrupted. Check the host before joining again.'
          profile?.access(false)
          view?.access(false)
          break
        case 'close':
          done = true
          socket?.close()
          view?.dispose()
          profile?.dispose()
          const retry = effect.reason === 'disconnected' && playing && !message
          closed(effect.reason, message, retry ? target : undefined)
          break
      }
    }
  }

  function receive(data: unknown) {
    if (done) return
    if (typeof data !== 'string') return dispatch({ type: 'disconnect' })
    if (profile?.route(data)) return
    dispatch({ type: 'receive', text: data })
  }

  return {
    join(name: string, selected?: SessionProfile, seatId?: string) {
      if (done || socket) return
      if (seatId && !selected) {
        message = 'Cannot join the requested seat without its controls.'
        return dispatch({ type: 'disconnect' })
      }
      target = { name, seatId }
      profile = selected
      if (predictionDisabled) profile?.stopPrediction()
      try {
        socket = new WebSocket(host.control)
        socket.onopen = () => dispatch({ type: 'join', name, seatId })
        socket.onmessage = ({ data }) => receive(data)
        socket.onclose = socket.onerror = () => dispatch({ type: 'disconnect' })
      } catch { dispatch({ type: 'disconnect' }) }
    },
    fallback,
    disablePrediction,
    leave() {
      profile?.cancel('leave')
      dispatch({ type: 'leave' })
    },
  }
}
