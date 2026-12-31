import { loadCore, type Core, type CoreSession } from '../../core'
import wasmUrl from '../../core/pkg/couch_client_core_wasm_bg.wasm?url'
import { SessionHost } from '../session-host'

export type Layer = 'A' | 'B' | 'C'

export interface OfferRequest {
  signal: AbortSignal
  installed: string[]
  preference: Layer
  reconnect: boolean
  load: () => Promise<Core>
  ask: (core: Core, host: SessionHost, since?: number) => Promise<HostOffer>
  /** Another address of the host answered. */
  named?: (address: string) => void
  /** The browser waits for the player's permission, or no longer does. */
  permission?: (text?: string) => void
  /** The check ends in a message of its own, which needs the form. */
  failed?: () => void
}

interface HostOffer {
  host: SessionHost
  core: Core
  session: CoreSession
  offer: Awaited<ReturnType<SessionHost['start']>>
}

/** Probes can load the same core, but only the chosen host starts the page's session. */
export function offerSession() {
  let session: CoreSession | undefined

  function request(signal: AbortSignal, installed: string[], preference: Layer, reconnect: boolean): OfferRequest {
    const load = () => loadCore(wasmUrl)
    async function ask(core: Core, host: SessionHost, since?: number) {
      signal.throwIfAborted()
      session ??= core.createSession()
      const offer = await host.start(session, signal, installed, preference, since)
      signal.throwIfAborted()
      return { host, core, session, offer }
    }
    return { signal, installed, preference, reconnect, load, ask }
  }

  function free() {
    session?.free()
    session = undefined
  }

  return { request, free }
}

export async function directOffer(origin: string, request: OfferRequest) {
  const host = new SessionHost(origin === location.origin ? SessionHost.page : origin)
  return request.ask(await request.load(), host)
}

export interface HostPage {
  origin(): string
  check(origin: string, request: OfferRequest): Promise<HostOffer | void>
  restoreFocus(): void
  reset(): void
  update(): void
  readonly updating: boolean
}
