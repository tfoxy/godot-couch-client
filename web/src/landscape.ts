import { preferences, validName } from './join/preferences'

/**
 * Full screen and landscape on a phone, from the press that joins until the game is left.
 *
 * A browser grants full screen only shortly after a press, and a landscape lock only in full screen.
 * So the press asks for full screen, and the phone turns once the join starts. Without such a lock,
 * as in Safari, nothing is asked for and the button in the game remains.
 */
type Orientation = { lock?: (orientation: 'landscape') => Promise<void>; unlock?: () => void }

/** The longest a join waits for the browser's answers. */
const answerMs = 1500

let want: 'free' | 'full' | 'landscape' = 'free'
/** This module started the full screen, and not the player's own button. */
let ours = false
/** Full screen ended during the join or the game. Only the button brings it back. */
let ended = false
let requesting: Promise<void> | undefined
let turning: Promise<void> | undefined
/** Landscape was asked for and not refused. */
let held = false

const orientation = () => window.screen?.orientation as Orientation | undefined

function supported() {
  return document.fullscreenEnabled && typeof orientation()?.lock === 'function' && matchMedia('(pointer: coarse)').matches
}

/** The next join follows from a choice of host alone, as far as this device can know. */
export const joinsByItself = () => preferences.automatic && validName(preferences.name)

function hold() {
  if (want === 'landscape' && !held && document.fullscreenElement && supported()) turning = turn()
}

async function request() {
  try {
    await document.documentElement.requestFullscreen()
    ours = true
    // The page can hear this before `fullscreenchange`.
    hold()
  } catch {
    // Refused: the game plays in the page as it is.
  } finally {
    requesting = undefined
  }
}

async function turn() {
  held = true
  try {
    await orientation()!.lock!('landscape')
  } catch {
    // Refused: the phone stays as it is held.
    held = false
  }
}

/** The box of a page held in landscape. Its window gets there later: the phone turns, then the
 * system's bars go, and each size on the way would make the host build another picture. */
export function heldShape() {
  if (!held || !document.fullscreenElement) return
  const { width, height } = window.screen
  return { width: Math.max(width, height), height: Math.min(width, height) }
}

function ask() {
  if (!supported() || ended || requesting || document.fullscreenElement) return
  // Without a recent press the browser only refuses, and says so in its log.
  if (navigator.userActivation && !navigator.userActivation.isActive) return
  requesting = request()
}

/** In a press after which the game follows with no other press. */
export function enterFullScreen() {
  if (want === 'free') want = 'full'
  ask()
}

/** The join starts. */
export function enterLandscape() {
  want = 'landscape'
  ask()
  hold()
}

/** Settles once the browser has granted or refused landscape, so the join can tell the host its shape. */
export function answered() {
  if (!requesting && !turning) return
  let timer: ReturnType<typeof setTimeout>
  return Promise.race([
    (async () => { await requesting; await turning })(),
    new Promise<void>(resolve => { timer = setTimeout(resolve, answerMs) }),
  ]).finally(() => clearTimeout(timer))
}

/** No join or game any more. One that starts in the same task goes on in full screen. */
export function leaveLandscape() {
  if (want === 'free') return
  want = 'free'
  queueMicrotask(async () => {
    await requesting
    if (want !== 'free') return
    turning = undefined
    held = false
    ended = false
    orientation()?.unlock?.()
    if (ours && document.fullscreenElement) await document.exitFullscreen().catch(() => {})
  })
}

document.addEventListener('fullscreenchange', () => {
  if (document.fullscreenElement) {
    ended = false
    hold()
    return
  }
  ours = false
  turning = undefined
  held = false
  ended = want !== 'free'
})
