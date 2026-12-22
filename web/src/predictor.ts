export interface GuestBinding {
  handle: number
  generation: number
  parent: number
  root: number
  instanceId: string
  visual: string
  itemGeneration: number
  ops: number
}

export interface GuestCurrent {
  viewGeneration: number
  layout: number
  call: number
  sequence: number
  frame: number
  bindings: readonly GuestBinding[]
}

export interface GuestBatch {
  ok: true
  redraw: boolean
  commands: {
    handle: number
    generation: number
    ops: number
    palette: number
    pose: [number, number, number, number, number, number]
  }[]
}

export interface GuestInput {
  input: string
  bindings: readonly GuestBinding[]
}

interface Hooks {
  current(): GuestCurrent | null
  apply(batch: GuestBatch): void
  fallback(reason: string): void
  suspended?(): void
  ready?(): void
}

type Validate = (method: string, input: string) => string
let validator: Promise<Validate> | undefined

function loadValidator() {
  return validator ??= import('../core/pkg/guest_validator.js').then(async module => {
    await module.default()
    return module.call
  }).catch(error => {
    validator = undefined
    throw error
  })
}

// One runner per attempt. The producer keeps the latest unsent picture and all
// ordered evidence until submit succeeds. No snapshots queue in the worker.
export class Predictor {
  private phase: 'new' | 'paused' | 'starting' | 'idle' | 'running' | 'failed' | 'disposed' = 'new'
  private module?: Uint8Array
  private worker?: Worker
  private validate?: Validate
  private started = false
  private pending?: (GuestInput & { replay?: GuestCurrent })[]
  private deadline = 0
  private timer?: number

  constructor(private hooks: Hooks) {}

  get ready() { return this.phase === 'idle' && !document.hidden }
  get failed() { return this.phase === 'failed' }

  startup(bytes: Uint8Array) {
    if (this.phase !== 'new') return
    if (!bytes.length || bytes.length > 524288) return this.fail('invalid_module')
    this.module = new Uint8Array(bytes)
    document.addEventListener('visibilitychange', this.visibility)
    window.addEventListener('pagehide', this.pagehide)
    this.visibility()
  }

  private visibility = () => {
    if (!this.module) return
    if (document.hidden) {
      if (this.phase === 'paused') return
      this.phase = 'paused'
      this.stopWorker()
      this.hooks.suspended?.()
    } else if (this.phase === 'paused' || this.phase === 'new') {
      this.startWorker(this.module)
    }
  }

  private startWorker(bytes: Uint8Array) {
    this.phase = 'starting'
    this.watch(1000)
    try {
      const worker = this.worker = new Worker(new URL('./predictor-worker.ts', import.meta.url), { type: 'module' })
      // A terminated worker or its validator load can finish after a resume.
      worker.onmessage = event => {
        if (this.worker === worker) this.receive(event)
      }
      worker.onerror = worker.onmessageerror = () => {
        if (this.worker === worker) this.workerFailed('predictor_failed')
      }
      const module = bytes.slice()
      worker.postMessage(module.buffer, [module.buffer])
      void loadValidator().then(validate => {
        if (this.worker !== worker) return
        this.validate = validate
        this.startIfReady()
      }).catch(() => {
        if (this.worker === worker) this.workerFailed('startup')
      })
    } catch { this.workerFailed('startup') }
  }

  private startIfReady() {
    if (this.started && this.validate && this.phase === 'starting') this.idle()
  }

  submit(inputs: readonly GuestInput[]): boolean {
    if (!this.ready) return false
    try {
      if (!inputs.length || inputs.length > 8) throw new Error()
      const buffers: ArrayBuffer[] = []
      this.pending = inputs.map(({ input, bindings }, index) => {
        if (input.length > 65536 || bindings.length > 64
          || !JSON.parse(this.validate!('guest_snapshot', JSON.stringify({ input, bindings }))).ok)
          throw new Error()
        const bytes = new Uint8Array(input.length / 2)
        for (let i = 0; i < bytes.length; i++)
          bytes[i] = Number.parseInt(input.slice(2 * i, 2 * i + 2), 16)
        buffers.push(bytes.buffer)
        const saved = bindings.map(row => ({ ...row }))
        if (index === inputs.length - 1) return { input, bindings: saved }
        const header = new DataView(bytes.buffer)
        const replay = {
          viewGeneration: header.getUint32(4, true), layout: header.getUint32(8, true),
          call: header.getUint32(12, true), sequence: header.getUint32(16, true),
          frame: header.getUint32(20, true), bindings: saved,
        }
        return { input, bindings: saved, replay }
      })
      this.phase = 'running'
      this.watch(32)
      this.worker!.postMessage(buffers, buffers)
      return true
    } catch {
      this.fail('invalid_input')
      return false
    }
  }

  private batch({ input, bindings }: GuestInput, output: string, current: GuestCurrent): GuestBatch | { error: string } {
    return JSON.parse(this.validate!('guest_batch', JSON.stringify({ input, bindings, output, current })))
  }

  private receive({ data }: MessageEvent) {
    if (document.hidden) return this.visibility()
    try {
      // Worker and window clocks have distinct origins. Compare absolute
      // monotonic times before consulting the current picture on this thread.
      if (data.type === 'failed' || !Number.isFinite(data.completed)) return this.fail('predictor_failed')
      if (data.completed > this.deadline) return this.fail('timeout')
      if (this.phase === 'starting' && data.type === 'ready' && !this.started) {
        this.started = true
        return this.startIfReady()
      }
      const job = this.pending
      const outputs = data.outputs
      if (this.phase !== 'running' || !job || data.type !== 'output'
        || !Array.isArray(outputs) || outputs.length !== job.length
        || outputs.some(output => typeof output !== 'string' || output.length > 16384))
        return this.fail('invalid_batch')
      // Validate sealed evidence even if the displayed picture is stale.
      const last = job.length - 1
      for (let i = 0; i < last; i++) {
        const reply = this.batch(job[i], outputs[i], job[i].replay!)
        if ('error' in reply || !reply.ok) return this.fail('invalid_batch')
      }
      const current = this.hooks.current()
      if (this.pending !== job) return
      if (current) {
        if (current.bindings.length > 64) return this.fail('invalid_batch')
        const reply = this.batch(job[last], outputs[last], current)
        if ('error' in reply) {
          if (reply.error !== 'stale_picture') return this.fail('invalid_batch')
        } else if (reply.ok) this.hooks.apply(reply)
        else return this.fail('invalid_batch')
      }
      if (this.pending === job) this.idle()
    } catch { this.fail('predictor_failed') }
  }

  private idle() {
    if (document.hidden) return this.visibility()
    window.clearTimeout(this.timer)
    this.pending = undefined
    this.phase = 'idle'
    this.hooks.ready?.()
  }

  private watch(ms: number) {
    this.deadline = performance.timeOrigin + performance.now() + ms
    this.timer = window.setTimeout(() => {
      // A long task can leave both the timer and a completed worker message
      // queued. Give the message one task turn. Its original deadline still
      // applies, and an unanswered call is terminated on that next turn.
      this.timer = window.setTimeout(() => this.workerFailed('timeout'), 0)
    }, ms)
  }

  private workerFailed(reason: string) {
    if (document.hidden) this.visibility()
    else this.fail(reason)
  }

  private pagehide = () => this.fail('pagehide')

  private fail(reason: string) {
    if (this.failed || this.phase === 'disposed') return
    this.phase = 'failed'
    this.stop()
    this.hooks.fallback(reason)
  }

  dispose() {
    this.phase = 'disposed'
    this.stop()
  }

  private stop() {
    document.removeEventListener('visibilitychange', this.visibility)
    window.removeEventListener('pagehide', this.pagehide)
    this.module = undefined
    this.stopWorker()
  }

  private stopWorker() {
    window.clearTimeout(this.timer)
    this.pending = undefined
    this.validate = undefined
    this.started = false
    this.worker?.terminate()
    this.worker = undefined
  }
}
