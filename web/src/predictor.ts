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

interface Hooks {
  current(): GuestCurrent | null
  apply(batch: GuestBatch): void
  fallback(): void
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
  private phase: 'new' | 'starting' | 'idle' | 'running' | 'failed' | 'disposed' = 'new'
  private worker?: Worker
  private validate?: Validate
  private started = false
  private pending?: { input: string; bindings: GuestBinding[] }
  private deadline = 0
  private timer?: number

  constructor(private hooks: Hooks) {}

  get ready() { return this.phase === 'idle' }
  get failed() { return this.phase === 'failed' }

  startup(bytes: Uint8Array) {
    if (this.phase !== 'new') return
    if (document.hidden || !bytes.length || bytes.length > 524288) return this.fail()
    this.phase = 'starting'
    this.watch(1000)
    try {
      document.addEventListener('visibilitychange', this.visibility)
      window.addEventListener('pagehide', this.fail)
      const worker = this.worker = new Worker(new URL('./predictor-worker.ts', import.meta.url), { type: 'module' })
      worker.onmessage = this.receive
      worker.onerror = worker.onmessageerror = this.fail
      const module = new Uint8Array(bytes)
      worker.postMessage(module.buffer, [module.buffer])
      void loadValidator().then(validate => {
        if (this.worker !== worker) return
        this.validate = validate
        this.startIfReady()
      }).catch(this.fail)
    } catch { this.fail() }
  }

  private startIfReady() {
    if (this.started && this.validate && this.phase === 'starting') this.idle()
  }

  submit(input: string, bindings: readonly GuestBinding[]): boolean {
    if (!this.ready) return false
    try {
      this.phase = 'running'
      if (document.hidden || input.length > 65536 || bindings.length > 64
        || !JSON.parse(this.validate!('guest_snapshot', JSON.stringify({ input, bindings }))).ok)
        throw new Error()
      this.pending = { input, bindings: bindings.map(row => ({ ...row })) }
      const bytes = new Uint8Array(input.length / 2)
      for (let i = 0; i < bytes.length; i++)
        bytes[i] = Number.parseInt(input.slice(2 * i, 2 * i + 2), 16)
      this.watch(32)
      this.worker!.postMessage(bytes.buffer, [bytes.buffer])
      return true
    } catch {
      this.fail()
      return false
    }
  }

  private receive = ({ data }: MessageEvent) => {
    if (!this.worker) return
    try {
      // Worker and window clocks have distinct origins. Compare absolute
      // monotonic times before consulting the current picture on this thread.
      if (document.hidden || !Number.isFinite(data.completed) || data.completed > this.deadline)
        return this.fail()
      if (this.phase === 'starting' && data.type === 'ready' && !this.started) {
        this.started = true
        return this.startIfReady()
      }
      if (this.phase !== 'running' || !this.pending || data.type !== 'output'
        || typeof data.output !== 'string' || data.output.length > 16384) return this.fail()
      const current = this.hooks.current()
      if (current) {
        if (current.bindings.length > 64) return this.fail()
        const reply: GuestBatch | { error: string } = JSON.parse(this.validate!('guest_batch',
          JSON.stringify({ ...this.pending, output: data.output, current })))
        if ('error' in reply) {
          if (reply.error !== 'stale_picture') return this.fail()
        } else if (reply.ok) this.hooks.apply(reply)
        else return this.fail()
      }
      if (this.worker) this.idle()
    } catch { this.fail() }
  }

  private idle() {
    if (document.hidden) return this.fail()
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
      this.timer = window.setTimeout(this.fail, 0)
    }, ms)
  }

  private visibility = () => {
    if (document.hidden) this.fail()
  }

  private fail = () => {
    if (this.failed || this.phase === 'disposed') return
    this.phase = 'failed'
    this.stop()
    this.hooks.fallback()
  }

  dispose() {
    this.phase = 'disposed'
    this.stop()
  }

  private stop() {
    window.clearTimeout(this.timer)
    document.removeEventListener('visibilitychange', this.visibility)
    window.removeEventListener('pagehide', this.fail)
    this.pending = undefined
    this.validate = undefined
    this.worker?.terminate()
    this.worker = undefined
  }
}
