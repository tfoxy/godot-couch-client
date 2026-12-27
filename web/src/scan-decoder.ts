import type { ScanFrame, ScanReply } from './scan-worker'

// A worker that fails this often in a row, with no frame read in between, is not replaced again.
const replacements = 3

const scanWorker = () => new Worker(new URL('./scan-worker.ts', import.meta.url), { type: 'module' })

/** One worker that reads one frame at a time, replaced when its decoder fails. */
export class ScanDecoder {
  private worker?: Worker
  private ready = false
  private busy = false
  private failures = 0

  constructor(private read: (text: string) => void, private broken: () => void,
    private create: () => Worker = scanWorker) {
    this.start()
  }

  /** Whether the next frame would be taken. */
  get idle() { return this.ready && !this.busy }

  /** Takes the frame's pixels, which the caller can no longer use. */
  submit({ data, width, height }: ImageData) {
    if (!this.idle) return
    this.busy = true
    const frame: ScanFrame = { pixels: data.buffer, width, height }
    this.worker!.postMessage(frame, [data.buffer])
  }

  close() {
    this.worker?.terminate()
    this.worker = undefined
    this.ready = false
  }

  private start() {
    this.ready = this.busy = false
    let worker: Worker
    try {
      worker = this.create()
    } catch {
      this.broken()
      return
    }
    this.worker = worker
    worker.onmessage = ({ data }: MessageEvent<ScanReply>) => {
      if (this.worker !== worker) return
      if (data.type === 'ready') this.ready = true
      else if (data.type === 'read') {
        this.busy = false
        this.failures = 0
        if (data.text !== null) this.read(data.text)
      } else this.replace()
    }
    // The script itself did not load, or threw outside a frame.
    const lost = (event: Event) => {
      event.preventDefault()
      if (this.worker === worker) this.replace()
    }
    worker.onerror = lost
    worker.onmessageerror = lost
  }

  private replace() {
    this.close()
    if (++this.failures > replacements) this.broken()
    else this.start()
  }
}
