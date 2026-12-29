import { loadCore, type CoreSession } from '../core'
import wasmUrl from '../core/pkg/couch_client_core_wasm_bg.wasm?url'
import { deniedAccess, enteredAddress, sessionOrigin, SessionHost, undecidedAccess } from './session-host'
import { raceAddresses } from './address-race'
import { appNote, checkFailure, reportText } from './check-failure'
import { showFailure } from './failure-view'
import { ownAddresses } from './own-address'
import { play, type JoinTarget } from './session'
import { loadProfile } from './session-profile'
import { forgetHost, loadSavedHosts, rememberHost, type SavedHost } from './saved-hosts'
import { appUpdates } from './app-update'
import { cannotConnect } from './scan-rules'
import { cameraAvailable, scanView } from './scan-view'
import { icons } from './icons'
import './style.css'

type Layer = 'A' | 'B' | 'C'

const localConnectionHelp = 'Cannot reach this host. Allow local network access in your browser, ' +
  'or use an HTTPS address, the native client or the game’s own address.'
const form = document.querySelector<HTMLFormElement>('#hosts')!
const entry = form.parentElement!
const title = form.querySelector('h1')!
const address = form.querySelector<HTMLInputElement>('input')!
const player = form.querySelector<HTMLInputElement>('#player')!
const button = form.querySelector<HTMLButtonElement>('#action button')!
const scanButton = form.querySelector<HTMLButtonElement>('#scan')!
const otherAddresses = form.querySelector<HTMLElement>('#other-addresses')!
const openGame = form.querySelector<HTMLButtonElement>('#open-game')!
const copyReport = form.querySelector<HTMLButtonElement>('#copy-report')!
const warning = form.querySelector<HTMLElement>('#unencrypted')!
const action = warning.parentElement!
const status = form.querySelector<HTMLOutputElement>('output')!
const savedHosts = form.querySelector<HTMLFieldSetElement>('#saved-hosts')!
const savedList = savedHosts.querySelector('ul')!
const savedTitle = savedHosts.querySelector('legend')!
let pending: AbortController | undefined
let session: CoreSession | undefined
let current: ReturnType<typeof play> | undefined
let joining = false
let reconnecting = false
let updating = false
let refreshUpdate = () => {}
let begin: ((name: string) => Promise<void>) | undefined
/** The addresses of a scanned code that listed several: the one in front, and the others. */
let listed: { front: string; others: string[]; race: boolean } | undefined
let checkingList = false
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
  const focused = document.activeElement
  const held = focused instanceof HTMLButtonElement && savedList.contains(focused)
    ? { control: focused.className, origin: focused.closest('li')!.querySelector('.host-address')!.textContent } : undefined
  const onSavedTitle = focused === savedTitle
  savedHosts.hidden = hosts.length === 0
  savedList.replaceChildren(...hosts.map(host => {
    const row = document.createElement('li')
    const choose = document.createElement('button')
    choose.type = 'button'
    choose.className = 'host-choose'
    const where = document.createElement('span')
    where.className = 'host-address'
    where.textContent = host.origin
    choose.append(where)
    if (host.origin.startsWith('http:')) {
      const mark = document.createElement('span')
      mark.className = 'host-open'
      mark.textContent = 'Not encrypted'
      choose.append(' ', mark)
    }
    choose.onclick = () => {
      if (joining || entry.hidden) return
      listed = undefined
      reset()
      address.value = host.origin
      // The offer above the list is gone, which moves the focused row with no new focus.
      revealFocus()
    }
    const forget = document.createElement('button')
    forget.type = 'button'
    forget.className = 'host-forget'
    forget.innerHTML = `<svg viewBox="0 0 24 24" aria-hidden="true" focusable="false"><path d="${icons.close}"/></svg>`
    forget.setAttribute('aria-label', 'Forget ' + host.origin)
    forget.onclick = event => {
      // This chooses its own place for focus, so the redraw must not.
      forget.blur()
      renderSavedHosts(forgetHost(host.origin))
      // The button is gone. A heading takes focus, where a repeated key acts on nothing.
      // A pointer leaves the page where it is.
      const heading = savedHosts.hidden ? title : savedTitle
      heading.focus({ preventScroll: event.detail > 0 })
    }
    row.append(choose, forget)
    return row
  }))
  // The list's heading goes with its last host.
  if (onSavedTitle && savedHosts.hidden) title.focus({ preventScroll: true })
  if (!held) return
  const row = [...savedList.children].find(row => row.querySelector('.host-address')!.textContent === held.origin)
  const next = row?.querySelector<HTMLButtonElement>('.' + held.control) ?? (savedHosts.hidden ? button : savedTitle)
  next.focus({ preventScroll: true })
}

// A new check takes the layer choices off the page until its offer. Focus goes back to the one used.
async function recheck(choice: HTMLInputElement) {
  const focused = document.activeElement === choice
  await check()
  if (focused && document.activeElement === document.body)
    (choice.isConnected ? choice : button).focus({ preventScroll: true })
}

function reset() {
  pending?.abort()
  pending = undefined
  checkingList = false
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
  scanButton.disabled = updating
  // Which button is the main one follows from these.
  form.classList.remove('offered', 'blocked')
  openGame.hidden = true
  copyReport.hidden = true
  otherAddresses.hidden = true
  otherAddresses.replaceChildren()
  joining = false
  reconnecting = false
  button.textContent = 'Check host'
  status.textContent = ''
  entry.hidden = false
  refreshUpdate()
}

function offerGamePage(origin: string) {
  form.classList.add('blocked')
  openGame.hidden = false
  // The only other site ever opened: the unencrypted host's own page.
  openGame.onclick = () => location.assign(origin)
}

/** After a failed check, offer all the other addresses, the one in front first. */
function offerOthers(origin: string) {
  const addresses = listed ? [listed.front, ...listed.others] : []
  if (!addresses.includes(origin)) return
  otherAddresses.replaceChildren(...addresses.filter(other => other !== origin).map(other => {
    const choose = document.createElement('button')
    choose.type = 'button'
    choose.textContent = 'Try ' + new URL(other).hostname
    choose.onclick = () => {
      if (updating) return
      // Try again must respect an explicit choice, even one of the front address.
      if (listed) listed.race = false
      address.value = other
      // The button goes with the check. A heading takes focus, where a repeated key acts on nothing.
      title.focus({ preventScroll: true })
      void check()
    }
    return choose
  }))
  otherAddresses.hidden = !otherAddresses.childElementCount
}

/** Says why the host of this attempt was not reached. */
async function explain(origin: string, attempt: AbortSignal) {
  const [own, denied, undecided] = await Promise.all(
    [ownAddresses(), deniedAccess(origin), undecidedAccess(origin)])
  if (attempt.aborted) return
  const failure = checkFailure({ origin, own, denied, undecided: Boolean(undecided), blocked: cannotConnect(origin) })
  const note = appNote()
  showFailure(status, failure, note)
  if (failure.cause === 'blocked') offerGamePage(origin)
  else offerOthers(origin)
  button.textContent = 'Try again'
  const report = reportText(failure, origin, note)
  copyReport.textContent = 'Copy report'
  copyReport.hidden = false
  copyReport.onclick = () => {
    void navigator.clipboard.writeText(report).then(
      () => { copyReport.textContent = 'Report copied' },
      () => { copyReport.textContent = 'Could not copy the report' })
  }
  // The buttons come into view, but never at the cost of the cause.
  copyReport.scrollIntoView({ block: 'nearest' })
  status.firstElementChild!.scrollIntoView({ block: 'nearest' })
}

async function check(reconnect?: JoinTarget, maximum?: Layer, origin = enteredAddress(address.value)) {
  if (updating) return
  const candidates = !reconnect && listed?.race ? listed : undefined
  const seatId = reconnect?.seatId
  reset()
  checkingList = Boolean(candidates)
  reconnecting = Boolean(reconnect)
  // The session is coming back, and a scanner left open would cover it and could end it.
  if (reconnecting) scanButton.disabled = true
  refreshUpdate()
  const attempt = new AbortController()
  pending = attempt
  status.textContent = reconnect ? 'Reconnecting…' : 'Checking host…'
  const prompting = (waiting: boolean) => {
    status.textContent = waiting ? 'Checking host… If your browser asks, allow local network access.' : 'Checking host…'
  }
  let local = false
  let asked: SessionHost | undefined
  let offered = false
  try {
    let host = new SessionHost(origin)
    // A reconnect shows the origin it kept. An accepted link gives way to its host.
    if (reconnect || address.value.includes('#host=')) address.value = host.origin
    if (candidates && cannotConnect(host.origin)) return await explain(host.origin, attempt.signal)
    const core = await loadCore(wasmUrl)
    attempt.signal.throwIfAborted()
    const installed = supportsMovement ? ['stream', 'profile', 'movement', 'dragContinuity', 'streamIdentity'] : ['stream']
    installed.push('hostShaders')
    if (supportsPrediction) installed.push('prediction')
    const tier = maximum ?? (supportsMovement && extras.checked ? (supportsPrediction && prediction.checked ? 'A' : 'B') : 'C')
    let fallbackSince: number | undefined
    if (candidates) {
      const result = await raceAddresses(candidates, {
        core, installed, preference: tier, signal: attempt.signal, since: performance.now(), prompting,
      })
      attempt.signal.throwIfAborted()
      host = new SessionHost('winner' in result ? result.winner : candidates.front)
      address.value = host.origin
      if ('explain' in result) return await explain(host.origin, attempt.signal)
      if ('failure' in result) {
        asked = result.host
        throw result.failure
      }
      if ('fallbackSince' in result) fallbackSince = result.fallbackSince
    }
    local = !host.secure
    const permission = !reconnect && await undecidedAccess(host.origin)
    attempt.signal.throwIfAborted()
    if (permission) prompting(true)
    session ??= core.createSession()
    asked = host
    const offer = await host.start(session, attempt.signal, installed, tier, fallbackSince)
    attempt.signal.throwIfAborted()
    offered = true
    if (listed) listed.race = false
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
      }, offer.streamIdentity)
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
        void recheck(extras)
      }
      // A host can list layer A with only movement as a requirement.
      if (host.secure && supportsPrediction && extras.checked && offer.available[2]?.layer === 'A') {
        action.before(predictionChoice)
        prediction.onchange = () => { void recheck(prediction) }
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
            offer.dragContinuity, offer.minor, offer.gameId)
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
    form.classList.add('offered')
    // The offer's controls move the focused one, with no event to say so.
    revealFocus()
    if (reconnect) join(reconnect.name)
  } catch (error) {
    if (attempt.signal.aborted) return
    // A request ends in one of these two when it is cut off or runs out of time.
    if (error instanceof Error && !(error instanceof TypeError) && error.name !== 'TimeoutError')
      status.textContent = error.message
    else if (!asked) status.textContent = 'Couch Client did not load completely. Reload the page and try again.'
    // Only a host that never answered was not reached.
    // The explanation places the other addresses itself, above what it scrolls to.
    else if (!asked.answered) return await explain(asked.origin, attempt.signal)
    else status.textContent = error instanceof TypeError
      ? 'The host\u2019s reply was incomplete.' : 'The host took too long.'
    if (asked && !offered) offerOthers(asked.origin)
  } finally {
    if (!attempt.signal.aborted) checkingList = false
    if (reconnect && !attempt.signal.aborted) {
      reconnecting = false
      scanButton.disabled = updating || joining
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
  scanButton.disabled = true
  joining = true
  refreshUpdate()
  button.textContent = 'Cancel'
  status.textContent = 'Joining…'
  void begin?.(name)
}

// The pinned Join block covers what scrolls under it, so keyboard focus moves clear of it.
function revealFocus() {
  const target = document.activeElement
  if (!(target instanceof HTMLElement) || !form.contains(target) || !target.matches(':focus-visible')) return
  // A layer checkbox shows its focus on the whole line.
  const marked = target.closest<HTMLElement>('.extra-controls') ?? target
  const cover = action.getBoundingClientRect()
  const box = marked.getBoundingClientRect()
  const clear = warning.hidden || action.contains(target) || box.right <= cover.left || box.left >= cover.right
  const room = clear ? 0 : cover.height
  // The block pins to the bottom for what comes before it and to the top for what follows.
  const before = action.compareDocumentPosition(marked) & Node.DOCUMENT_POSITION_PRECEDING
  // A line taller than what is left cannot show whole, so its box is brought into view after it.
  for (const part of new Set([marked, target])) {
    part.style.scrollMargin = before ? `0 0 ${room}px` : `${room}px 0 0`
    part.scrollIntoView({ block: 'nearest' })
    part.style.scrollMargin = ''
  }
}
form.addEventListener('focusin', revealFocus)
window.addEventListener('resize', revealFocus)
// A new text size moves the page without a window resize. The heading grows with it.
new ResizeObserver(revealFocus).observe(title)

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
  listed = undefined
  reset()
  try {
    address.value = sessionOrigin(host)
  } catch {
    address.value = ''
    status.textContent = 'Enter a separate HTTPS address or a private IPv4 address.'
  }
}

// A scanned code is checked at once. Joining stays the player's step.
const scanner = scanView(document.querySelector<HTMLDialogElement>('#scanner')!, (origin, others) => {
  if (updating) return
  address.value = origin
  listed = others.length ? { front: origin, others, race: true } : undefined
  if (!cannotConnect(origin)) {
    void check()
    return
  }
  reset()
  status.textContent = 'This browser can\u2019t connect from here'
  offerGamePage(origin)
  openGame.scrollIntoView({ block: 'nearest' })
})
scanButton.onclick = () => {
  if (checkingList) reset()
  scanner.open(scanButton)
}
async function offerScanning() {
  scanButton.hidden = !await cameraAvailable()
  form.classList.toggle('can-scan', !scanButton.hidden)
}
void offerScanning()
navigator.mediaDevices?.addEventListener?.('devicechange', () => { void offerScanning() })

// A typed address is no longer one of a scanned code's.
address.addEventListener('input', () => {
  listed = undefined
  reset()
})
if (import.meta.env.PROD) {
  refreshUpdate = appUpdates(form.querySelector<HTMLButtonElement>('#update')!,
    form.querySelector<HTMLElement>('#update-message')!, () => !joining && !reconnecting && !entry.hidden, value => {
      updating = value
      if (value) {
        scanner.close()
        reset()
      }
      address.disabled = value
      player.disabled = value
      button.disabled = value
      savedHosts.disabled = value
      scanButton.disabled = value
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
  scanner.close()
  reset()
  session?.free()
  session = undefined
})
