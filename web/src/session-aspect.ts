import { heldShape } from './landscape'

// The shell and .game-view both fill the layout viewport, even before the
// canvas exists. A settings sheet only translates the picture. Measuring the
// visual viewport instead would include zoom and the on-screen keyboard.
let width = window.innerWidth
let height = window.innerHeight
let covered: { width: number; height: number } | undefined

function editing() {
  const field = document.activeElement
  return field instanceof HTMLInputElement && field.type === 'text'
}

// The name keyboard may already cover the page when an attempt starts, and
// may still be closing when the form loses focus. Keep the uncovered size
// across attempts until the layout recovers or a lasting resize settles.
function rememberWindow() {
  const w = window.innerWidth
  const h = window.innerHeight
  const shrunk = w === width && h < height && (covered || editing())
  // Rotation can change both dimensions under the keyboard. At the new
  // width, a growing height signals dismissal even if focus stays put.
  const rotated = covered && w !== width && (w === covered.width ? h <= covered.height : editing())
  covered = shrunk || rotated ? { width: w, height: h } : undefined
  if (!covered) {
    width = w
    height = h
  }
}
window.addEventListener('resize', rememberWindow)
document.addEventListener('fullscreenchange', rememberWindow)

function ratio() {
  const box = heldShape() ?? { width, height }
  const value = box.width / box.height
  return value >= 0.25 && value <= 5 ? value : undefined
}

export function pictureShape(send: (aspect: number) => void) {
  let lastWidth: number
  let lastHeight: number
  let streaming = false
  let pending: number | undefined
  let timer: ReturnType<typeof setTimeout> | undefined

  function flush() {
    if (!streaming || pending === undefined) return
    send(pending)
    pending = undefined
  }

  function resized() {
    if (covered && editing()) return
    if (lastWidth === window.innerWidth && lastHeight === window.innerHeight) return
    lastWidth = window.innerWidth
    lastHeight = window.innerHeight
    clearTimeout(timer)
    pending = undefined
    timer = setTimeout(() => {
      if (covered && !editing() && lastWidth === window.innerWidth && lastHeight === window.innerHeight) {
        width = lastWidth
        height = lastHeight
        covered = undefined
      }
      // If another field took focus, its blur must recheck the same shrink.
      lastWidth = width
      lastHeight = height
      pending = ratio()
      flush()
    }, 400)
  }

  // Recheck a height change that outlasts the edit, such as a window resize.
  function finishedEditing(event: FocusEvent) {
    if (event.target instanceof HTMLInputElement && event.target.type === 'text') resized()
  }

  return {
    join() {
      rememberWindow()
      lastWidth = width
      lastHeight = height
      resized()
      window.addEventListener('resize', resized)
      document.addEventListener('fullscreenchange', resized)
      document.addEventListener('focusout', finishedEditing)
      return ratio()
    },
    stream() {
      streaming = true
      // A resize may have settled before the host supplied the stream.
      flush()
    },
    stop() {
      clearTimeout(timer)
      window.removeEventListener('resize', resized)
      document.removeEventListener('fullscreenchange', resized)
      document.removeEventListener('focusout', finishedEditing)
    },
  }
}
