import init, { call, Session, type InitInput } from './pkg/couch_client_core_wasm.js'

export type CoreSession = Session

export interface Core {
  call(method: string, input: string): string
  createSession(): CoreSession
}

let loading: Promise<Core> | undefined

// The browser loads the packaged wasm by default. Node can supply the wasm bytes.
// Concurrent callers share initialization, and a failed load can be retried.
export function loadCore(source?: InitInput): Promise<Core> {
  loading ??= init(source === undefined ? undefined : { module_or_path: source })
    .then(() => ({ call, createSession: () => new Session() }))
    .catch(error => {
      loading = undefined
      throw error
    })
  return loading
}
