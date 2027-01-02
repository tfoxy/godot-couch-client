import { englishText, t } from '../i18n'
import type { Join } from '../join'
import type { HostPage, OfferRequest } from '../join/offer'
import { deniedAccess, enteredAddress, sessionOrigin, SessionHost, undecidedAccess } from '../session-host'
import { raceAddresses } from './address-race'
import { appNote, checkFailure, reportText } from './check-failure'
import { showFailure } from './failure-view'
import { ownAddresses } from './own-address'
import { forgetHost, loadSavedHosts, rememberHost, type SavedHost } from './saved-hosts'
import { appUpdates } from './app-update'
import { cannotConnect } from './scan-rules'
import { cameraAvailable, scanView } from './scan-view'
import { icons } from '../icons'
import { enterFullScreen, joinsByItself, leaveLandscape } from '../landscape'

export function mountAddress(form: HTMLFormElement, connect: (page: HostPage) => Join) {
  const entry = form.parentElement!
  const title = form.querySelector('h1')!
  const address = form.querySelector<HTMLInputElement>('#address')!
  const player = form.querySelector<HTMLInputElement>('#player')!
  const button = form.querySelector<HTMLButtonElement>('#action button')!
  const scanButton = form.querySelector<HTMLButtonElement>('#scan')!
  const otherAddresses = form.querySelector<HTMLElement>('#other-addresses')!
  const openGame = form.querySelector<HTMLButtonElement>('#open-game')!
  const copyReport = form.querySelector<HTMLButtonElement>('#copy-report')!
  const status = form.querySelector<HTMLOutputElement>('output')!
  const savedHosts = form.querySelector<HTMLFieldSetElement>('#saved-hosts')!
  const savedList = savedHosts.querySelector('ul')!
  const savedTitle = savedHosts.querySelector('legend')!
  let pickedHost: string | undefined
  let updating = false
  let refreshUpdate = () => {}
  /** The addresses of a scanned code that listed several: the one in front, and the others. */
  let listed: { front: string; others: string[]; race: boolean } | undefined

  function reset() {
    form.classList.remove('blocked')
    openGame.hidden = true
    copyReport.hidden = true
    otherAddresses.hidden = true
    otherAddresses.replaceChildren()
  }

  function update() {
    const { joining, reconnecting } = join
    savedHosts.disabled = updating || joining
    // An open scanner could cover the returning session and end it.
    scanButton.disabled = updating || joining || reconnecting
    refreshUpdate()
  }

  function origin() {
    pickedHost = undefined
    return enteredAddress(address.value)
  }

  function offerGamePage(origin: string) {
    form.classList.add('blocked')
    openGame.hidden = false
    // The only other site ever opened: the unencrypted host's own page.
    openGame.onclick = () => location.assign(origin)
  }

  /** Says why the host of this attempt was not reached. `failed` gives the message the
   * form, once it is there to show. */
  async function explain(origin: string, attempt: AbortSignal, failed?: () => void) {
    const [own, denied, undecided] = await Promise.all(
      [ownAddresses(), deniedAccess(origin), undecidedAccess(origin)])
    if (attempt.aborted) return
    failed?.()
    const facts = { origin, own, denied, undecided: Boolean(undecided), blocked: cannotConnect(origin) }
    const failure = checkFailure(facts)
    const note = appNote()
    showFailure(status, failure, note)
    if (failure.cause === 'blocked') offerGamePage(origin)
    else offerOthers(origin)
    button.textContent = t('common.retry')
    const report = reportText(checkFailure(facts, englishText), origin, appNote(navigator.userAgent, englishText))
    copyReport.textContent = t('common.copy_report')
    copyReport.hidden = false
    copyReport.onclick = () => {
      void navigator.clipboard.writeText(report).then(
        () => { copyReport.textContent = t('hosts.report_copied') },
        () => { copyReport.textContent = t('hosts.report_failed') })
    }
    // The buttons come into view, but never at the cost of the cause.
    copyReport.scrollIntoView({ block: 'nearest' })
    status.firstElementChild!.scrollIntoView({ block: 'nearest' })
  }

  async function check(origin: string, request: OfferRequest) {
    const { signal, installed, preference, reconnect } = request
    const candidates = !reconnect && listed?.race ? listed : undefined
    const prompting = (waiting: boolean) => {
      request.permission?.(waiting ? t('hosts.checking_permission') : undefined)
      // The list of steps says it in its first row.
      if (!form.classList.contains('stepping'))
        status.textContent = waiting ? t('hosts.checking_permission') : t('hosts.checking')
    }
    let asked: SessionHost | undefined
    try {
      let host = new SessionHost(origin)
      // A reconnect shows the origin it kept. An accepted link gives way to its host.
      if (reconnect || address.value.includes('#host=')) address.value = host.origin
      if (candidates && cannotConnect(host.origin))
        return await explain(host.origin, signal, request.failed)
      const core = await request.load()
      signal.throwIfAborted()
      let fallbackSince: number | undefined
      if (candidates) {
        const result = await raceAddresses(candidates, {
          core, installed, preference, signal, since: performance.now(), prompting,
        })
        signal.throwIfAborted()
        host = new SessionHost('winner' in result ? result.winner : candidates.front)
        address.value = host.origin
        request.named?.(host.origin)
        if ('explain' in result) return await explain(host.origin, signal, request.failed)
        if ('failure' in result) {
          asked = result.host
          throw result.failure
        }
        if ('fallbackSince' in result) fallbackSince = result.fallbackSince
      }
      const permission = !reconnect && await undecidedAccess(host.origin)
      signal.throwIfAborted()
      if (permission) prompting(true)
      asked = host
      const result = await request.ask(core, host, fallbackSince)
      signal.throwIfAborted()
      if (!result.offer.ok) {
        offerOthers(host.origin)
        return result
      }
      if (listed) listed.race = false
      renderSavedHosts(rememberHost(host.origin))
      return result
    } catch (error) {
      // Recovery and access checks keep their own message and retry schedule.
      if (signal.aborted || reconnect) return
      // A request ends in one of these two when it is cut off or runs out of time.
      const own = error instanceof Error && !(error instanceof TypeError) && error.name !== 'TimeoutError'
      // Only a host that never answered was not reached.
      // The explanation places the other addresses itself, above what it scrolls to.
      if (!own && asked && !asked.answered) return await explain(asked.origin, signal, request.failed)
      request.failed?.()
      if (own) status.textContent = error.message
      else if (!asked) status.textContent = t('hosts.client_incomplete')
      else status.textContent = error instanceof TypeError
        ? t('hosts.incomplete') : t('hosts.timeout')
      if (asked) offerOthers(asked.origin)
    }
  }

  /** After a failed check, offer all the other addresses, the one in front first. */
  function offerOthers(origin: string) {
    const addresses = listed ? [listed.front, ...listed.others] : []
    if (!addresses.includes(origin)) return
    otherAddresses.replaceChildren(...addresses.filter(other => other !== origin).map(other => {
      const choose = document.createElement('button')
      choose.type = 'button'
      choose.textContent = t('hosts.try_address', { address: new URL(other).hostname })
      choose.onclick = () => {
        if (updating) return
        // Try again must respect an explicit choice, even one of the front address.
        if (listed) listed.race = false
        address.value = other
        // The button goes with the check. A heading takes focus, where a repeated key acts on nothing.
        title.focus({ preventScroll: true })
        void join.start(other)
      }
      return choose
    }))
    otherAddresses.hidden = !otherAddresses.childElementCount
  }

  function renderSavedHosts(hosts: SavedHost[]) {
    const focused = document.activeElement
    const held = focused instanceof HTMLButtonElement && savedList.contains(focused)
      ? { control: focused.className, origin: focused.closest('li')!.querySelector('.host-address')!.textContent } : undefined
    const onSavedTitle = focused === savedTitle
    savedHosts.hidden = hosts.length === 0
    join.showIdentity(hosts.length > 0)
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
        mark.textContent = t('hosts.not_encrypted')
        choose.append(' ', mark)
      }
      choose.onclick = () => {
        if (join.joining || entry.hidden) return
        listed = undefined
        pickedHost = host.origin
        address.value = host.origin
        void join.start(host.origin)
      }
      const forget = document.createElement('button')
      forget.type = 'button'
      forget.className = 'host-forget'
      forget.innerHTML = `<svg viewBox="0 0 24 24" aria-hidden="true" focusable="false"><path d="${icons.close}"/></svg>`
      forget.setAttribute('aria-label', t('hosts.forget', { address: host.origin }))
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

  function restoreFocus() {
    // Remembering a successful check rebuilds and reorders the list.
    const row = [...savedList.querySelectorAll<HTMLButtonElement>('.host-choose')]
      .find(button => button.querySelector('.host-address')?.textContent === pickedHost)
    const target = row ?? address
    target.focus()
    target.scrollIntoView({ block: 'nearest' })
  }

  const join = connect({ origin, check, reset, update, restoreFocus, get updating() { return updating } })

  // A QR link supplies only an editable address. Checking it still needs a player action.
  function prefillHost() {
    if (!location.hash.startsWith('#host=')) return
    const host = location.hash.slice('#host='.length)
    history.replaceState(history.state, '', location.pathname + location.search)
    if (join.joining || updating || entry.hidden) return
    listed = undefined
    join.reset()
    try {
      address.value = sessionOrigin(host)
    } catch {
      address.value = ''
      status.textContent = t('hosts.separate_address')
    }
  }

  // Unlike a link opened in this tab, a scanned code is an explicit host choice.
  const scanner = scanView(document.querySelector<HTMLDialogElement>('#scanner')!, (origin, others) => {
    if (updating) return
    pickedHost = undefined
    address.value = origin
    listed = others.length ? { front: origin, others, race: true } : undefined
    if (!cannotConnect(origin)) {
      void join.start(origin)
      return
    }
    join.reset()
    status.textContent = t('hosts.blocked')
    offerGamePage(origin)
    openGame.scrollIntoView({ block: 'nearest' })
  }, leaveLandscape)
  const scanSettings = document.querySelector<HTMLButtonElement>('#scanner .entry-gear')!
  scanSettings.innerHTML = form.querySelector('.entry-gear')!.innerHTML
  scanSettings.onclick = () => {
    scanner.close()
    join.openSettings(scanButton)
  }
  scanButton.onclick = () => {
    // An outstanding offer could otherwise join automatically under the scanner.
    if (join.checking) join.reset()
    // A scanned code can lead into the game with no other press.
    if (joinsByItself()) enterFullScreen()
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
    join.reset()
  })
  if (import.meta.env.PROD) {
    refreshUpdate = appUpdates(form.querySelector<HTMLButtonElement>('#update')!,
      form.querySelector<HTMLElement>('#update-message')!, () => !form.classList.contains('offered') && !join.reconnecting && !entry.hidden, value => {
        updating = value
        if (value) {
          scanner.close()
          join.reset()
        }
        address.disabled = value
        player.disabled = value
        form.querySelector<HTMLInputElement>('#automatic')!.disabled = value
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
  })
}
