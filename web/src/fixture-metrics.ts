import type { WasmSession } from './wasm-session'

// Raw observations for the bundled demo. The core owns windows, grades and hints.
const good = { fps: 29, network: 18, game: 12, input: 74 }
const scenarios = {
  good,
  'bad-network': { ...good, network: 132, input: 180 },
  'slow-game': { ...good, game: 139, input: 191 },
  'low-fps': { ...good, fps: 16 },
  'input-estimate': { ...good, input: 85 },
  'input-unavailable': { ...good, input: null },
  measuring: null,
}
export type MetricsScenario = keyof typeof scenarios

export function parseMetricsScenario(value: string | null): MetricsScenario {
  return value !== null && Object.hasOwn(scenarios, value) ? value as MetricsScenario : 'good'
}

export function sampleFixture(session: WasmSession, scenario: MetricsScenario, run: number, tick: number): number {
  const sample = scenarios[scenario]
  if (!sample || tick === 0) return 0
  const t_us = tick * 250_000
  const deviation = [0, 1, -1, 0, 2][(tick - 1) % 5]
  const first = Math.floor((tick - 1) * sample.fps / 4) + 1
  for (let frame_id = first; frame_id <= tick * sample.fps / 4; frame_id++) {
    // Place frames just inside the interval, away from the inclusive window boundary.
    const time = Math.floor(frame_id * 1_000_000 / sample.fps) - 1
    session.require('report_frame', { run, frame_id, t_us: time, basis: 'presented' })
  }
  const plain = sample.network + deviation
  for (const variant of ['plain', 'main']) {
    const rtt_ms = variant === 'plain' ? plain : plain + sample.game + deviation
    session.require('track_ping', { run, tick, variant, t_us: t_us - rtt_ms * 1000 })
    session.require('report_ping', { run, tick, variant, t_us, rtt_ms })
  }
  if (sample.input !== null) {
    session.require('report_tap', {
      run, t_us, tap_us: t_us - (sample.input + deviation) * 1000,
      basis: scenario === 'input-estimate' ? 'estimate' : 'presented',
    })
  }
  return t_us
}
