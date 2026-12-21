import { loadCore, type CoreSession } from '../core'
import wasmUrl from '../core/pkg/couch_client_core_wasm_bg.wasm?url'
import { SessionHost } from './session-host'
import { play } from './session'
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

function reset() {
  pending?.abort()
  pending = undefined
  current?.leave()
  current = undefined
  player.readOnly = false
  joining = false
  button.textContent = 'Check host'
  status.textContent = ''
  entry.hidden = false
}

async function check(reconnect = false) {
  reset()
  const attempt = new AbortController()
  pending = attempt
  status.textContent = reconnect ? 'Reconnecting…' : 'Checking host…'
  try {
    const host = new SessionHost(address.value.trim())
    const core = await loadCore(wasmUrl)
    attempt.signal.throwIfAborted()
    session ??= core.createSession()
    const offer = await host.start(session, attempt.signal)
    let playing = false
    const connection = play(core, session, host, offer.viewGeneration, offer.settingsAnchor,
      text => { status.textContent = text },
      () => { playing = true; entry.hidden = true },
      (reason, message) => {
        current = undefined
        if (attempt.signal.aborted) return
        reset()
        if (reason === 'disconnected' && !message && playing) {
          void check(true)
          return
        }
        status.textContent = message || (reason === 'left' ? 'Left session.' : 'Session ended. Check the host and try again.')
      })
    current = connection
    status.textContent = offer.available[0].features.map((f: { label: string }) => f.label).join(' · ')
    button.textContent = 'Join'
    if (reconnect) join()
  } catch (error) {
    if (!attempt.signal.aborted) status.textContent = error instanceof Error && !(error instanceof TypeError)
      ? error.message : 'Cannot reach this host. Check the address or update the host.'
  }
}

function join() {
  const name = player.value.trim()
  if (!name || /\p{Cc}/u.test(name)) {
    status.textContent = 'Enter a player name to join.'
    player.focus()
    return
  }
  player.readOnly = true
  joining = true
  button.textContent = 'Cancel'
  status.textContent = 'Joining…'
  current?.join(name)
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
