import { MessageChannel } from 'node:worker_threads'
import { afterEach, beforeEach, expect, it, vi, type Mock } from 'vitest'
import { appUpdates } from '../src/address/app-update'

class Worker extends EventTarget {
  state: ServiceWorkerState = 'installed'
  reply = 'accepted'
  postMessage = vi.fn((_: unknown, [port]: MessagePort[]) => {
    port.postMessage(this.reply)
    port.close()
  })

  change(state: ServiceWorkerState) {
    this.state = state
    this.dispatchEvent(new Event('statechange'))
  }
}

class Registration extends EventTarget {
  active: Worker | null = new Worker()
  waiting: Worker | null = null
  installing: Worker | null = null
}

let registration: Registration
let register: ReturnType<typeof vi.fn>
let reload: ReturnType<typeof vi.fn>
let setUpdating: Mock<(updating: boolean) => void>
let button: HTMLButtonElement
let message: HTMLElement
let hosts: boolean

beforeEach(() => {
  registration = new Registration()
  register = vi.fn(async () => registration)
  reload = vi.fn()
  setUpdating = vi.fn<(updating: boolean) => void>()
  hosts = true
  button = document.createElement('button')
  button.hidden = true
  message = document.createElement('p')
  message.hidden = true
  vi.stubGlobal('navigator', {
    serviceWorker: Object.assign(new EventTarget(), { register, getRegistration: async () => registration }),
  })
  vi.stubGlobal('location', { reload })
  vi.stubGlobal('MessageChannel', MessageChannel)
})

afterEach(() => vi.unstubAllGlobals())

it('offers a waiting update only on the hosts screen, after the first install', async () => {
  const first = new Worker()
  registration.active = null
  registration.waiting = first
  const observe = vi.spyOn(registration, 'addEventListener')
  const refresh = appUpdates(button, message, () => hosts, setUpdating)
  await vi.waitFor(() => expect(register).toHaveBeenCalledExactlyOnceWith('/sw.js', { scope: '/', updateViaCache: 'none' }))
  await vi.waitFor(() => expect(observe).toHaveBeenCalledWith('updatefound', expect.any(Function)))
  expect(button.hidden).toBe(true)
  registration.active = first
  registration.waiting = null
  first.change('activated')
  expect(button.hidden).toBe(true)

  const update = new Worker()
  registration.installing = update
  registration.dispatchEvent(new Event('updatefound'))
  registration.installing = null
  registration.waiting = update
  update.change('installed')
  expect(button.hidden).toBe(false)
  hosts = false
  refresh()
  expect(button.hidden).toBe(true)
  button.click()
  expect(update.postMessage).not.toHaveBeenCalled()
  hosts = true
  refresh()
  expect(button.hidden).toBe(false)
  expect(reload).not.toHaveBeenCalled()
})

it('asks the player to close other windows and permits retry', async () => {
  const update = new Worker()
  update.reply = 'other-windows'
  registration.waiting = update
  appUpdates(button, message, () => hosts, setUpdating)
  await vi.waitFor(() => expect(button.hidden).toBe(false))
  button.click()
  expect(button.disabled).toBe(true)
  expect(update.postMessage).toHaveBeenCalledExactlyOnceWith({ type: 'activate-update' }, [expect.anything()])
  await vi.waitFor(() => expect(message.textContent).toMatch(/Close the other Couch Client windows/))
  expect(setUpdating.mock.calls).toEqual([[true], [false]])
  expect(button.disabled).toBe(false)
  expect(reload).not.toHaveBeenCalled()

  update.reply = 'accepted'
  button.click()
  expect(reload).not.toHaveBeenCalled()
  update.change('activated')
  await vi.waitFor(() => expect(reload).toHaveBeenCalledOnce())
  expect(setUpdating.mock.calls).toEqual([[true], [false], [true]])
})

it('keeps the old page usable when a waiting worker becomes redundant', async () => {
  const update = new Worker()
  registration.waiting = update
  appUpdates(button, message, () => hosts, setUpdating)
  await vi.waitFor(() => expect(button.hidden).toBe(false))
  button.click()
  registration.waiting = null
  update.change('redundant')
  await vi.waitFor(() => expect(message.textContent).toBe('Could not update. Try again.'))
  expect(setUpdating.mock.calls).toEqual([[true], [false]])
  expect(button.hidden).toBe(true)
  expect(reload).not.toHaveBeenCalled()
})

it('shows an already downloaded update when registration cannot reach the site', async () => {
  registration.waiting = new Worker()
  register.mockRejectedValueOnce(new Error('offline'))
  appUpdates(button, message, () => hosts, setUpdating)
  await vi.waitFor(() => expect(button.hidden).toBe(false))
  expect(reload).not.toHaveBeenCalled()
})
