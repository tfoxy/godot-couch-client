import { loadCore } from '../core'
import wasmUrl from '../core/pkg/couch_client_core_wasm_bg.wasm?url'
import { SessionHost } from './session-host'
import './style.css'

const form = document.querySelector<HTMLFormElement>('#hosts')!
const address = form.querySelector<HTMLInputElement>('input')!
const status = form.querySelector<HTMLOutputElement>('output')!
let pending: AbortController | undefined

form.onsubmit = async event => {
  event.preventDefault()
  pending?.abort()
  const attempt = new AbortController()
  pending = attempt
  status.textContent = 'Checking host…'
  try {
    const host = new SessionHost(address.value.trim())
    const core = (await loadCore(wasmUrl)).createSession()
    try {
      const offer = await host.start(core, attempt.signal)
      status.textContent = offer.available[0].features.map((f: { label: string }) => f.label).join(' · ')
    } finally {
      core.free()
    }
  } catch (error) {
    if (!attempt.signal.aborted) status.textContent = error instanceof Error && !(error instanceof TypeError)
      ? error.message : 'Cannot reach this host. Check the address or update the host.'
  }
}
window.addEventListener('pagehide', () => pending?.abort())
