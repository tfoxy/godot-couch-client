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

self.onmessage = async ({ data }: MessageEvent<ArrayBuffer | ArrayBuffer[]>) => {
  try {
    if (!guest) {
      if (!(data instanceof ArrayBuffer)) throw new Error()
      const bytes = new Uint8Array(data)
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

    if (!Array.isArray(data) || !data.length || data.length > 8) throw new Error()
    const memory = new Uint8Array(guest.memory.buffer)
    const outputs: string[] = []
    for (const buffer of data) {
      if (!(buffer instanceof ArrayBuffer) || buffer.byteLength > 32768) throw new Error()
      memory.set(new Uint8Array(buffer), 0)
      const size = guest.step(buffer.byteLength)
      if (size < 0 || size > 8192) throw new Error()
      outputs.push(hex(memory.subarray(32768, 32768 + size)))
    }
    self.postMessage({ type: 'output', outputs, completed: performance.timeOrigin + performance.now() })
  } catch {
    self.postMessage({ type: 'failed' })
  }
}
