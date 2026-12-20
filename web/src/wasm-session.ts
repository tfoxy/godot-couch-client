import type { Core, CoreSession } from '../core'

// JSON boundary shared by the web adapter's settings and metrics calls.
// Keep the raw session private to the shell, outside the pack API.
export class WasmSession {
  private readonly handle: CoreSession

  constructor(private readonly core: Core) {
    this.handle = core.createSession()
  }

  call<T extends object>(method: string, input: unknown): T | { error: string } {
    const target = method === 'resolve' || method === 'validate_settings' || method === 'validate_presets'
      ? this.core : this.handle
    return JSON.parse(target.call(method, JSON.stringify(input)))
  }

  require<T extends object>(method: string, input: unknown): T {
    const result = this.call<T>(method, input)
    if ('error' in result) throw new Error(`${method}: ${result.error}`)
    return result
  }

  free(): void { this.handle.free() }
}
