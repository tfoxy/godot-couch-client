import { loadCore, type CoreSession } from '../core'
import wasmUrl from '../core/pkg/couch_client_core_wasm_bg.wasm?url'
import { SessionHost } from './session-host'
import { play, type JoinTarget } from './session'
import { loadProfile } from './session-profile'
import './style.css'

const form = document.querySelector<HTMLFormElement>('#hosts')!
const entry = form.parentElement!
const address = form.querySelector<HTMLInputElement>('input')!
const player = form.querySelector<HTMLInputElement>('#player')!
const button = form.querySelector('button')!
const status = form.querySelector<HTMLOutputElement>('output')!
let pending: AbortController | undefined
let session: CoreSession | undefined
let current: ReturnType<typeof play> | undefined
let joining = false
let begin: ((name: string) => Promise<void>) | undefined
const supportsMovement = import.meta.env.VITE_COUCHCLIENT_SESSION_B === '1'
const preference = document.createElement('label')
const extras = document.createElement('input')
extras.type = 'checkbox'
extras.checked = true
preference.className = 'extra-controls'
preference.append(extras, 'Use extra controls and local movement')

function reset() {
  pending?.abort()
  pending = undefined
  current?.leave()
  current = undefined
  begin = undefined
  preference.remove()
  extras.disabled = false
  player.readOnly = false
  joining = false
  button.textContent = 'Check host'
  status.textContent = ''
  entry.hidden = false
}

async function check(reconnect?: JoinTarget) {
  const seatId = reconnect?.seatId
  reset()
  const attempt = new AbortController()
  pending = attempt
  status.textContent = reconnect ? 'Reconnecting…' : 'Checking host…'
  try {
    const host = new SessionHost(address.value.trim())
    const core = await loadCore(wasmUrl)
    attempt.signal.throwIfAborted()
    session ??= core.createSession()
    const offer = await host.start(session, attempt.signal,
      supportsMovement ? ['stream', 'profile', 'movement'] : ['stream'], supportsMovement && extras.checked ? 'B' : 'C')
    attempt.signal.throwIfAborted()
    const available = offer.available[1]?.layer === 'B'
    if (seatId && offer.selected !== 'B') throw new Error('The requested seat is no longer available.')
    const connection = play(core, session, host, offer.viewGeneration, offer.settingsAnchor,
      text => { status.textContent = text },
      () => { entry.hidden = true },
      (reason, message, retry) => {
        current = undefined
        if (attempt.signal.aborted) return
        reset()
        if (retry) {
          void check(retry)
          return
        }
        status.textContent = message || (reason === 'left' ? 'Left session.' : 'Session ended. Check the host and try again.')
      }, target => { if (!attempt.signal.aborted) void check(target) })
    current = connection
    const describe = () => {
      const labels = offer.available.slice(0, available && extras.checked ? 2 : 1)
        .flatMap((layer: { features: { label: string }[] }) => layer.features.map(f => f.label))
      status.textContent = available
        ? labels.join(' · ') + ' — ' + offer.available[1].fallback
        : labels.join(' · ')
    }
    if (available) {
      button.before(preference)
      // Preference changes start a fresh attempt. An earlier offer and its
      // artifact descriptors must never be reused for a newly selected layer.
      extras.onchange = () => { void check() }
    }
    describe()
    begin = async name => {
      extras.disabled = true
      let profile
      if (offer.selected === 'B') {
        try {
          profile = await loadProfile(core, host, offer.viewGeneration, offer.available[1], attempt.signal)
        } catch {
          if (attempt.signal.aborted) return
        }
      }
      if (attempt.signal.aborted) {
        profile?.dispose()
        return
      }
      if (!profile && seatId) {
        reset()
        status.textContent = 'Cannot change seats. Check the host and try again.'
        return
      }
      if (offer.selected === 'B' && !profile) {
        connection.fallback()
        status.textContent = 'Joining with live view only.'
      }
      connection.join(name, profile, seatId)
    }
    button.textContent = 'Join'
    if (reconnect) join(reconnect.name)
  } catch (error) {
    if (!attempt.signal.aborted) status.textContent = error instanceof Error && !(error instanceof TypeError)
      ? error.message : 'Cannot reach this host. Check the address or update the host.'
  }
}

function join(name = player.value.trim()) {
  if (!name || /\p{Cc}/u.test(name)) {
    status.textContent = 'Enter a player name to join.'
    player.focus()
    return
  }
  player.value = name
  player.readOnly = true
  joining = true
  button.textContent = 'Cancel'
  status.textContent = 'Joining…'
  void begin?.(name)
}

form.onsubmit = event => {
  event.preventDefault()
  if (joining) reset()
  else if (current) join()
  else void check()
}
address.addEventListener('input', reset)
window.addEventListener('pagehide', () => {
  reset()
  session?.free()
  session = undefined
})
