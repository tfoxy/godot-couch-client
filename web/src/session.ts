import { t } from './i18n'
import { ref } from 'vue'
import type { Core, CoreSession } from '../core'
import type { Settings } from './core-api'
import { refusalText, type Descriptor, type SessionHost } from './session-host'
import type { InputResult, SessionProfile } from './session-profile'
import { pictureShape } from './session-aspect'
import { viewSound } from './browser-sound'
import type { SoundState } from './sound'
import type { ResourceMemory } from '@scenewire/render-stream-client'
import { streamView } from './stream-view'
import type { Stage } from './join/steps'

export const seatUnavailable = t('join.seat_unavailable')
export interface JoinTarget { name: string; seatId?: string; playerId?: string }

type Effect =
  | { type: 'send'; message: { type: string; requestId: number; values?: Settings; playerId?: string } }
  | { type: 'audio'; state: SoundState }
  | { type: 'access'; allowed: boolean }
  | { type: 'progress'; text: string; stage?: Stage }
  | { type: 'denied'; text: string; code?: string }
  | { type: 'stream'; descriptor: Descriptor; presentationRevision: number }
  | { type: 'settings'; values: Settings; unavailable?: string[]; sharedScreen?: boolean; inUse?: boolean; gestures?: object
    chosen?: string[] }
  | { type: 'result' } & InputResult
  | { type: 'discardAbove'; layer: 'B' | 'C' }
  | { type: 'seat'; playerId?: string }
  | { type: 'release' }
  | { type: 'close'; reason: string }

export function play(core: Core, session: CoreSession, host: SessionHost, viewGeneration: number, anchor: string,
  answered: (progress?: string, stage?: Stage) => void, ready: () => void, closed: (reason: string, message: string, reconnect?: JoinTarget, code?: string) => void,
  switchSeat?: (target: JoinTarget) => void, onDowngrade?: (layer: 'B' | 'C') => void, streamIdentity = false, aspect = false, audio = false,
  replacing = false, resourceMemory?: ResourceMemory) {
  const lang = host.lang
  const shape = aspect ? pictureShape(value => dispatch({ type: 'aspect', aspect: value })) : undefined
  let socket: WebSocket | undefined
  let view: ReturnType<typeof streamView> | undefined
  let sound: ReturnType<typeof viewSound> | undefined
  let profile: SessionProfile | undefined
  let target: JoinTarget | undefined
  // A seat can assign an ID for reconnect even when the join was by name.
  let joinedById = false
  // A progress record extends the control attempt only once, measured from
  // socket creation. The first picture has its own limit from the stream.
  const timeout = () => dispatch({ type: 'disconnect' })
  let answerTimer: ReturnType<typeof setTimeout> | undefined
  let streamTimer: ReturnType<typeof setTimeout> | undefined
  function clearDeadlines() {
    clearTimeout(answerTimer)
    clearTimeout(streamTimer)
  }
  let playing = false
  let opened = false
  // The host had assigned a picture and a connection was lost. A picture that never came is not that.
  let dropped = false
  let late = false
  let retained = false
  let downgraded = false
  let predictionDisabled = false
  // Only the core emits results for outstanding requests. Keep most of the 64
  // request slots free for button, keyboard and gamepad transitions.
  let inFlight = 0
  const canSample = () => inFlight < 8
  let allowed = false
  let done = false
  let message = ''
  let refusal: string | undefined
  let pictureFailure: 'no-webgl2' | 'picture-timeout' | undefined
  // A record can precede the view, so the attempt keeps what the panel says.
  const sharedScreen = ref(false)

  function dispose() {
    view?.dispose()
    profile?.dispose()
  }

  function sendWishes() {
    const values = profile?.takeSettings()
    if (values) dispatch({ type: 'settings', values })
  }

  function disablePrediction() {
    if (!done && !downgraded && !predictionDisabled) dispatch({ type: 'fallback', layer: 'B' })
  }

  function fallback() {
    if (done || downgraded) return
    if (target?.seatId) {
      message = seatUnavailable
      return dispatch({ type: 'disconnect' })
    }
    profile?.cancel('fallback')
    dispatch({ type: 'fallback', layer: 'C' })
  }

  function dispatch(event: object, bind?: (id: number) => void): void {
    if (done) return
    // Keep the browser's reason while the core runs normal disconnect cleanup.
    if ('type' in event && event.type === 'no-webgl2') {
      pictureFailure = event.type
      message = t('session.no_webgl')
      return dispatch({ type: 'disconnect' })
    }
    // The receiver can draw a replacement before control delivers ending.
    // Close the old generation through the core in either order.
    const replaced = 'type' in event && event.type === 'presentation'
    if ('type' in event && event.type === 'dropped') dropped = true
    if (replaced || dropped) event = { type: 'disconnect' }
    const { effects, error } = JSON.parse(session.call('session_event', JSON.stringify({ viewGeneration, event })))
    if (error) {
      if (streamIdentity && 'type' in event && event.type === 'submitted') dispatch({ type: 'disconnect' })
      return
    }
    for (const effect of effects as Effect[]) {
      switch (effect.type) {
        case 'send':
          try {
            if (effect.message.type === 'input') {
              bind?.(effect.message.requestId)
              // A release can clear the pending choice before a result arrives.
              const seat = profile?.changingSeat
              if (seat && target) target = { name: target.name, seatId: seat.id }
              inFlight++
            }
            if (effect.message.type === 'leave') sound?.stop()
            if (socket?.readyState !== WebSocket.OPEN) throw new Error()
            socket.send(JSON.stringify(effect.message))
            if (effect.message.type === 'join') joinedById = !!effect.message.playerId
            if (effect.message.type === 'settings') profile?.sentSettings(effect.message.values!)
          } catch {
            // A terminal leave has already closed the core handle.
            if (!effects.some((item: Effect) => item.type === 'close')) return dispatch({ type: view ? 'dropped' : 'disconnect' })
          }
          break
        case 'progress':
          clearTimeout(answerTimer)
          answered(effect.text, effect.stage)
          break
        case 'denied':
          message = refusalText(effect.code, effect.text)
          refusal = effect.code
          break
        case 'seat':
          if (target && !target.seatId && effect.playerId) target = { name: target.name, playerId: effect.playerId }
          break
        case 'access':
          allowed = effect.allowed
          profile?.access(allowed)
          view?.access(allowed)
          sendWishes()
          break
        case 'audio':
          sound?.session.answer(effect.state)
          break
        case 'stream':
          clearDeadlines()
          answered(undefined, 'picture')
          streamTimer = setTimeout(() => {
            late = true
            if (host.otherPage) {
              pictureFailure = 'picture-timeout'
              message = t('session.picture_timeout')
            }
            timeout()
          }, 30_000)
          try {
            sound = viewSound(effect.descriptor, audio, on => dispatch({ type: 'audio', on }))
            view = streamView(core, host, anchor, effect.descriptor, effect.presentationRevision, dispatch,
              () => { clearDeadlines(); playing = true; ready() }, canSample, profile, fallback, disablePrediction, seatId => {
                if (target) switchSeat?.({ name: target.name, seatId })
              }, sharedScreen, streamIdentity, sound, undefined,
              // A drawn picture met its limit, also while it still waits for images.
              replacing, () => clearTimeout(streamTimer), resourceMemory)
            view.access(allowed)
            shape?.stream()
          } catch {
            message = t('session.stream_unavailable')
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
          if (profile?.changingSeat?.requestId === effect.requestId && effect.outcome !== 'ok') {
            message = seatUnavailable
            return dispatch({ type: 'disconnect' })
          }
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
          profile?.access(false)
          view?.access(false)
          break
        case 'close':
          clearDeadlines()
          done = true
          shape?.stop()
          sound?.stop()
          socket?.close()
          const reason = replaced ? 'presentation' : effect.reason
          const retry = (reason === 'presentation' || (reason === 'disconnected' && playing)) && !message
          try {
            if (pictureFailure) closed(pictureFailure, message)
            else if (refusal) closed(reason, message, undefined, refusal)
            else closed(reason, message, retry ? target : undefined)
          } finally {
            if (!retained) dispose()
          }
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
    anchor,
    get target() { return target },
    get joinedById() { return joinedById },
    get opened() { return opened },
    get dropped() { return dropped },
    get late() { return late },
    // The next attempt owns disposal from here, including if it is cancelled.
    retainPicture() {
      if (!playing || !view || retained) return
      retained = true
      view.hold()
      return dispose
    },
    join(name: string, selected?: SessionProfile, seatId?: string, playerId?: string) {
      if (done || socket) return
      if (seatId && !selected) {
        message = seatUnavailable
        return dispatch({ type: 'disconnect' })
      }
      target = playerId ? { name, playerId } : { name, seatId }
      profile = selected
      if (predictionDisabled) profile?.stopPrediction()
      try {
        answerTimer = setTimeout(timeout, 30_000)
        streamTimer = setTimeout(timeout, 120_000)
        socket = new WebSocket(host.control)
        socket.onopen = () => {
          opened = true
          if (!done) dispatch({ type: 'join', name, seatId, playerId, lang, aspect: shape?.join() })
        }
        socket.onmessage = ({ data }) => receive(data)
        socket.onclose = socket.onerror = () => dispatch({ type: view ? 'dropped' : 'disconnect' })
      } catch { dispatch({ type: 'disconnect' }) }
    },
    fallback,
    disablePrediction,
    leave() {
      if (done) return
      profile?.cancel('leave')
      dispatch({ type: 'leave' })
    },
  }
}
