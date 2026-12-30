import { describe, expect, it, vi } from 'vitest'
import { ScanDecoder } from '../src/address/scan-decoder'

class FakeWorker {
  static made: FakeWorker[] = []
  onmessage?: (event: { data: unknown }) => void
  onerror?: (event: { preventDefault(): void }) => void
  onmessageerror?: unknown
  posted: unknown[] = []
  terminated = false
  postMessage(message: unknown) { this.posted.push(message) }
  terminate() { this.terminated = true }
  say(data: unknown) { this.onmessage?.({ data }) }
}

function setup() {
  FakeWorker.made = []
  const read = vi.fn()
  const broken = vi.fn()
  const decoder = new ScanDecoder(read, broken, () => {
    const worker = new FakeWorker()
    FakeWorker.made.push(worker)
    return worker as unknown as Worker
  })
  const worker = () => FakeWorker.made.at(-1)!
  const frame = () => ({ data: new Uint8ClampedArray(16), width: 2, height: 2 }) as ImageData
  return { decoder, read, broken, worker, frame }
}

describe('the scan decoder', () => {
  it('takes one frame at a time, and none before the module has loaded', () => {
    const { decoder, read, worker, frame } = setup()
    decoder.submit(frame())
    expect(worker().posted).toHaveLength(0)
    worker().say({ type: 'ready' })
    decoder.submit(frame())
    decoder.submit(frame())
    expect(worker().posted).toHaveLength(1)
    worker().say({ type: 'read', text: null })
    expect(read).not.toHaveBeenCalled()
    decoder.submit(frame())
    worker().say({ type: 'read', text: 'a code' })
    expect(worker().posted).toHaveLength(2)
    expect(read).toHaveBeenCalledWith('a code')
  })

  it('replaces a worker whose decoder trapped, and reads with the new one', () => {
    const { decoder, read, broken, worker, frame } = setup()
    const first = worker()
    first.say({ type: 'ready' })
    decoder.submit(frame())
    first.say({ type: 'failed' })
    expect(first.terminated).toBe(true)
    expect(FakeWorker.made).toHaveLength(2)
    // Nothing from the trapped worker counts any more.
    first.say({ type: 'read', text: 'late' })
    worker().say({ type: 'ready' })
    decoder.submit(frame())
    worker().say({ type: 'read', text: 'a code' })
    expect(read.mock.calls).toEqual([['a code']])
    expect(broken).not.toHaveBeenCalled()
  })

  it('gives up on a worker that never gets to read', () => {
    const { broken, worker } = setup()
    for (let i = 0; i < 4; i++) worker().onerror!({ preventDefault() {} })
    expect(FakeWorker.made).toHaveLength(4)
    expect(FakeWorker.made.every(made => made.terminated)).toBe(true)
    expect(broken).toHaveBeenCalledOnce()
  })

  it('terminates its worker on close and ignores what it still says', () => {
    const { decoder, read, worker } = setup()
    worker().say({ type: 'ready' })
    decoder.close()
    worker().say({ type: 'read', text: 'late' })
    expect(worker().terminated).toBe(true)
    expect(decoder.idle).toBe(false)
    expect(read).not.toHaveBeenCalled()
  })
})
