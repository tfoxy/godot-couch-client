import { plural, t } from '../i18n'
import type { Core } from '../../core'
import type { Player, PlayerList, SessionHost } from '../session-host'

async function addIcon(host: SessionHost, path: string, row: HTMLButtonElement, signal: AbortSignal) {
  try {
    const blob = await host.playerIcon(path, signal)
    if (!blob || signal.aborted) return
    const image = new Image()
    image.alt = ''
    const url = URL.createObjectURL(blob)
    try {
      image.src = url
      await image.decode()
      if (!signal.aborted) row.prepend(image)
    } finally {
      URL.revokeObjectURL(url)
    }
  } catch {
    // A missing or unreadable icon leaves the name in place.
  }
}

function playerRow(host: SessionHost, pick: (player: Player) => void) {
  const button = document.createElement('button')
  button.type = 'button'
  const name = document.createElement('span')
  name.className = 'player-name'
  const detail = document.createElement('span')
  detail.className = 'player-detail'
  button.append(name, detail)
  let icon: string | undefined
  let loading: AbortController | undefined

  function update(player: Player) {
    button.disabled = !player.joinable
    button.onclick = () => pick(player)
    name.textContent = player.name
    detail.textContent = [
      player.host && t('common.host'),
      player.devices >= 2 && plural('join.devices', player.devices),
      !player.joinable && player.reason,
    ].filter(Boolean).join(' · ')
    if (icon !== player.icon) {
      loading?.abort()
      button.querySelector('img')?.remove()
      icon = player.icon
      if (icon) {
        loading = new AbortController()
        void addIcon(host, icon, button, loading.signal)
      }
    }
  }

  function remove() {
    loading?.abort()
    button.onclick = null
    button.remove()
  }

  return { button, update, remove }
}

/** One picker per negotiated offer. A join or a change of host ends its requests. */
export function playerPicker(core: Core, host: SessionHost, status: HTMLOutputElement,
  pick: (player: Player) => void, show: (list: PlayerList) => void, failed: (text: string) => void) {
  const list = document.createElement('div')
  list.id = 'players'
  list.setAttribute('role', 'group')
  list.setAttribute('aria-label', t('common.players'))
  const title = document.createElement('h2')
  title.id = 'players-title'
  title.textContent = t('common.players')
  title.hidden = true
  status.after(title, list)
  const rows = new Map<string, ReturnType<typeof playerRow>>()
  const entry = status.form!.parentElement!
  const controller = new AbortController()
  let timer: ReturnType<typeof setTimeout> | undefined

  function clear() {
    rows.forEach(row => row.remove())
    rows.clear()
    title.hidden = true
  }

  function visible(row: Element) {
    const box = row.getBoundingClientRect()
    const area = entry.getBoundingClientRect()
    const style = getComputedStyle(entry)
    const top = area.top + (parseFloat(style.scrollPaddingTop) || 0)
    const bottom = area.bottom - (parseFloat(style.scrollPaddingBottom) || 0)
    // A row taller than the available space can only be shown in part.
    return box.top >= top - 1 && box.top + Math.min(box.height, bottom - top) <= bottom + 1
  }

  // Keyboard and gamepad activation both dispatch a click without a pointer.
  // After scrolling away, the first press only shows what would be chosen.
  list.addEventListener('keydown', event => {
    if (event.key === 'Enter' && event.repeat) event.preventDefault()
  })
  list.addEventListener('click', event => {
    const active = document.activeElement
    if (event.detail === 0 && active && active === event.target && !visible(active)) {
      event.stopPropagation()
      active.scrollIntoView({ block: 'start' })
    }
  }, true)

  function render(snapshot: PlayerList) {
    const active = document.activeElement
    const index = [...list.children].findIndex(child => child === active)
    const wasVisible = active && index >= 0 && visible(active)
    const scroll = entry.scrollTop
    const ids = new Set(snapshot.players.map(player => player.id))
    for (const [id, row] of rows) {
      if (ids.has(id)) continue
      row.remove()
      rows.delete(id)
    }
    // Keep the same button for an ID, including when the host reorders the list.
    for (const [i, player] of snapshot.players.entries()) {
      const row = rows.get(player.id) ?? playerRow(host, pick)
      rows.set(player.id, row)
      row.update(player)
      if (list.children[i] !== row.button) list.insertBefore(row.button, list.children.item(i))
    }
    title.hidden = !snapshot.nameEntry || !rows.size
    show(snapshot)
    if (index >= 0 && active instanceof HTMLButtonElement) {
      if (active.isConnected && !active.disabled) {
        if (active !== document.activeElement) active.focus({ preventScroll: true })
        if (wasVisible) active.scrollIntoView({ block: 'nearest' })
        else entry.scrollTop = scroll
      } else {
        const buttons = [...list.querySelectorAll('button')]
        const next = [...buttons.slice(index), ...buttons.slice(0, index).reverse()].find(row => !row.disabled)
        const control = next ?? status.form!.querySelector<HTMLInputElement>('#automatic')
          ?? status.form!.querySelector<HTMLElement>('#identity:not([hidden]) #player')
          ?? status.form!.querySelector<HTMLButtonElement>('.entry-gear')!
        control.focus()
      }
    }
  }

  async function refresh() {
    const { signal } = controller
    let snapshot: PlayerList
    try {
      snapshot = await host.players(core, signal)
    } catch (error) {
      if (signal.aborted) return
      failed(error instanceof Error && !(error instanceof TypeError) ? error.message : t('join.players_failed'))
      clear()
      return
    }
    if (signal.aborted) return
    render(snapshot)
    if (!signal.aborted) timer = setTimeout(refresh, 1000)
  }

  function stop() {
    controller.abort()
    clearTimeout(timer)
    clear()
    title.remove()
    list.remove()
  }

  return { refresh, stop }
}
