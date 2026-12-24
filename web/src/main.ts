import { loadCore, type CoreSession } from '../core'
import wasmUrl from '../core/pkg/couch_client_core_wasm_bg.wasm?url'
import { enteredAddress, sessionOrigin, SessionHost, undecidedAccess } from './session-host'
import { play, type JoinTarget } from './session'
import { loadProfile } from './session-profile'
import { forgetHost, loadSavedHosts, rememberHost, type SavedHost } from './saved-hosts'
import { appUpdates } from './app-update'
import './style.css'

type Layer = 'A' | 'B' | 'C'

const localConnectionHelp = 'Cannot reach this host. Allow local network access in your browser, ' +
  'or use an HTTPS address, the native client or the game’s own address.'
const form = document.querySelector<HTMLFormElement>('#hosts')!
const entry = form.parentElement!
const address = form.querySelector<HTMLInputElement>('input')!
const player = form.querySelector<HTMLInputElement>('#player')!
const button = form.querySelector('button')!
const warning = form.querySelector<HTMLElement>('#unencrypted')!
const action = warning.parentElement!
const status = form.querySelector<HTMLOutputElement>('output')!
const savedHosts = form.querySelector<HTMLFieldSetElement>('#saved-hosts')!
const savedList = savedHosts.querySelector('ul')!
let pending: AbortController | undefined
let session: CoreSession | undefined
let current: ReturnType<typeof play> | undefined
let joining = false
let reconnecting = false
let updating = false
let refreshUpdate = () => {}
let begin: ((name: string) => Promise<void>) | undefined
const supportsMovement = import.meta.env.VITE_COUCHCLIENT_SESSION_B !== '0'
const supportsPrediction = supportsMovement && import.meta.env.VITE_COUCHCLIENT_SESSION_A !== '0'
const predictionChoice = document.createElement('label')
const prediction = document.createElement('input')
prediction.type = 'checkbox'
prediction.checked = true
predictionChoice.className = 'extra-controls'
predictionChoice.append(prediction, 'Use local prediction')
const preference = document.createElement('label')
const extras = document.createElement('input')
extras.type = 'checkbox'
extras.checked = true
preference.className = 'extra-controls'
preference.append(extras, 'Use extra controls and local movement')

function renderSavedHosts(hosts: SavedHost[]) {
  savedHosts.hidden = hosts.length === 0
  savedList.replaceChildren(...hosts.map(host => {
    const row = document.createElement('li')
    const choose = document.createElement('button')
    choose.type = 'button'
    choose.textContent = host.origin
    choose.onclick = () => {
      if (joining || entry.hidden) return
      reset()
      address.value = host.origin
    }
    const forget = document.createElement('button')
    forget.type = 'button'
    forget.textContent = 'Forget'
    forget.setAttribute('aria-label', 'Forget ' + host.origin)
    forget.onclick = () => renderSavedHosts(forgetHost(host.origin))
    row.append(choose, forget)
    return row
  }))
}

function reset() {
  pending?.abort()
  pending = undefined
  current?.leave()
  current = undefined
  begin = undefined
  warning.hidden = true
  preference.remove()
  predictionChoice.remove()
  prediction.disabled = false
  extras.disabled = false
  player.readOnly = false
  savedHosts.disabled = updating
  joining = false
  reconnecting = false
  button.textContent = 'Check host'
  status.textContent = ''
  entry.hidden = false
  refreshUpdate()
}

async function check(reconnect?: JoinTarget, maximum?: Layer, origin = enteredAddress(address.value)) {
  if (updating) return
  const seatId = reconnect?.seatId
  reset()
  reconnecting = Boolean(reconnect)
  refreshUpdate()
  const attempt = new AbortController()
  pending = attempt
  status.textContent = reconnect ? 'Reconnecting…' : 'Checking host…'
  let local = false
  try {
    const host = new SessionHost(origin)
    // A reconnect shows the origin it kept. An accepted link gives way to its host.
    if (reconnect || address.value.includes('#host=')) address.value = host.origin
    local = !host.secure
    const core = await loadCore(wasmUrl)
    attempt.signal.throwIfAborted()
    session ??= core.createSession()
    const installed = supportsMovement ? ['stream', 'profile', 'movement', 'dragContinuity'] : ['stream']
    if (supportsPrediction) installed.push('prediction')
    const tier = maximum ?? (supportsMovement && extras.checked ? (supportsPrediction && prediction.checked ? 'A' : 'B') : 'C')
    if (!reconnect && await undecidedAccess(host.origin) && !attempt.signal.aborted)
      status.textContent = 'Checking host… If your browser asks, allow local network access.'
    const offer = await host.start(session, attempt.signal, installed, tier)
    attempt.signal.throwIfAborted()
    renderSavedHosts(rememberHost(host.origin))
    let selected: Layer = offer.selected
    const available = supportsMovement && offer.available[1]?.layer === 'B'
    if (seatId && offer.selected === 'C') throw new Error('The requested seat is no longer available.')
    const connection = play(core, session, host, offer.viewGeneration, offer.settingsAnchor,
      text => { status.textContent = text },
      () => { entry.hidden = true; refreshUpdate() },
      (reason, message, retry) => {
        current = undefined
        if (attempt.signal.aborted) return
        reset()
        if (retry) {
          void check(retry, selected, host.origin)
          return
        }
        if (message) status.textContent = message
        else if (reason === 'left') status.textContent = 'Left session.'
        else if (local && reason === 'disconnected') status.textContent = localConnectionHelp
        else status.textContent = 'Session ended. Check the host and try again.'
      }, target => { if (!attempt.signal.aborted) void check(target, selected, host.origin) },
      layer => {
        if (attempt.signal.aborted) return
        selected = layer
        prediction.checked = false
        if (layer === 'C') extras.checked = false
      })
    current = connection
    const describe = () => {
      const labels = offer.available.slice(0, offer.selected === 'A' ? 3 : offer.selected === 'B' ? 2 : 1)
        .flatMap((layer: { features: { label: string }[] }) => layer.features.map(f => f.label))
      status.textContent = available
        ? labels.join(' · ') + ' — ' + offer.available[offer.selected === 'A' ? 2 : 1].fallback
        : labels.join(' · ')
    }
    if (available && !reconnect) {
      action.before(preference)
      // Preference changes start a fresh attempt. An earlier offer and its
      // artifact descriptors must never be reused for a newly selected layer.
      extras.onchange = () => {
        if (!extras.checked) prediction.checked = false
        void check()
      }
      // A host can list layer A with only movement as a requirement.
      if (host.secure && supportsPrediction && extras.checked && offer.available[2]?.layer === 'A') {
        action.before(predictionChoice)
        prediction.onchange = () => { void check() }
      }
    }
    describe()
    begin = async name => {
      extras.disabled = true
      prediction.disabled = true
      let profile
      if (offer.selected !== 'C') {
        try {
          profile = await loadProfile(core, host, offer.viewGeneration, offer.available[1], attempt.signal,
            offer.dragContinuity, offer.minor)
        } catch {
          if (attempt.signal.aborted) return
        }
      }
      if (profile && offer.selected === 'A' && !attempt.signal.aborted) {
        try {
          const bytes = await host.artifact('predictor', offer.available[2], attempt.signal)
          if (!attempt.signal.aborted) profile.enablePrediction(bytes)
        } catch {
          if (!attempt.signal.aborted) {
            connection.disablePrediction()
            status.textContent = 'Joining with extra controls.'
          }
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
      if (offer.selected !== 'C' && !profile) {
        connection.fallback()
        status.textContent = 'Joining with live view only.'
      }
      connection.join(name, profile, seatId)
    }
    warning.hidden = host.secure
    button.textContent = 'Join'
    if (reconnect) join(reconnect.name)
  } catch (error) {
    if (attempt.signal.aborted) return
    if (error instanceof Error && !(error instanceof TypeError) && !(local && error.name === 'TimeoutError'))
      status.textContent = error.message
    else status.textContent = local ? localConnectionHelp : 'Cannot reach this host. Check the address or update the host.'
  } finally {
    if (reconnect && !attempt.signal.aborted) {
      reconnecting = false
      refreshUpdate()
    }
  }
}

function join(name = player.value.trim()) {
  if (updating) return
  if (!name || /\p{Cc}/u.test(name)) {
    status.textContent = 'Enter a player name to join.'
    player.focus()
    return
  }
  player.value = name
  player.readOnly = true
  savedHosts.disabled = true
  joining = true
  refreshUpdate()
  button.textContent = 'Cancel'
  status.textContent = 'Joining…'
  void begin?.(name)
}

form.onsubmit = event => {
  event.preventDefault()
  if (updating) return
  if (joining) reset()
  else if (current) join()
  else void check()
}
// A QR link supplies only an editable address. Checking it still needs a player action.
function prefillHost() {
  if (!location.hash.startsWith('#host=')) return
  const host = location.hash.slice('#host='.length)
  history.replaceState(history.state, '', location.pathname + location.search)
  if (joining || updating || entry.hidden) return
  reset()
  try {
    address.value = sessionOrigin(host)
  } catch {
    address.value = ''
    status.textContent = 'Enter a separate HTTPS address or a private IPv4 address.'
  }
}

address.addEventListener('input', reset)
if (import.meta.env.PROD) {
  refreshUpdate = appUpdates(form.querySelector<HTMLButtonElement>('#update')!,
    form.querySelector<HTMLElement>('#update-message')!, () => !joining && !reconnecting && !entry.hidden, value => {
      updating = value
      if (value) reset()
      address.disabled = value
      player.disabled = value
      button.disabled = value
      savedHosts.disabled = value
    })
}
const refreshSavedHosts = () => renderSavedHosts(loadSavedHosts())
refreshSavedHosts()
prefillHost()
window.addEventListener('hashchange', prefillHost)
window.addEventListener('storage', refreshSavedHosts)
window.addEventListener('pageshow', () => {
  window.addEventListener('hashchange', prefillHost)
  window.addEventListener('storage', refreshSavedHosts)
  refreshSavedHosts()
  refreshUpdate()
})
window.addEventListener('pagehide', () => {
  window.removeEventListener('hashchange', prefillHost)
  window.removeEventListener('storage', refreshSavedHosts)
  reset()
  session?.free()
  session = undefined
})
