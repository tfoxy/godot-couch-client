import { vi } from 'vitest'

/** The browser's stack of close watchers. Android's Back closes the newest one, or leaves the page. */
export class CloseWatcherDouble extends EventTarget {
  static open: CloseWatcherDouble[] = []

  static install() {
    this.open = []
    vi.stubGlobal('CloseWatcher', this)
  }

  /** Whether the page took the press. */
  static back(): boolean {
    const top = this.open.at(-1)
    if (!top) return false
    top.destroy()
    top.dispatchEvent(new Event('close'))
    return true
  }

  constructor() {
    super()
    CloseWatcherDouble.open.push(this)
  }

  destroy() {
    CloseWatcherDouble.open = CloseWatcherDouble.open.filter(watcher => watcher !== this)
  }
}
