type Activation = 'activated' | 'other-windows' | 'failed'

function activate(worker: ServiceWorker): Promise<Activation> {
  return new Promise(resolve => {
    const channel = new MessageChannel()
    let accepted = false
    const timeout = window.setTimeout(() => finish('failed'), 15_000)

    function finish(result: Activation) {
      window.clearTimeout(timeout)
      worker.removeEventListener('statechange', changed)
      channel.port1.close()
      resolve(result)
    }

    function changed() {
      if (worker.state === 'redundant') finish('failed')
      else if (accepted && worker.state === 'activated') finish('activated')
    }

    channel.port1.onmessage = event => {
      if (event.data === 'accepted') {
        accepted = true
        window.clearTimeout(timeout)
        changed()
      } else finish(event.data === 'other-windows' ? 'other-windows' : 'failed')
    }
    worker.addEventListener('statechange', changed)
    try {
      worker.postMessage({ type: 'activate-update' }, [channel.port2])
    } catch {
      finish('failed')
    }
  })
}

export function appUpdates(button: HTMLButtonElement, message: HTMLElement,
  onHostsScreen: () => boolean, setUpdating: (updating: boolean) => void) {
  let registration: ServiceWorkerRegistration | undefined
  let updating = false

  function refresh() {
    const visible = onHostsScreen()
    button.hidden = !visible || !(updating || (registration?.active && registration.waiting))
    button.disabled = updating
    message.hidden = !visible || !message.textContent
  }

  function watch(worker: ServiceWorker | null) {
    worker?.addEventListener('statechange', refresh)
  }

  button.onclick = async () => {
    const worker = registration?.waiting
    if (!worker || updating || !onHostsScreen()) return
    updating = true
    setUpdating(true)
    message.textContent = 'Updating…'
    refresh()
    try {
      const result = await activate(worker)
      if (result === 'activated' && onHostsScreen()) {
        location.reload()
        return
      }
      message.textContent = result === 'other-windows'
        ? 'Close the other Couch Client windows and try again.'
        : 'Could not update. Try again.'
    } catch {
      message.textContent = 'Could not update. Try again.'
    }
    updating = false
    setUpdating(false)
    refresh()
  }

  async function register() {
    try {
      const serviceWorker = navigator.serviceWorker
      const registered = await serviceWorker.register('/sw.js', { scope: '/', updateViaCache: 'none' })
        .catch(() => serviceWorker.getRegistration('/'))
      if (!registered) return
      registration = registered
      registered.addEventListener('updatefound', () => watch(registered.installing))
      watch(registered.installing)
      watch(registered.waiting)
      serviceWorker.addEventListener('controllerchange', refresh)
      refresh()
    } catch {
      // The site can still be used where service workers are unavailable.
    }
  }

  void register()
  return refresh
}
