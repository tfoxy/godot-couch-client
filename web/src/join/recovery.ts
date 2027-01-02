import { t } from '../i18n'
import { reactive } from 'vue'

/** A normal return after a change of the screen's shape takes less, so it shows no cover. */
export const shapeQuietMs = 4000

/** Keep the picture across offers and sockets. Only unanswered attempts
 * share a deadline. After an answer the control connection owns its limits. */
export function recoveryView(anchor: string, disposePicture: (() => void) | undefined, quiet: number, expired: () => void) {
  const holdsPicture = disposePicture !== undefined
  const overlay = reactive({ anchor, text: '', holdsPicture })
  let progress = ''
  const connecting = () => { overlay.text = progress || t('session.reconnecting') }
  let delay = 500
  let timer: ReturnType<typeof setTimeout> | undefined
  const dim = quiet ? setTimeout(connecting, quiet) : undefined
  if (!quiet) connecting()
  let deadline: ReturnType<typeof setTimeout> | undefined = setTimeout(expired, 30_000)

  function unanswered() {
    if (deadline !== undefined) return
    progress = ''
    if (overlay.text) connecting()
    delay = 500
    deadline = setTimeout(expired, 30_000)
  }

  return {
    overlay,
    /** An old picture stands behind this return. */
    holdsPicture,
    connecting() {
      if (overlay.text) connecting()
    },
    answered(text?: string) {
      clearTimeout(deadline)
      deadline = undefined
      if (text) progress = text
      if (overlay.text) connecting()
    },
    cancelRetry() {
      clearTimeout(timer)
      unanswered()
    },
    retry(again: () => void) {
      unanswered()
      timer = setTimeout(again, delay)
      delay = Math.min(2000, delay * 2)
    },
    waitForAccess(text: string, again: () => void, answered: boolean) {
      clearTimeout(dim)
      progress = ''
      overlay.text = text
      // A refusal is an answer. A failed check still counts against the deadline.
      if (answered) {
        clearTimeout(deadline)
        deadline = setTimeout(expired, 30_000)
      }
      timer = setTimeout(again, 2000)
    },
    stop() {
      clearTimeout(timer)
      clearTimeout(dim)
      clearTimeout(deadline)
      disposePicture?.()
    },
  }
}
