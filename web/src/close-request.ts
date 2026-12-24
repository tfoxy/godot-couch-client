import { onBeforeUnmount, onMounted } from 'vue'

// Not in TypeScript's DOM types, and absent from some browsers.
interface CloseWatcher extends EventTarget { destroy(): void }
declare global {
  interface Window { CloseWatcher?: new () => CloseWatcher }
}

/**
 * Calls `close` when the browser asks for the component to close, as Android's
 * Back does. A browser without close watchers never asks. No history entry is
 * involved, so once the component is gone Back does what it did before.
 */
export function onCloseRequest(close: () => void) {
  let watcher: CloseWatcher | undefined
  function watch() {
    if (!window.CloseWatcher) return
    watcher = new window.CloseWatcher()
    // A watcher is spent by its request. A component that stays open needs
    // another, made first so that a dialog `close` opens is asked before it.
    watcher.addEventListener('close', () => {
      watch()
      close()
    })
  }
  onMounted(watch)
  onBeforeUnmount(() => watcher?.destroy())
}
