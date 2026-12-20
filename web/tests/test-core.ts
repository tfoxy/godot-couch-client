import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { loadCore } from '../core'

export const core = await loadCore(readFileSync(join(import.meta.dirname, '../core/pkg/couch_client_core_wasm_bg.wasm')))
export { live_sessions } from '../core/pkg/couch_client_core_wasm.js'
