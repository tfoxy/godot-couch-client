// Only this installed worker compiles and executes the supplied module.
// The guest has no imports and never receives the shell's private bindings.
import init, { call } from '../core/pkg/guest_validator.js'

const digits = Array.from({ length: 256 }, (_, i) => i.toString(16).padStart(2, '0'))

function hex(bytes: Uint8Array) {
  let result = ''
  for (const byte of bytes) result += digits[byte]
  return result
}

let guest: { memory: WebAssembly.Memory; step: (length: number) => number } | undefined
let starting = false

self.onmessage = async ({ data }: MessageEvent<ArrayBuffer>) => {
  try {
    const bytes = new Uint8Array(data)
    if (!guest) {
      if (starting || !bytes.length || bytes.length > 524288) throw new Error()
      starting = true
      await init()
      if (!JSON.parse(call('guest_preflight', JSON.stringify({ module: hex(bytes) }))).ok)
        throw new Error()
      const { instance } = await WebAssembly.instantiate(data, {})
      const { memory, step } = instance.exports
      if (!(memory instanceof WebAssembly.Memory) || typeof step !== 'function') throw new Error()
      guest = { memory, step: step as (length: number) => number }
      self.postMessage({ type: 'ready', completed: performance.timeOrigin + performance.now() })
      return
    }

    if (bytes.length > 32768) throw new Error()
    const memory = new Uint8Array(guest.memory.buffer)
    memory.set(bytes, 0)
    const size = guest.step(bytes.length)
    if (size < 0 || size > 8192) throw new Error()
    const output = hex(memory.subarray(32768, 32768 + size))
    self.postMessage({ type: 'output', output, completed: performance.timeOrigin + performance.now() })
  } catch {
    self.postMessage({ type: 'failed' })
  }
}
