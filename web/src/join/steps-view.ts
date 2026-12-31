import { keepWords, numberText, t } from '../i18n'
import { JoinSteps, type Stage, type Step, type StepId } from './steps'

const names: Record<StepId, string> = {
  reach: t('join.step_reach'), players: t('join.step_players'), seat: t('join.step_seat'),
  starting: t('join.step_start'), joining: t('join.step_lobby'), picture: t('join.step_picture'),
}

function element<K extends keyof HTMLElementTagNameMap>(tag: K, className: string) {
  const node = document.createElement(tag)
  node.className = className
  return node
}

/**
 * The list of join steps, over the form for as long as it runs. The form keeps its own
 * state underneath, so an end of the list shows it as it is then. Its Cancel is its own,
 * at the bottom, where a list that grows or shrinks does not move it.
 */
export function stepsView(form: HTMLFormElement, cancel: () => void, settingsShown: () => boolean, closeSettings: () => void) {
  const header = form.querySelector('header')!
  const status = form.querySelector('output')!
  const title = element('h2', 'steps-title')
  const area = element('div', 'join-steps')
  const list = element('ol', 'steps')
  const note = element('p', 'steps-note')
  note.setAttribute('aria-live', 'polite')
  // A screen reader hears each new step once, and never the seconds.
  const spoken = element('p', 'steps-spoken visually-hidden')
  spoken.setAttribute('aria-live', 'polite')
  area.append(list, note, spoken)
  const stop = element('button', 'steps-cancel')
  stop.type = 'button'
  stop.textContent = t('common.cancel')
  stop.onclick = cancel
  const rows = new Map<StepId, HTMLLIElement>()
  let steps: JoinSteps | undefined
  /** The list that runs is the one after Join. */
  let joined = false
  let timer: ReturnType<typeof setTimeout> | undefined
  let watcher: InstanceType<NonNullable<Window['CloseWatcher']>> | undefined
  let shown = false

  // Android's Back. A watcher is spent by its request.
  function watch() {
    if (!window.CloseWatcher) return
    watcher = new window.CloseWatcher()
    watcher.addEventListener('close', () => {
      if (settingsShown()) closeSettings()
      else return cancel()
      watch()
    })
  }

  function appear() {
    const held = form.contains(document.activeElement)
    shown = true
    status.textContent = ''
    header.prepend(title)
    header.after(area)
    form.append(stop)
    form.classList.add('stepping')
    form.parentElement!.scrollTop = 0
    if (held && !settingsShown()) stop.focus({ preventScroll: true })
    watch()
  }

  function row({ id, state, seconds, label }: Step) {
    let item = rows.get(id)
    if (!item) {
      item = element('li', '')
      const mark = element('span', 'step-mark')
      mark.setAttribute('aria-hidden', 'true')
      item.append(mark, element('span', 'step-name'), element('span', 'step-time'))
      rows.set(id, item)
    }
    item.className = 'step ' + state
    if (state === 'running') item.setAttribute('aria-current', 'step')
    else item.removeAttribute('aria-current')
    const [, name, time] = item.children
    const text = label ?? names[id]
    if (name.textContent !== text) name.textContent = text
    time.textContent = seconds === undefined ? '' : t('join.seconds', { seconds: numberText(seconds) })
    if (state === 'running' && spoken.textContent !== text) spoken.textContent = text
    return item
  }

  function render() {
    clearTimeout(timer)
    if (!steps) return
    if (steps.shown) {
      if (!shown) appear()
      const items = steps.list().map(row)
      for (const item of [...list.children])
        if (!items.includes(item as HTMLLIElement)) item.remove()
      items.forEach((item, index) => {
        if (list.children[index] !== item) list.insertBefore(item, list.children.item(index))
      })
      if (steps.slow && !note.textContent) {
        note.textContent = t('join.slow_page')
        note.scrollIntoView({ block: 'nearest' })
      }
    }
    // Nothing counts on a page nobody sees. Coming back draws the time that has passed.
    if (!document.hidden) timer = setTimeout(render, steps.next)
  }
  document.addEventListener('visibilitychange', render)

  function end() {
    clearTimeout(timer)
    steps = undefined
    if (!shown) return
    shown = false
    watcher?.destroy()
    watcher = undefined
    const held = document.activeElement === stop
    form.classList.remove('stepping')
    title.remove()
    area.remove()
    stop.remove()
    rows.clear()
    list.replaceChildren()
    note.textContent = spoken.textContent = ''
    if (held) form.querySelector<HTMLButtonElement>('#action button')!.focus({ preventScroll: true })
  }

  function begin(next: JoinSteps, heading: string) {
    const held = document.activeElement === stop
    end()
    steps = next
    title.textContent = heading
    render()
    if (held && shown) stop.focus({ preventScroll: true })
  }

  return {
    /** The list is on screen. */
    get shown() { return shown },
    /** A list is running, seen or not yet. */
    get active() { return Boolean(steps) },
    /** The list after Join is running. A restart of that join goes on in it. */
    get afterJoin() { return Boolean(steps) && joined },
    connecting(address: string, players: boolean) {
      joined = false
      begin(JoinSteps.connecting(players), t('hosts.connecting_to', { host: address }))
    },
    /** A list after Join that already runs keeps its times. */
    joining(name: string) {
      if (steps && joined) return
      joined = true
      begin(JoinSteps.joining(), t('join.joining_as', { name: keepWords(name) }))
    },
    /** Another address of the host won. */
    named(address: string) {
      if (steps && !joined) title.textContent = t('hosts.connecting_to', { host: address })
    },
    permission(text?: string) { steps?.permission(text); render() },
    /** The offer ends a row before the form alone. A restart's offer leaves the text of a
     * join's first row. */
    offered() {
      if (!joined) steps?.offered()
      render()
    },
    progress(text: string, stage?: Stage) { steps?.progress(text, stage); render() },
    stream() { steps?.stream(); render() },
    end,
  }
}
