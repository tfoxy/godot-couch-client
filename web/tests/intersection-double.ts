import { vi } from 'vitest'

// Happy DOM has no layout engine. Deliver intersection changes as a browser would.
export class IntersectionDouble {
  static instances = new Set<IntersectionDouble>()
  private readonly targets = new Set<Element>()

  constructor(private readonly callback: IntersectionObserverCallback) {
    IntersectionDouble.instances.add(this)
  }

  observe(target: Element) { this.targets.add(target) }
  unobserve(target: Element) { this.targets.delete(target) }
  disconnect() {
    this.targets.clear()
    IntersectionDouble.instances.delete(this)
  }

  static show(target: Element, visible: boolean) {
    for (const observer of this.instances) {
      if (!observer.targets.has(target)) continue
      const rect = new DOMRectReadOnly(0, 0, visible ? 100 : 0, visible ? 100 : 0)
      const entry: IntersectionObserverEntry = {
        target, isIntersecting: visible, intersectionRatio: visible ? 1 : 0,
        boundingClientRect: rect, intersectionRect: rect, rootBounds: rect, time: 0,
      }
      observer.callback([entry], observer as unknown as IntersectionObserver)
    }
  }

  static install() { vi.stubGlobal('IntersectionObserver', IntersectionDouble) }
}
