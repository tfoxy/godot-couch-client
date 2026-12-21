import type { Core, CoreSession } from '../core'
import type { Settings } from './core-api'
import type { Descriptor, SessionHost } from './session-host'
import { streamView } from './stream-view'

type Effect =
  | { type: 'send'; message: { type: string } }
  | { type: 'access'; allowed: boolean }
  | { type: 'progress' | 'denied'; text: string }
  | { type: 'stream'; descriptor: Descriptor; presentationRevision: number }
  | { type: 'settings'; values: Settings }
  | { type: 'release' | 'seat' | 'result' }
  | { type: 'close'; reason: string }

export function play(core: Core, session: CoreSession, host: SessionHost, viewGeneration: number, anchor: string,
  status: (text: string) => void, ready: () => void, closed: (reason: string, message: string) => void) {
  let socket: WebSocket | undefined
  let view: ReturnType<typeof streamView> | undefined
  // Only the core emits results for outstanding requests. Keep most of the 64
  // request slots free for button, keyboard and gamepad transitions.
  let inFlight = 0
  const canSample = () => inFlight < 8
  let allowed = false
  let done = false
  let message = ''
  function dispatch(event: object): void {
    if (done) return
    const { effects, error } = JSON.parse(session.call('session_event', JSON.stringify({ viewGeneration, event })))
    if (error) return
    for (const effect of effects as Effect[]) {
      switch (effect.type) {
        case 'send':
          try {
            if (socket?.readyState !== WebSocket.OPEN) throw new Error()
            socket.send(JSON.stringify(effect.message))
            if (effect.message.type === 'input') inFlight++
          } catch {
            // A terminal leave has already closed the core handle.
            if (!effects.some((item: Effect) => item.type === 'close')) return dispatch({ type: 'disconnect' })
          }
          break
        case 'progress': status(effect.text); break
        case 'denied': message = effect.text; break
        case 'access':
          allowed = effect.allowed
          view?.access(allowed)
          break
        case 'stream':
          try {
            view = streamView(core, host, anchor, effect.descriptor, effect.presentationRevision, dispatch, ready, canSample)
            view.access(allowed)
          } catch {
            message = 'The host stream is unavailable. Check the seat relay and browser support.'
            return dispatch({ type: 'disconnect' })
          }
          break
        case 'settings': view?.settings(effect.values); break
        case 'result': inFlight--; break
        case 'release':
          inFlight = 0
          view?.access(false)
          break
        case 'close':
          done = true
          socket?.close()
          view?.dispose()
          closed(effect.reason, message)
          break
      }
    }
  }

  return {
    join(name: string) {
      if (done || socket) return
      try {
        socket = new WebSocket(host.control)
        socket.onopen = () => dispatch({ type: 'join', name })
        socket.onmessage = ({ data }) => dispatch(typeof data === 'string'
          ? { type: 'receive', text: data } : { type: 'disconnect' })
        socket.onclose = socket.onerror = () => dispatch({ type: 'disconnect' })
      } catch { dispatch({ type: 'disconnect' }) }
    },
    leave() { dispatch({ type: 'leave' }) },
  }
}
