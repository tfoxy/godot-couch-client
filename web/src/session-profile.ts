import { t } from './i18n'
import { shallowRef } from 'vue'
import { MovementReceiver, type MovementPicture, type MovementPose, type MovementRow } from '@scenewire/render-stream-client'
import type { Core } from '../core'
import type { SessionMinor, Settings, SettingsManifest } from './core-api'
import { HeldSettings } from './held-settings'
import { loadChoices, rememberChoices } from './player-choices'
import { namedSettings, playersOwn } from './setting-kinds'
import type { Artifact, SessionHost } from './session-host'
import { Predictor, type GuestInput, type GuestCurrent } from './predictor'
import { WasmSession } from './wasm-session'

interface Label { id: string; label: string }
interface Definition extends SettingsManifest {
  actions: (Label & { kind: 'trigger' | 'confirm' })[]
  seats: Label[]
}
interface Choices { revision: number; actions: string[]; seats: string[] }
export interface InputResult { requestId: number; outcome: string; hostFrame: number }
type Effects =
  | { type: 'replace'; frame: number; sequence: number; rows: MovementRow[] }
  | { type: 'clear' }
  | { type: 'input'; action: { kind: string; pressed?: boolean }; token: number }
  | { type: 'capture' | 'releasePointer'; pointer: number }
interface Gesture {
  consumed: boolean
  capture: { handle: string; pointer: number } | null
  activeIds: string[]
  pendingIds: string[]
  nextMs: number | null
  effects: Effects[]
  predictionFallback?: boolean
  predictionReason?: string
  evidenceIds?: string[]
  current?: GuestCurrent | null
  snapshot?: GuestInput
  replay?: GuestInput[]
}
interface Routed {
  route: 'control' | 'choices' | 'objects' | 'ignored'
  ids?: string[]
  choices?: Choices
  expiresMs?: number
}
interface Counters { frame: number; sequence: number }
interface RecordText {
  prefix: string
  middle: string
  suffix: string
  first: 'frame' | 'sequence'
  counters: Counters
}

function boundedRecord(text: string) {
  return text.length <= 32768 && (text.length <= 10922 || new TextEncoder().encode(text).length <= 32768)
}

// A lexical comparison, leaving validation of the first message to the core.
// Skip quoted strings and nested values so only the two top-level counters
// can be omitted from the byte-for-byte comparison.
function recordText(text: string): RecordText | undefined {
  if (!boundedRecord(text)) return
  let depth = 0
  const spans: { name: 'frame' | 'sequence'; start: number; end: number; value: number }[] = []
  for (const token of text.matchAll(/"(frame|sequence)":(0|[1-9][0-9]*)(?=[,} \t\r\n])|"(?:[^"\\]|\\[\s\S])*"|[{}\[\]]/g)) {
    if (token[1] && depth === 1) {
      const name = token[1] as 'frame' | 'sequence'
      const value = Number(token[2])
      if (token[2].length > 10 || spans.some(span => span.name === name)) return
      const end = token.index + token[0].length
      spans.push({ name, start: end - token[2].length, end, value })
    } else if (token[0] === '{' || token[0] === '[') depth++
    else if (token[0] === '}' || token[0] === ']') depth--
  }
  if (spans.length !== 2 || depth !== 0) return
  const [a, b] = spans as [typeof spans[number], typeof spans[number]]
  return { prefix: text.slice(0, a.start), middle: text.slice(a.end, b.start), suffix: text.slice(b.end),
    first: a.name, counters: a.name === 'frame' ? { frame: a.value, sequence: b.value } : { frame: b.value, sequence: a.value } }
}

// Match the same two integer tokens in their original surroundings. A change
// anywhere else, including any nested counter, fails the literal comparison.
function sameCounters(text: string, last: RecordText): Counters | undefined {
  if (!text.startsWith(last.prefix)) return
  const integer = /(?:0|[1-9][0-9]*)(?=[,} \t\r\n])/y
  integer.lastIndex = last.prefix.length
  const first = integer.exec(text)
  if (!first || !text.startsWith(last.middle, integer.lastIndex)) return
  integer.lastIndex += last.middle.length
  const second = integer.exec(text)
  if (!second || text.length !== integer.lastIndex + last.suffix.length || !text.startsWith(last.suffix, integer.lastIndex) ||
      !boundedRecord(text)) return
  const a = Number(first[0]), b = Number(second[0])
  if (first[0].length > 10 || second[0].length > 10) return
  return last.first === 'frame' ? { frame: a, sequence: b } : { frame: b, sequence: a }
}

function sameIds(a: readonly string[], b: readonly string[]) {
  return a.length === b.length && a.every((id, i) => id === b[i])
}

function samePoses(a: readonly MovementPose[], b: readonly MovementPose[]) {
  return a.length === b.length && a.every((row, i) => {
    const other = b[i]!
    return row.instanceId === other.instanceId && row.root === other.root && row.itemGeneration === other.itemGeneration &&
      row.pose.length === other.pose.length && row.pose.every((value, j) => Object.is(value, other.pose[j]))
  })
}

interface View {
  canvas: HTMLCanvasElement
  presentation: readonly [number, number]
  send(action: object, bind: (id: number) => void, tapMs?: number): void
  fallback(): void
  disablePrediction(): void
  switchSeat(id: string): void
}

/** Whether a finger plays here, which makes a tablet a phone. */
export function playerDevice(): 'phone' | 'computer' {
  const mobile = (navigator as { userAgentData?: { mobile?: unknown } }).userAgentData?.mobile
  const phone = typeof mobile === 'boolean' ? mobile : /Mobi|Android|iPhone|iPad|iPod/.test(navigator.userAgent)
  const touchOnly = matchMedia('(any-pointer: coarse)').matches && !matchMedia('(any-pointer: fine)').matches
  return phone || touchOnly ? 'phone' : 'computer'
}

export async function loadProfile(core: Core, host: SessionHost, viewGeneration: number, spec: Artifact,
  signal: AbortSignal, dragContinuity = false, minor?: SessionMinor, game?: string) {
  const bytes = await host.artifact('profile', spec, signal, minor)
  signal.throwIfAborted()
  const text = new TextDecoder('utf-8', { fatal: true, ignoreBOM: true }).decode(bytes)
  return new SessionProfile(core, viewGeneration, text, dragContinuity, minor, game)
}

// One validated data profile per control generation. Rust owns the gesture,
// choice and frame state. The browser supplies only displayed receiver evidence.
export class SessionProfile {
  readonly session: WasmSession
  readonly definition: Definition
  readonly choices = shallowRef<Choices>()
  readonly pending = shallowRef(false)
  readonly status = shallowRef('')
  readonly receiver: MovementReceiver
  private view?: View
  private started = performance.now()
  private activeIds: string[] = []
  private pendingIds: string[] = []
  // The objects of the host's last record. Their roots in each picture let the
  // core take a record that comes after its picture has been replaced.
  private recordIds: string[] = []
  private lastRecord?: RecordText
  private lastPoses?: readonly MovementPose[]
  private lastPicture?: MovementPicture
  private pendingFrame?: number
  private capture: Gesture['capture'] = null
  private pointers = new Map<number, number>()
  private captured = new Set<number>()
  private nextPointer = 0
  private timer?: number
  private choiceTimer?: number
  private selection?: { kind: string; id: string; requestId: number }
  private allowed = false
  private disposed = false
  private sawPicture = false
  private module?: Uint8Array
  predictionReason?: string
  private predictor?: Predictor
  private evidenceIds: string[] = []
  private readonly held = new HeldSettings()
  private unavailable: ReadonlySet<string> = new Set()

  constructor(core: Core, private readonly viewGeneration: number, text: string, dragContinuity = false,
    readonly minor?: SessionMinor, private readonly game?: string) {
    this.session = new WasmSession(core)
    try {
      this.definition = this.session.require<{ profile: Definition }>('profile_start', {
        viewGeneration, text, platform: 'web', dragContinuity, minor, device: playerDevice(),
        saved: this.kept === undefined ? null : loadChoices(this.kept),
      }).profile
      this.receiver = new MovementReceiver(picture => this.applied(picture))
    } catch (error) {
      this.session.free()
      throw error
    }
  }

  // The game whose choices this device keeps. A host without a minor has none.
  private get kept() { return this.minor === undefined ? undefined : this.game }

  // The host's settings record, for a host with a minor. The core keeps the
  // player's own values until the host has them, unless the device joined a
  // screen already in use. What the player chose in the host's picture is stored
  // like a change here, and nothing is sent for it.
  hostSettings(values: Settings, unavailable?: readonly string[], gestures?: object, chosen?: readonly string[], inUse?: boolean) {
    if (unavailable) this.unavailable = new Set(unavailable)
    const reply = this.session.require<{ send: Settings; chosen?: Settings }>('host_settings',
      { values, unavailable, gestures, inUse, chosen: this.held.record(values, chosen, unavailable !== undefined) })
    this.held.hold(reply.send)
    if (reply.chosen) {
      this.held.drop(Object.keys(reply.chosen))
      this.remember(reply.chosen)
    }
    // The reply draws nothing, and a still picture brings no next drawing.
    if (gestures && this.view && this.allowed) this.sync()
  }

  /** What the host is to receive, once the player has control of it. */
  takeSettings() { return this.allowed ? this.held.take() : undefined }

  /** A settings event left for the host. */
  sentSettings(values: Settings) {
    // A host without a minor names no choices, so its answers do not matter.
    if (this.minor !== undefined) this.held.sent(values)
  }

  /** The values of a patch or preset that do something in this game now. */
  available(values: Settings): Settings {
    return Object.fromEntries(Object.entries(values).filter(([key]) => !this.unavailable.has(key)))
  }

  /** The values the player has just set. */
  chosen(values: Settings) {
    const set = this.available(values)
    this.held.change(set)
    this.remember(set)
  }

  // The player's choices among these values, for the next join.
  private remember(values: Settings) {
    const game = this.kept
    if (game === undefined) return
    const own = namedSettings(this.definition.settings, values).filter(playersOwn)
    if (!own.length) return
    rememberChoices(game, Object.fromEntries(own.map(({ key }) => [key, values[key]!])),
      new Set(this.definition.settings.map(setting => setting.key)))
  }

  // The installed shell supplies the verified bytes before joining. Start only
  // when this attempt has a presentation and can signal an in-place downgrade.
  enablePrediction(bytes: Uint8Array) {
    if (!this.disposed && !this.view) this.module = bytes
  }

  attach(view: View) {
    if (this.view && this.view !== view) this.forgetSame()
    this.view = view
    const module = this.module
    if (!module) return
    this.module = undefined
    const runner: Predictor = new Predictor({
      current: () => {
        if (this.predictor !== runner || !this.allowed) return null
        this.sync()
        if (this.predictor !== runner) return null
        return this.step({ type: 'prediction_current' }).current ?? null
      },
      apply: batch => {
        if (this.predictor === runner && this.allowed) this.step({ type: 'prediction_apply', batch })
      },
      suspended: () => {
        if (this.predictor === runner) this.cancel('suspended')
      },
      fallback: reason => {
        if (this.predictor === runner) this.predictionFailed(reason)
      },
    })
    this.predictor = runner
    this.step({ type: 'prediction_start', presentation: view.presentation })
    if (this.predictor === runner) runner.startup(module)
  }

  get predicting() { return !!this.predictor }

  predictionFrame() {
    const runner = this.predictor
    if (!runner?.ready || !this.allowed) return
    // While the worker is busy the core retains all ordered events. Only
    // take them once we can transfer a snapshot of the current picture.
    try {
      this.sync()
      if (this.predictor !== runner) return
      const bounds = this.evidenceIds.length ? this.receiver.movementBounds(this.evidenceIds) : []
      const { snapshot, replay = [] } = this.step({ type: 'prediction_take', bounds })
      if (!snapshot || this.predictor !== runner) return
      const sent = runner.submit([...replay, snapshot])
      if (!sent && this.predictor === runner) this.predictionFailed('submit_failed')
    } catch {
      if (this.predictor === runner) this.predictionFailed('predictor_failed')
    }
  }

  private predictionFailed(reason: string) {
    this.predictionReason = reason
    this.view?.disablePrediction()
  }

  stopPrediction() {
    this.module = undefined
    if (!this.predictor) return
    this.predictor.dispose()
    this.predictor = undefined
    this.evidenceIds = []
    if (!this.disposed) this.step({ type: 'prediction_stop' })
  }

  private now() { return Math.floor(performance.now() - this.started) }

  private args() { return { viewGeneration: this.viewGeneration, nowMs: this.now() } }

  get changingSeat() {
    return this.selection?.kind === 'seat' ? this.selection : undefined
  }

  access(allowed: boolean) {
    this.allowed = allowed
    if (!allowed) {
      this.held.lost()
      this.choices.value = undefined
      this.selection = undefined
      this.pending.value = false
      window.clearTimeout(this.choiceTimer)
      this.cancel('accessLost')
    }
  }

  select(kind: 'action' | 'seat', id: string) {
    if (!this.allowed || !this.view || this.pending.value || this.disposed) return
    const reply = this.session.call<{ selection: object }>('profile_select', {
      ...this.args(), kind, id, revision: this.choices.value?.revision,
    })
    if ('error' in reply) {
      this.status.value = t('session.choice_unavailable')
      return
    }
    this.view.send(reply.selection, requestId => {
      this.selection = { kind, id, requestId }
      this.pending.value = true
      this.status.value = kind === 'seat' ? t('session.changing_seats') : t('session.waiting_host')
    })
  }

  result({ requestId, outcome, hostFrame }: InputResult) {
    if (this.disposed) return
    const selection = this.selection
    if (selection?.requestId === requestId) {
      this.pending.value = false
      this.selection = undefined
      this.status.value = outcome === 'ok' ? '' : t('session.choice_declined')
      if (selection.kind === 'seat' && outcome === 'ok') {
        this.forgetSame()
        this.view?.switchSeat(selection.id)
      }
      return
    }
    this.event({ type: 'result', requestId, outcome, hostFrame })
  }

  route(text: string) {
    const counters = this.lastRecord && this.allowed && !this.predictor && !this.pointers.size
      ? sameCounters(text, this.lastRecord) : undefined
    const args = this.args()
    if (counters) {
      const { route } = this.session.require<{ route: 'same' | 'ignored' | 'full' }>('profile_same', {
        ...args, frame: counters.frame, sequence: counters.sequence,
      })
      if (route === 'ignored') return true
      if (route === 'same') {
        this.pendingIds = this.recordIds
        this.pendingFrame = counters.frame
        if (this.view) {
          // While the same transaction is still displayed, an ahead record
          // needs no new pose evidence. The core still checks its deadline.
          const last = this.lastPicture
          const picture = last && counters.frame > last.frame ? this.receiver.movementPicture() : null
          if (!last || !picture || picture.frame !== last.frame || picture.sequence !== last.sequence || !this.syncSame(picture)) {
            this.sync(true)
          }
        }
        return true
      }
    }
    // Only a record that the core queues replaces the one it compares with.
    const result = this.session.require<Routed>('profile_route', { ...args, text })
    if (result.route === 'control') return false
    if (!this.allowed) {
      // A late objects record cannot seed a grant after access returns.
      this.cancel('accessLost')
      return true
    }
    if (result.route === 'choices' && result.choices) {
      this.choices.value = result.choices
      window.clearTimeout(this.choiceTimer)
      this.choiceTimer = window.setTimeout(() => { this.choices.value = undefined },
        Math.max(0, result.expiresMs! - this.now()))
    } else if (result.route === 'objects') {
      this.lastRecord = recordText(text)
      this.pendingIds = this.recordIds = result.ids!
      this.pendingFrame = this.lastRecord?.counters.frame
      if (this.view) this.sync()
    }
    return true
  }

  private applied(picture: MovementPicture | null) {
    if (!this.view || this.disposed) return
    if (!picture) {
      this.cancel('invalidated')
      // A resync can recover on the next full picture. Missing negotiated
      // metadata on the initial session means movement isn't supported.
      if (!this.sawPicture) queueMicrotask(() => this.view?.fallback())
      return
    }
    this.sawPicture = true
    if (this.allowed) this.sync(true)
  }

  private forgetSame() {
    this.lastRecord = undefined
    this.lastPoses = undefined
    this.lastPicture = undefined
  }

  private syncSame(picture: MovementPicture) {
    if (!this.session.require<{ taken: boolean }>('gesture_same', { ...this.args(), picture }).taken) return false
    if (this.pendingFrame !== undefined && this.pendingFrame <= picture.frame) {
      this.pendingIds = []
      this.pendingFrame = undefined
    }
    this.lastPicture = { ...picture }
    // The existing one-shot deadline may fire early. Its full sync rearms it.
    return true
  }

  private sync(allowSame = false) {
    const compare = allowSame && this.lastPoses && this.activeIds.length && sameIds(this.activeIds, this.recordIds) &&
      (!this.pendingIds.length || sameIds(this.pendingIds, this.activeIds)) && !this.predictor && !this.pointers.size
    // The comparison needs the same evidence as the full call if it is refused.
    const evidence = compare
      ? this.receiver.movementEvidence([], [], this.activeIds)
      : this.receiver.movementEvidence(this.activeIds, this.pendingIds, this.recordIds)
    const { picture, recentRoots, recentPoses } = evidence
    const priorPoses = compare ? recentPoses : evidence.priorPoses
    const nextRoots = compare ? (this.pendingIds.length ? recentRoots : []) : evidence.nextRoots
    if (compare && this.lastPoses && picture && samePoses(this.lastPoses, priorPoses) && this.syncSame(picture)) return

    const priorRoots = priorPoses.map(({ instanceId, root, itemGeneration }) => ({ instanceId, root, itemGeneration }))
    const state = this.session.require<Gesture>('gesture_sync', { ...this.args(), picture, priorPoses, priorRoots, nextRoots,
      recentRoots, recentPoses })
    if (!picture && this.lastPicture) this.forgetSame()
    this.lastPicture = picture ? { ...picture } : undefined
    this.lastPoses = picture && state.activeIds.length && sameIds(state.activeIds, this.recordIds)
      ? recentPoses.map(row => ({ ...row, pose: [...row.pose] as MovementPose['pose'] })) : undefined
    if (!state.pendingIds.length) this.pendingFrame = undefined
    this.process(state)
  }

  private step(event: object, tapMs?: number) {
    const state = this.session.require<Gesture>('gesture_event', { ...this.args(), event })
    this.process(state, tapMs)
    return state
  }

  private event(event: object, tapMs?: number) {
    if (this.predictor && 'type' in event && ['down', 'move', 'up'].includes(String(event.type))) {
      try {
        event = { ...event, bounds: this.evidenceIds.length ? this.receiver.movementBounds(this.evidenceIds) : [] }
      } catch {
        this.predictionFailed('bounds_failed')
      }
    }
    return this.step(event, tapMs).consumed
  }

  private process(state: Gesture, tapMs?: number) {
    this.activeIds = state.activeIds
    this.pendingIds = state.pendingIds
    if (!this.pendingIds.length) this.pendingFrame = undefined
    this.capture = state.capture
    if (state.evidenceIds) this.evidenceIds = state.evidenceIds
    window.clearTimeout(this.timer)
    if (state.nextMs != null) {
      this.timer = window.setTimeout(() => {
        if (!this.allowed || this.disposed) return
        this.sync()
        if (!this.disposed) this.event({ type: 'tick' })
      }, Math.max(0, state.nextMs - this.now()))
    }
    let failed = false
    let rejected = false
    for (const effect of state.effects) {
      if (!this.view || this.disposed) return
      const { canvas } = this.view
      switch (effect.type) {
        case 'clear': this.forgetSame(); this.receiver.movementClear(); break
        case 'replace': {
          const picture = this.receiver.movementPicture()
          if (picture?.frame !== effect.frame || picture.sequence !== effect.sequence ||
            !this.receiver.movementApply(effect.frame, effect.rows)) rejected = true
          break
        }
        case 'input':
          if (this.allowed) {
            const release = effect.action.kind === 'button' && effect.action.pressed === false
            this.view.send(effect.action, requestId => {
              this.session.require('gesture_event', { ...this.args(), event: { type: 'sent', requestId, token: effect.token } })
            }, release ? tapMs : undefined)
          }
          break
        case 'capture':
        case 'releasePointer': {
          const id = Array.from(this.pointers).find(([, alias]) => alias === effect.pointer)?.[0]
          if (id === undefined) break
          if (effect.type === 'capture') {
            this.captured.add(id)
            try { canvas.setPointerCapture(id) } catch { failed = true }
          } else {
            this.captured.delete(id)
            this.pointers.delete(id)
            if (canvas.hasPointerCapture(id)) canvas.releasePointerCapture(id)
          }
          break
        }
      }
    }
    // A failed speculative replacement first restores the B rows. Only
    // failure of that restoration (or lost capture) balances the held press.
    if (failed || rejected || state.predictionFallback) this.forgetSame()
    if (this.predictor && (rejected || state.predictionFallback)) {
      this.predictionFailed(state.predictionReason ?? 'replace_failed')
    } else if (rejected) failed = true
    if (failed && !this.disposed) this.cancel('replaceFailed')
  }

  pointer(type: 'down' | 'move' | 'up', event: PointerEvent, point: { x: number; y: number } | null) {
    if (!this.view || !this.allowed || this.disposed) return false
    const mouse = event.pointerType === 'mouse'
    const owned = this.pointers.has(event.pointerId)
    if (!owned && type !== 'down' && !(mouse && type === 'move' && !event.buttons)) return false
    if (type === 'down' && event.button !== 0) return false
    this.sync()
    if (owned && !this.pointers.has(event.pointerId)) return true
    const pointer = this.pointers.get(event.pointerId) ?? ++this.nextPointer
    if (type === 'down') this.pointers.set(event.pointerId, pointer)
    const at = point ? [point.x, point.y] as const : null
    const held = this.capture?.pointer === pointer ? this.capture.handle : undefined
    let hit = at ? this.receiver.movementPick(at, held) : null
    // The core maps a predicted held touch through its ordinary gesture pose.
    // Preserve its receiver evidence even when the drawn hit maps offscreen.
    const outside = !!hit && !hit.mapped.every((n, i) => n >= 0 && n < this.view!.presentation[i])
    if (outside && !(held && !mouse && this.predicting)) hit = null
    const consumed = this.event({
      type, pointer, device: mouse ? 'mouse' : 'touch', logical: [event.clientX, event.clientY],
      presentation: this.view.presentation, at, hit,
    }, type === 'up' ? event.timeStamp : undefined)
    if (type === 'up' || (type === 'down' && !consumed)) this.pointers.delete(event.pointerId)
    return consumed || owned || outside
  }

  owns(id: number) { return this.pointers.has(id) }

  lost(id: number) {
    const pointer = this.pointers.get(id)
    if (pointer === undefined) return
    if (this.captured.has(id)) {
      // Both participants of a scroll own captures. Losing either ends it.
      this.cancel('pointerLost')
    } else {
      // The core consumed this extra contact without granting it capture.
      // Retire just that alias, preserving the primary drag.
      this.pointers.delete(id)
      this.event({ type: 'up', pointer, device: 'touch', at: null, logical: null, hit: null })
    }
  }

  cancel(reason: string) {
    if (this.disposed) return
    this.forgetSame()
    this.event({ type: 'cancel', reason })
    const canvas = this.view?.canvas
    for (const id of this.pointers.keys()) {
      this.pointers.delete(id)
      this.captured.delete(id)
      if (canvas?.hasPointerCapture(id)) canvas.releasePointerCapture(id)
    }
    this.receiver.movementClear()
  }

  dispose() {
    if (this.disposed) return
    this.disposed = true
    this.forgetSame()
    this.stopPrediction()
    this.view = undefined
    this.pointers.clear()
    this.captured.clear()
    window.clearTimeout(this.timer)
    window.clearTimeout(this.choiceTimer)
    this.receiver.dispose()
    this.session.free()
  }
}
