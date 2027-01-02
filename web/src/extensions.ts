/**
 * A fork's own code. Every file in `./extensions` is one module, and this repository has none there.
 * The files are part of the main bundle, because a deployment accepts an exact list of files.
 * A file that throws while it loads stops the client; the calls made here are guarded.
 */
export interface Extension {
  /** Once per page load, after the entry is ready. `entry` is the `#hosts` form. */
  start?(context: { entry: HTMLElement }): void
  /**
   * For each game view, while it is still hidden. The returned function runs when that view goes
   * away. After a reconnect or a new picture shape, the next view is made before the old one goes.
   */
  view?(context: { root: HTMLElement }): (() => void) | void
}

export const extensions = Object.values(
  import.meta.glob<Extension>('./extensions/*.ts', { eager: true, import: 'default' }),
)

function guarded(call: () => void) {
  try { call() } catch (error) { console.error(error) }
}

export function startExtensions(entry: HTMLElement) {
  for (const extension of extensions) guarded(() => extension.start?.({ entry }))
}

/**
 * The extensions' layer for one game view, or nothing when no module draws on views. It lies over
 * the picture, beside the view's own element, which a fallback clears and fills again. It takes no
 * pointer input itself: an element that needs some sets `pointer-events: auto`.
 */
export function extensionView(picture: Element) {
  if (!extensions.some(extension => extension?.view)) return
  const root = document.createElement('div')
  root.className = 'extension-view'
  Object.assign(root.style, { pointerEvents: 'none', visibility: 'hidden' })
  root.inert = true
  picture.after(root)
  const disposers: (() => void)[] = []
  for (const extension of extensions) {
    guarded(() => {
      const dispose = extension.view?.({ root })
      if (typeof dispose === 'function') disposers.push(dispose)
    })
  }
  return {
    place(picture: Element) { picture.after(root) },
    show() {
      root.style.visibility = ''
      root.inert = false
    },
    hold() { root.inert = true },
    dispose() {
      // Each function is taken off the list first, so a second call does nothing.
      for (const dispose of disposers.splice(0)) guarded(dispose)
      root.remove()
    },
  }
}
