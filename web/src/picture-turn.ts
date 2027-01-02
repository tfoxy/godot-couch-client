import { ref } from 'vue'

// The picture and its layers use the uncovered layout viewport. The keyboard
// and zoom must not decide whether the game turns.
export const uncoveredSize = { width: window.innerWidth, height: window.innerHeight }
let covered: { width: number; height: number } | undefined
const touch = matchMedia('(pointer: coarse)')
export const pictureSideways = ref(touch.matches && uncoveredSize.height > uncoveredSize.width)
export const pictureSettled = ref(true)
let timer: ReturnType<typeof setTimeout> | undefined

function updateTurn() {
  pictureSideways.value = touch.matches && uncoveredSize.height > uncoveredSize.width
}

function editing() {
  const field = document.activeElement
  return field instanceof HTMLInputElement && field.type === 'text'
}

function settleWindow(width: number, height: number) {
  uncoveredSize.width = width
  uncoveredSize.height = height
  covered = undefined
  updateTurn()
}

// One quiet period for the keyboard and the aspect sent to the host.
function waitForWindow() {
  clearTimeout(timer)
  pictureSettled.value = false
  const { innerWidth: width, innerHeight: height } = window
  timer = setTimeout(() => {
    if (covered && editing()) return
    if (width !== window.innerWidth || height !== window.innerHeight) return waitForWindow()
    settleWindow(width, height)
    pictureSettled.value = true
  }, 400)
}

// The name keyboard may already cover the page when an attempt starts, and
// may still be closing when the form loses focus. Keep the uncovered size
// across attempts until the layout recovers or a lasting resize settles.
export function rememberWindow() {
  const w = window.innerWidth
  const h = window.innerHeight
  const { width, height } = uncoveredSize
  const previous = covered ?? { width, height }
  const previousTurn = pictureSideways.value
  const shrunk = w === width && h < height && (covered || editing())
  // Rotation can change both dimensions under the keyboard. At the new
  // width, a growing height signals dismissal even if focus stays put.
  const rotated = covered && w !== width && (w === covered.width ? h <= covered.height : editing())
  covered = shrunk || rotated ? { width: w, height: h } : undefined
  if (!covered) settleWindow(w, h)
  else updateTurn()
  if (covered && editing()) {
    clearTimeout(timer)
    pictureSettled.value = false
  } else if (covered || w !== previous.width || h !== previous.height || previousTurn !== pictureSideways.value) {
    waitForWindow()
  }
}

touch.addEventListener('change', rememberWindow)
window.addEventListener('resize', rememberWindow)
document.addEventListener('fullscreenchange', rememberWindow)
document.addEventListener('focusout', event => {
  if (covered && event.target instanceof HTMLInputElement && event.target.type === 'text') waitForWindow()
})
document.addEventListener('focusin', () => {
  if (covered && editing()) clearTimeout(timer)
})
