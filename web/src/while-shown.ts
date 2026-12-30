import { onActivated, onBeforeUnmount, onDeactivated, onMounted } from 'vue'

/**
 * Runs `start` when the component appears and `stop` when it goes, also for one
 * that is kept while it is closed. Vue tells a kept component of both its first
 * mount and its activation, and only of what applies to it.
 */
export function whileShown(start: () => void, stop: () => void) {
  let shown = false
  function show() {
    if (shown) return
    shown = true
    start()
  }
  function hide() {
    if (!shown) return
    shown = false
    stop()
  }
  onMounted(show)
  onActivated(show)
  onDeactivated(hide)
  onBeforeUnmount(hide)
}
