import { t } from '../i18n'
import type { Core } from '../../core'
import { refusalText, type SessionHost } from '../session-host'
import { createApp, h, ref, watch } from 'vue'
import SecureHint from '../SecureHint.vue'
import type { SecureWays } from '../secure-hint'
import { ResourceMemory } from '@scenewire/render-stream-client'
import ReconnectOverlay from '../ReconnectOverlay.vue'
import { icons } from '../icons'
import { menuGamepad } from '../menu-gamepad'
import { preferences, preferredLayer, supportsMovement, supportsPrediction, validName } from './preferences'
import { play, seatUnavailable, type JoinTarget } from '../session'
import { supportsSound, unlockSound } from '../browser-sound'
import { recoveryView, shapeQuietMs } from './recovery'
import { playerPicker } from './players'
import { loadProfile } from '../session-profile'
import { stepsView } from './steps-view'
import { answered, enterFullScreen, enterLandscape, joinsByItself, leaveLandscape } from '../landscape'
import { directOffer, offerSession, type HostPage, type Layer } from './offer'

const localConnectionHelp = t('join.local_help')
/** The most a joined host's resource files take of this page's memory. */
const resourceBytes = 128 << 20

interface StartOptions {
  reconnect?: JoinTarget
  maximum?: Layer
  manual?: boolean
  notice?: string
  resume?: JoinTarget
}

/** Without a host picker the caller can start directly with an origin. */
export function createJoin(form: HTMLFormElement, page?: HostPage) {
  const entry = form.parentElement!
  menuGamepad(entry)
  const title = form.querySelector('h1')
  const player = form.querySelector<HTMLInputElement>('#player')!
  const button = form.querySelector<HTMLButtonElement>('#action button')!
  const warning = form.querySelector<HTMLElement>('#unencrypted')!
  const action = button.parentElement!
  const status = form.querySelector<HTMLOutputElement>('output')!
  const older = document.createElement('button')
  older.type = 'button'
  older.className = 'other-page'
  older.textContent = t('hosts.other_page')
  let pending: AbortController | undefined
  // Joins lost before the first picture. A host that assigns a stream answers, so the
  // recovery's own limit never runs out: these are counted instead.
  let losses = 0
  let current: ReturnType<typeof play> | undefined
  let joining = false
  let recovery: ReturnType<typeof recoveryView> | undefined
  let begin: ((choice: JoinTarget) => Promise<void>) | undefined
  let picker: ReturnType<typeof playerPicker> | undefined
  let retry: (() => void) | undefined
  let accessWait: { options: StartOptions; text: string } | undefined
  const notice = document.createElement('div')
  notice.className = 'join-notice'
  notice.setAttribute('role', 'alert')

  const offers = offerSession()
  const check = page?.check ?? directOffer
  let lastOrigin: string | undefined
  // The resource files of the joined host. The receiver that replaces one, after a turn, a
  // return or a seat change, takes them from here instead of asking the host again.
  let resources: { origin: string; memory: ResourceMemory } | undefined
  function resourcesOf(origin: string) {
    if (resources && resources.origin !== origin) forgetResources()
    resources ??= { origin, memory: new ResourceMemory({ maxBytes: resourceBytes }) }
    return resources.memory
  }
  /** For leaving, another host and the end of the session. Not part of `reset`, which a restart
   * on the same host passes through. */
  function forgetResources() {
    const memory = resources?.memory
    resources = undefined
    // A close arrives here before its receiver is disposed, and a running one fills the memory again.
    if (memory) queueMicrotask(() => memory.clear())
  }

  // The button is also Connect, Cancel and Retry. Only Join waits for a name, as in the app.
  let asksName = false
  function checkName() {
    button.disabled = Boolean(page?.updating) || (asksName && !player.value.trim())
  }
  function submitAs(label: string, needsName = false) {
    button.textContent = label
    asksName = needsName
    checkName()
  }

  const automatic = form.querySelector<HTMLInputElement>('#automatic')
  const hosted = !automatic
  const identity = form.querySelector<HTMLElement>('#identity')!
  const home = identity.parentElement!
  const cancel = document.createElement('button')
  cancel.type = 'button'
  cancel.className = 'cancel-selection'
  cancel.textContent = t('common.cancel')
  cancel.hidden = true
  action.after(cancel)
  let hasHosts = false
  let target: JoinTarget | undefined

  function showIdentity(saved = hasHosts) {
    hasHosts = saved
    const offered = form.classList.contains('offered')
    identity.hidden = button.hidden || (!hasHosts && !preferences.name && !offered && !identity.contains(document.activeElement))
  }
  player.oninput = () => {
    preferences.name = player.value
    checkName()
  }
  if (automatic) {
    automatic.onchange = () => { preferences.automatic = automatic.checked }
    watch(() => preferences.automatic, on => { automatic.checked = on }, { immediate: true, flush: 'sync' })
  }
  watch(() => preferences.name, name => {
    if (player.value !== name) player.value = name
    checkName()
    showIdentity()
  }, { immediate: true, flush: 'sync' })

  const settings = createApp(ReconnectOverlay, { entry, onLeave: leave })
    .mount(entry.appendChild(document.createElement('div'))) as InstanceType<typeof ReconnectOverlay>
  const selectionWays = ref<SecureWays>()
  const selectionHint = document.createElement('div')
  selectionHint.className = 'selection-hint'
  form.querySelector('header')!.after(selectionHint)
  createApp({ render: () => h(SecureHint, { ways: selectionWays.value }) }).mount(selectionHint)
  const gear = form.querySelector<HTMLButtonElement>('.entry-gear')!
  gear.innerHTML = `<svg viewBox="0 0 24 24" aria-hidden="true" focusable="false"><path d="${icons.settings}"/></svg>`
  gear.onclick = () => settings.open(gear)

  // A new choice needs a fresh offer and its own artifact descriptors, including during play.
  watch(preferredLayer, () => {
    if (!lastOrigin || (!pending && !recovery)) return
    if (accessWait) {
      void start(lastOrigin, { ...accessWait.options, maximum: preferredLayer() }, accessWait.text)
      return
    }
    const choice = current?.target ?? target
    if (choice) recover(lastOrigin, choice, preferredLayer())
    else void start(lastOrigin, { manual: true })
  }, { flush: 'sync' })

  function nameEntry(allowed: boolean) {
    const focused = document.activeElement
    button.hidden = !allowed
    const label = automatic?.parentElement
    if (label && allowed !== identity.contains(label)) {
      if (allowed) {
        identity.append(label)
        action.after(cancel)
      } else form.querySelector('#players')!.after(cancel, label)
    }
    showIdentity()
    if (focused instanceof HTMLElement && (focused === automatic || focused === cancel) && focused !== document.activeElement)
      focused.focus({ preventScroll: true })
  }

  function stopPicking() {
    picker?.stop()
    picker = undefined
    nameEntry(true)
    notice.remove()
    retry = undefined
  }

  function clearAttempt(keepSteps = false) {
    if (!keepSteps) steps.end()
    accessWait = undefined
    pending?.abort()
    pending = undefined
    stopPicking()
    current?.leave()
    current = undefined
    begin = undefined
    target = undefined
  }

  function finishRecovery() {
    losses = 0
    recovery?.stop()
    recovery = undefined
    settings.returning = undefined
    form.hidden = false
  }

  function showSelection() {
    if (title) title.textContent = t('join.title')
    form.classList.add('offered')
    const focused = document.activeElement
    action.before(identity)
    if (focused instanceof HTMLElement && identity.contains(focused)) focused.focus({ preventScroll: true })
    cancel.hidden = !page
    entry.scrollTop = 0
    showIdentity()
    page?.update()
  }

  // Rechecking the offer for a different layer or a refused choice stays
  // on the same history entry. The host address never goes into the URL.
  function rememberSelection() {
    if (page && !history.state?.playerSelection)
      history.pushState({ playerSelection: true }, '')
  }

  function cancelSelection() {
    settings.close()
    forgetResources()
    // A join that restarts is still under way, while its list runs.
    if (hosted && (joining || steps.afterJoin) && lastOrigin) return selection(lastOrigin, '')
    reset()
    page?.restoreFocus()
    if (history.state?.playerSelection) history.back()
  }

  cancel.onclick = cancelSelection
  const steps = stepsView(form, cancelSelection, () => settings.shown, () => settings.close())
  const choosing = () => page && !entry.hidden && !recovery && form.classList.contains('offered')
  window.addEventListener('keydown', event => {
    if (event.key === 'Escape' && (steps.shown || choosing()) && !settings.shown) {
      event.preventDefault()
      cancelSelection()
    }
  })
  window.addEventListener('popstate', () => {
    if (choosing() && !history.state?.playerSelection)
      cancelSelection()
  })

  /** With `keepSteps` the join goes on: its list stays over the form, with its warning. */
  function reset(keepSteps = false) {
    leaveLandscape()
    clearAttempt(keepSteps)
    finishRecovery()
    older.remove()
    settings.otherPage = undefined
    settings.secureWays = undefined
    selectionWays.value = undefined
    if (!keepSteps) warning.hidden = true
    settings.unencrypted = false
    player.readOnly = false
    if (title) title.textContent = hosted ? t('join.title') : t('hosts.title')
    cancel.hidden = true
    if (!home.contains(identity)) home.prepend(identity)
    form.classList.remove('offered')
    showIdentity()
    page?.reset()
    joining = false
    submitAs(t('hosts.connect'))
    status.textContent = ''
    entry.hidden = false
    page?.update()
  }

  function leave() {
    settings.close()
    forgetResources()
    if (hosted && lastOrigin) return selection(lastOrigin, t('session.left'))
    reset()
    status.textContent = t('session.left')
    title?.focus()
  }

  function recover(origin: string, choice: JoinTarget, maximum: Layer, presentation = false, dropped = false) {
    if (!recovery) {
      const dispose = current?.retainPicture()
      if (!current || (!dispose && !dropped)) {
        // A layer can also change while the initial join is still loading.
        void start(origin, { resume: choice, maximum })
        return
      }
      form.hidden = true
      entry.hidden = false
      recovery = recoveryView(current.anchor, dispose, dropped ? 0 : presentation ? shapeQuietMs : 500, () => {
        const last = current?.target ?? target ?? choice
        reset()
        forgetResources()
        status.textContent = t('session.reconnect_failed')
        submitAs(t('common.retry'))
        retry = () => { void start(origin, { resume: last }) }
        button.focus()
      })
      settings.returning = recovery.overlay
    }
    void start(origin, { reconnect: choice, maximum })
  }

  /** The list gives way to a message on the form, which shows no connection's warning. */
  function endSteps() {
    if (steps.active) warning.hidden = true
    steps.end()
    if (!recovery && !accessWait) leaveLandscape()
  }

  /** The game follows this start with no other press. */
  const joins = ({ resume, manual }: StartOptions) => Boolean(resume) || (!hosted && !manual && joinsByItself())

  function tryAgain(origin: string, options: StartOptions) {
    if (accessWait) return waitForAccess(origin, options, accessWait.text, false)
    recovery?.retry(() => { void start(origin, options) })
  }

  function retryByName(origin: string, choice: JoinTarget, maximum?: Layer) {
    const byName = { name: choice.name }
    if (recovery) recover(origin, byName, maximum ?? preferredLayer())
    else void start(origin, { resume: byName, maximum })
  }

  function selection(origin: string, text: string) {
    void start(origin, { manual: true, notice: text })
  }

  function showNotice(text: string) {
    notice.textContent = text
    identity.before(notice)
  }

  function waitForAccess(origin: string, options: StartOptions, text: string, answered: boolean) {
    const again = () => { void start(origin, options, text) }
    if (!recovery && current) reset()
    accessWait = { options, text }
    if (recovery) {
      recovery.waitForAccess(text, again, answered)
      return
    }
    if (joins(options)) enterFullScreen()
    status.textContent = text
    const timer = setTimeout(again, 2000)
    pending = new AbortController()
    pending.signal.addEventListener('abort', () => clearTimeout(timer))
    retry = again
  }

  function refused(host: SessionHost, code: string | undefined, text: string, options: StartOptions) {
    const { origin, otherPage } = host
    const choice = options.reconnect ?? options.resume
    // The retry by name is the same join, so its list goes on.
    const byName = code === 'place-taken' && choice?.playerId && !choice.seatId ? choice : undefined
    if (!byName) endSteps()
    if (code === 'access-off') {
      waitForAccess(origin, options, text, true)
      settings.otherPage = otherPage
      return
    }
    // Neither refusal is explained: the player selection that follows says enough.
    if (code === 'name-unknown' || code === 'place-taken') {
      if (byName) {
        retryByName(origin, byName, options.maximum)
        return
      }
      text = choice?.seatId ? seatUnavailable : ''
    }
    if (current || recovery) reset()
    // A refused name or place leads to another choice on this host; anything else ends the session.
    if (code !== 'name-unknown' && code !== 'place-taken') forgetResources()
    settings.otherPage = otherPage
    settings.secureWays = host.secureWays
    status.textContent = text
    if (code === 'picture-unsupported') {
      if (otherPage) {
        older.onclick = () => location.assign(otherPage)
        status.after(older)
      }
      submitAs(t('common.retry'))
      retry = () => { void start(origin, options) }
    } else if (code === 'name-unknown' || code === 'place-taken') {
      // A refused offer negotiated no switches. A new name needs a fresh offer.
      settings.unencrypted = origin.startsWith('http:')
      warning.hidden = !settings.unencrypted
      showSelection()
      selectionWays.value = host.secureWays
      rememberSelection()
      status.textContent = ''
      if (text) showNotice(text)
      if (!settings.shown) player.focus()
      submitAs(t('join.submit'), true)
      retry = () => {
        const name = player.value.trim()
        if (!validName(name)) return player.focus()
        // The new offer can take a while, and the join's list runs from the press on.
        steps.joining(name)
        void start(origin, { resume: { name } })
      }
    }
  }

  async function selectPlayer(core: Core, host: SessionHost, allowAutomatic: boolean) {
    // Only the first snapshot can use a saved name. An edit made while the
    // list is open must never become an automatic join on a later refresh.
    const saved = preferences.name
    let first = true
    function load() {
      retry = cancelSelection
      cancel.hidden = true
      submitAs(t('common.cancel'))
      // The list of steps says so while it is up.
      status.textContent = steps.shown ? '' : t('join.loading_players')
      return picker!.refresh()
    }

    picker = playerPicker(core, host, status, row => pick(row.name, row.id), list => {
      const empty = !list.players.length
      if (first && allowAutomatic && empty && validName(saved) && saved === preferences.name) {
        join()
        return
      }
      steps.end()
      const focused = document.activeElement
      const canType = list.nameEntry || empty
      nameEntry(canType)
      if (retry) {
        retry = undefined
        submitAs(t('join.submit'), true)
        cancel.hidden = !page
        status.textContent = ''
      }
      if ((first || form.contains(focused)) && focused !== automatic && !settings.shown) {
        if (!canType && (first || focused === player || focused === button)) {
          const control = form.querySelector<HTMLButtonElement>('#players button:not([disabled])') ?? automatic ?? gear
          control.focus()
        } else if (first && canType) {
          player.focus()
        }
      }
      if (first && notice.isConnected) notice.scrollIntoView({ block: 'nearest' })
      first = false
    }, text => {
      steps.end()
      const held = document.activeElement?.closest('#players')
      nameEntry(true)
      cancel.hidden = !page
      submitAs(t('common.retry'))
      status.textContent = text
      retry = () => { void load() }
      if (held || document.activeElement === document.body) button.focus()
    })
    await load()
  }

  async function start(origin: string, options: StartOptions = {}, accessText?: string) {
    const { reconnect, maximum, resume } = options
    // A host-served form always asks, even on a device with a saved name and an empty list.
    const manual = hosted || options.manual
    if (page?.updating) return
    lastOrigin = origin
    const seatId = reconnect?.seatId ?? resume?.seatId
    // A restart of a join that has no picture yet goes on in its list, with its times.
    const goesOn = Boolean(resume) && steps.afterJoin
    if (recovery && reconnect) {
      recovery.cancelRetry()
      clearAttempt()
    } else {
      reset(goesOn)
      if (joins(options)) enterFullScreen()
    }
    if (accessText !== undefined) accessWait = { options, text: accessText }
    target = reconnect ?? resume
    page?.update()
    const attempt = new AbortController()
    pending = attempt
    // Under a list the form's line stays empty.
    status.textContent = goesOn ? '' : accessText ?? (reconnect ? t('session.reconnecting') : t('hosts.checking'))
    // A return and a wait for access keep their quiet texts. A join that follows the
    // offer by itself asks for no list of players.
    if (!goesOn && !recovery && accessText === undefined) {
      steps.connecting(origin, !joins(options))
    }
    try {
      const installed = supportsMovement ? ['stream', 'profile', 'movement', 'dragContinuity', 'streamIdentity'] : ['stream']
      installed.push('hostShaders', 'players', 'aspect')
      if (supportsSound) installed.push('audio')
      if (supportsPrediction) installed.push('prediction')
      const tier = maximum ?? preferredLayer()
      // Both kinds of retry stay with the host that answered the original check.
      const request = offers.request(attempt.signal, installed, tier, Boolean(recovery || accessWait))
      const result = await check(origin, {
        ...request,
        // What the check learns belongs to this attempt alone.
        named: address => { if (!attempt.signal.aborted) steps.named(address) },
        permission: text => { if (!attempt.signal.aborted) steps.permission(text) },
        failed: () => { if (!attempt.signal.aborted) endSteps() },
      })
      if (attempt.signal.aborted) return
      if (!result) {
        endSteps()
        pending = undefined
        tryAgain(origin, options)
        return
      }
      const { core, session, host, offer } = result
      lastOrigin = host.origin
      // A missing seat without a host refusal can clear on the next offer.
      if (!offer.ok && !offer.text && (recovery || accessWait)) {
        pending = undefined
        settings.otherPage = host.otherPage
        tryAgain(origin, options)
        return
      }
      accessWait = undefined
      if (!offer.ok) {
        pending = undefined
        refused(host, offer.code, refusalText(offer.code, offer.text ?? t('join.seat_choice')), options)
        return
      }
      settings.otherPage = host.otherPage
      settings.secureWays = host.secureWays
      recovery?.connecting()
      let selected: Layer = offer.selected
      const connection = play(core, session, host, offer.viewGeneration, offer.settingsAnchor,
        (progress, stage) => {
          if (recovery) recovery.answered(progress)
          else if (progress !== undefined) {
            if (steps.active) steps.progress(progress, stage)
            else status.textContent = progress
          } else if (stage === 'picture') steps.stream()
        },
        () => {
          steps.end()
          settings.close()
          entry.hidden = true
          if (history.state?.playerSelection) history.back()
          finishRecovery()
          page?.update()
        },
        (reason, message, next, code) => {
          if (attempt.signal.aborted) return
          const choice = connection.target ?? target
          if (next) {
            recover(host.origin, next, selected, reason === 'presentation')
            return
          }
          if (reason === 'no-webgl2' || reason === 'picture-timeout' || (code === 'picture-unsupported' && host.otherPage)) {
            refused(host, 'picture-unsupported', message, recovery ? options : { resume: choice })
            return
          }
          if (reason === 'denied') {
            if (code === 'place-taken' && connection.joinedById && choice && !choice.seatId) {
              retryByName(host.origin, choice, selected)
            } else if (code === 'name-unknown' || code === 'place-taken') {
              selection(host.origin, choice?.seatId ? seatUnavailable : '')
            } else if (choice?.seatId) {
              selection(host.origin, message)
            } else {
              const resume = code === 'access-off' ? target : choice
              refused(host, code, message, recovery ? options : { resume })
            }
            return
          }
          if (reason === 'disconnected' && message && choice?.seatId) {
            selection(host.origin, message)
            return
          }
          const lost = reason === 'disconnected'
          const reached = connection.opened || losses > 0
          const giveUp = lost && losses > 0 && (connection.late || losses >= 5)
          if (lost && (losses || (!recovery && connection.dropped && !message))) losses++
          if (recovery && !giveUp && (reason === 'disconnected' || reason === 'presentation')) {
            tryAgain(host.origin, { reconnect: choice, maximum: selected })
            return
          }
          if (!giveUp && lost && !message && connection.dropped && choice) {
            recover(host.origin, choice, selected, false, true)
            return
          }
          if (reason === 'left') return leave()
          reset()
          forgetResources()
          if (message) status.textContent = message
          else if (!hosted && !host.secure && !reached && reason === 'disconnected') status.textContent = localConnectionHelp
          else status.textContent = t('session.ended')
        }, choice => { if (!attempt.signal.aborted) recover(host.origin, choice, selected) },
        layer => {
          if (attempt.signal.aborted) return
          selected = layer
        }, offer.streamIdentity, offer.aspect, offer.audio, recovery?.holdsPicture,
        resourcesOf(host.origin))
      current = connection
      status.textContent = ''
      steps.offered()
      begin = async choice => {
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
              status.textContent = t('join.extra')
            }
          }
        }
        if (attempt.signal.aborted) {
          profile?.dispose()
          return
        }
        if (!profile && seatId) {
          selection(host.origin, seatUnavailable)
          return
        }
        if (offer.selected !== 'C' && !profile) {
          connection.fallback()
          status.textContent = t('join.view')
        }
        // Without an answer to wait for, the join goes out in the press.
        const landscape = answered()
        if (landscape) await landscape
        if (attempt.signal.aborted) {
          profile?.dispose()
          return
        }
        connection.join(choice.name, profile, seatId, offer.players ? choice.playerId : undefined)
      }
      warning.hidden = host.secure
      settings.unencrypted = !host.secure
      submitAs(t('join.submit'), true)
      showSelection()
      if (options.notice) showNotice(options.notice)
      if (reconnect) join(reconnect.name)
      else if (resume) join(resume.name)
      else if (joins(options)) join()
      else {
        selectionWays.value = host.secureWays
        rememberSelection()
        if (offer.players) await selectPlayer(core, host, !manual)
        else {
          steps.end()
          if (!settings.shown) player.focus()
        }
      }
      if (!attempt.signal.aborted) revealFocus()
    } catch (error) {
      if (!attempt.signal.aborted) {
        endSteps()
        pending = undefined
        if (recovery || accessWait) tryAgain(origin, options)
        else status.textContent = error instanceof Error ? error.message : t('hosts.check_failed')
      }
    }
  }

  function pick(name?: string, playerId?: string) {
    unlockSound()
    join(name, playerId)
  }

  function join(name = player.value.trim(), playerId?: string) {
    if (page?.updating) return
    if (!validName(name)) {
      status.textContent = t('join.enter_name')
      player.focus()
      return
    }
    const pickedRow = document.activeElement?.closest('#players')
    stopPicking()
    if (!target) {
      target = { name, playerId }
      preferences.name = name
    }
    player.readOnly = true
    cancel.hidden = true
    joining = true
    page?.update()
    submitAs(t('common.cancel'))
    status.textContent = ''
    if (pickedRow) button.focus()
    // A return keeps its quiet cover over the last picture.
    if (!recovery) {
      enterLandscape()
      steps.joining(target.name)
    }
    void begin?.(target)
  }

  // Keep the whole tap target in view across text and viewport size changes.
  function revealFocus() {
    const target = document.activeElement
    if (!(target instanceof HTMLElement) || !form.contains(target) || !target.matches(':focus-visible, .pad-focus :focus')) return
    // The checkbox shows its focus on the whole line.
    const marked = target.closest<HTMLElement>('.automatic') ?? target
    marked.scrollIntoView({ block: 'nearest' })
    if (marked !== target) target.scrollIntoView({ block: 'nearest' })
  }
  form.addEventListener('focusin', revealFocus)
  window.addEventListener('resize', revealFocus)
  // A new text size moves the page without a window resize. The heading grows with it.
  if (title) new ResizeObserver(revealFocus).observe(title)

  form.onsubmit = event => {
    event.preventDefault()
    if (page?.updating) return
    // Enter in the empty name field starts nothing, however the form was submitted.
    if (button.hidden || button.disabled) return
    if (retry) retry()
    else if (joining) cancelSelection()
    else if (current) pick()
    else {
      const origin = page?.origin() ?? lastOrigin
      if (origin !== undefined) void start(origin)
    }
  }

  window.addEventListener('pagehide', () => {
    settings.close()
    reset()
    forgetResources()
    offers.free()
  })

  return {
    start, reset, showIdentity, openSettings: settings.open,
    get checking() { return Boolean(pending && (!current || picker)) },
    get joining() { return joining },
    get reconnecting() { return Boolean(recovery) },
  }
}

export type Join = ReturnType<typeof createJoin>
