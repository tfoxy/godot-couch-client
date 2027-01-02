function standardPad() {
  try {
    return navigator.getGamepads?.().find(pad => pad?.mapping === 'standard')
  } catch {
    // The embedding document may disable gamepads.
    return undefined
  }
}

const buttons = ['faceSouth', 'faceEast', 'faceWest', 'faceNorth', 'leftBumper', 'rightBumper',
  'leftTrigger', 'rightTrigger', 'select', 'start', 'stickPress', 'rightStickPress', 'dpadUp', 'dpadDown', 'dpadLeft', 'dpadRight']
const axes = [
  ['stickLeft', 'stickRight'], ['stickUp', 'stickDown'],
  ['rightStickLeft', 'rightStickRight'], ['rightStickUp', 'rightStickDown'],
]
const l3 = 10, r3 = 11

// One sample drives the menus and the active picture. A second frame callback
// could send the second stick press before the menu had seen the chord.
type GameInput = (input: string, pressed: boolean) => void
let game: GameInput | undefined
export function listenToGamepad(input: GameInput) {
  game = input
  return () => { if (game === input) game = undefined }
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
    root.querySelector<HTMLButtonElement>('.scan-cancel, .steps-cancel, .install-dialog[open] .install-close, .cancel-selection:not([hidden]), .panel-close, .panel-resume, .confirm-actions button')?.click()
  } else if (button === 4 || button === 5) {
    const tabs = [...root.querySelectorAll<HTMLElement>('[role=tab]')]
    const tab = next(tabs, tabs.find(item => item.ariaSelected === 'true'))
    tab?.focus()
    tab?.click()
  } else if (button === 0) {
    active?.click()
  } else if ((button === 12 || button === 13) && root.matches('.install-dialog[open]')) {
    root.scrollBy(0, (previous ? -1 : 1) * Math.round(root.clientHeight / 2))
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

/** Only a connected pad needs frames. */
export function menuGamepad(entry: HTMLElement) {
  let frame = 0
  const held = new Set<string>()
  // A menu or background press must be released before it counts in the picture.
  const consumed = new Set<string>()

  function press(input: string, pad?: Gamepad | null, index?: number) {
    held.add(input)
    if (!document.hasFocus()) {
      consumed.add(input)
      return
    }
    const dialog = document.querySelector<HTMLElement>('dialog[open]')
    const panel = document.querySelector<HTMLElement>('#settings-panel')
    const menu = dialog ?? panel ?? (entry.hidden ? null : entry)
    const other = index === l3 ? r3 : index === r3 ? l3 : undefined
    // The other button must have been seen already and still be down.
    // For simultaneous presses button order decides which reaches the game.
    if (entry.hidden && !dialog && other !== undefined && held.has(buttons[other]) && pad?.buttons[other]?.pressed) {
      consumed.add(input)
      consumed.add(buttons[other])
      document.body.classList.add('pad-focus')
      // Opening settings releases the first press with the rest of the input.
      document.querySelector<HTMLButtonElement>(panel ? '.panel-resume' : '.settings-button')?.click()
    } else if (menu) {
      consumed.add(input)
      if (index !== undefined) {
        document.body.classList.add('pad-focus')
        navigate(menu, index)
      }
    }
  }

  function update(input: string, down: boolean, pad?: Gamepad | null, index?: number) {
    if (!down) {
      if (!held.delete(input)) return
      consumed.delete(input)
    } else if (!held.has(input)) press(input, pad, index)
    game?.(input, down && !consumed.has(input))
  }

  function sample() {
    const pad = standardPad()
    frame = pad ? requestAnimationFrame(sample) : 0
    for (const [index, input] of buttons.entries())
      update(input, !!pad?.buttons[index]?.pressed, pad, index)
    for (const [index, [negative, positive]] of axes.entries()) {
      const value = pad?.axes?.[index] ?? 0
      // Release the opposite direction first, even across a single-frame jump.
      const next = value < 0 ? negative : positive
      update(value < 0 ? positive : negative, false)
      update(next, held.has(next) ? Math.abs(value) > 0.35 : Math.abs(value) >= 0.55)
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
