export function standardPad() {
  try {
    return navigator.getGamepads?.().find(pad => pad?.mapping === 'standard')
  } catch {
    // The embedding document may disable gamepads.
    return undefined
  }
}

// A press that closed a menu or joined the host must be released before it
// counts as input in the picture.
const consumed = new Set<number>()
export function gameButton(index: number, down: boolean) {
  if (!down) consumed.delete(index)
  return down && !consumed.has(index)
}

function navigate(root: HTMLElement, button: number) {
  const active = document.activeElement instanceof HTMLElement && root.contains(document.activeElement)
    ? document.activeElement : undefined
  const previous = button === 4 || button === 12 || button === 14
  const next = (items: HTMLElement[], from = active) => {
    const at = from ? items.indexOf(from) : -1
    if (at < 0) return previous ? items.at(-1) : items[0]
    return items[(at + (previous ? -1 : 1) + items.length) % items.length]
  }
  if (button === 1) {
    root.querySelector<HTMLButtonElement>('.scan-cancel, .cancel-selection:not([hidden]), [aria-label="Close settings"], .panel-resume, .confirm-actions button')?.click()
  } else if (button === 4 || button === 5) {
    const tabs = [...root.querySelectorAll<HTMLElement>('[role=tab]')]
    const tab = next(tabs, tabs.find(item => item.ariaSelected === 'true'))
    tab?.focus()
    tab?.click()
  } else if (button === 0) {
    active?.click()
  } else if (button >= 12 && button <= 15) {
    if (button >= 14 && active) {
      if (active.matches('[type=checkbox], [role=switch]')) {
        const on = active instanceof HTMLInputElement ? active.checked : active.ariaChecked === 'true'
        if (on === previous) active.click()
        return
      }
      if (active.matches('[type=range]')) {
        active.dispatchEvent(new KeyboardEvent('keydown', { key: previous ? 'ArrowLeft' : 'ArrowRight' }))
        return
      }
    }
    const controls = [...root.querySelectorAll<HTMLElement>('button, input, select, [tabindex="0"]')]
      .filter(item => item.tabIndex >= 0 && !item.matches(':disabled, [aria-disabled=true]') && item.getClientRects().length)
    next(controls)?.focus()
  }
}

/** Only a connected pad needs frames. During play the right stick button
 * (unused by the stream) opens settings. All other controls stay with the game. */
export function menuGamepad(entry: HTMLElement) {
  let frame = 0
  const held = new Set<number>()
  function sample() {
    frame = 0
    const pad = standardPad()
    if (!pad) {
      held.clear()
      consumed.clear()
      return
    }
    frame = requestAnimationFrame(sample)
    for (const [index, button] of pad.buttons.entries()) {
      if (!button.pressed) {
        held.delete(index)
        consumed.delete(index)
        continue
      }
      if (held.has(index)) continue
      held.add(index)
      if (!document.hasFocus()) continue
      const menu = document.querySelector<HTMLElement>('dialog[open]') ??
        document.querySelector<HTMLElement>('#settings-panel') ?? (entry.hidden ? null : entry)
      if (menu) {
        consumed.add(index)
        document.body.classList.add('pad-focus')
        navigate(menu, index)
      } else if (index === 11) {
        document.body.classList.add('pad-focus')
        document.querySelector<HTMLButtonElement>('.settings-button')?.click()
      }
    }
  }
  function start() {
    if (!frame && typeof navigator.getGamepads === 'function') frame = requestAnimationFrame(sample)
  }
  window.addEventListener('gamepadconnected', start)
  window.addEventListener('pageshow', start)
  window.addEventListener('pagehide', () => {
    cancelAnimationFrame(frame)
    frame = 0
  })
  window.addEventListener('pointerdown', () => document.body.classList.remove('pad-focus'), true)
  start()
}
