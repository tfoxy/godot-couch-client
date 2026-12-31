import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { expect, it } from 'vitest'
import { JoinSteps, type Stage, type Step } from '../src/join/steps'

interface Action {
  at: number
  offered?: true
  stream?: true
  permission?: string
  progress?: [string, Stage?]
  rows?: [Step['id'], Step['state'], (number | null)?, string?][]
  shown?: boolean
  slow?: boolean
  next?: number
}
interface Case { list: 'connect' | 'join'; players?: boolean; steps: Action[] }

const cases: Record<string, Case> = JSON.parse(readFileSync(
  join(import.meta.dirname, '../../docs/vectors/session/join-steps.json'), 'utf8'))

it.each(Object.entries(cases))('%s', (_, { list, players, steps }) => {
  // The client's clock need not start at zero.
  let at = 0
  const clock = () => 5000 + at
  const rows = list === 'connect' ? JoinSteps.connecting(players!, clock) : JoinSteps.joining(clock)
  let checks = 0
  for (const action of steps) {
    at = action.at
    if (action.offered) rows.offered()
    if (action.stream) rows.stream()
    if (action.permission !== undefined) rows.permission(action.permission)
    if (action.progress) rows.progress(...action.progress)
    if (!action.rows) continue
    checks++
    expect(rows.list(), `rows at ${at}`).toEqual(action.rows.map(([id, state, seconds, label]) => ({
      id, state, ...(seconds == null ? {} : { seconds }), ...(label === undefined ? {} : { label }),
    })))
    for (const value of ['shown', 'slow', 'next'] as const)
      if (action[value] !== undefined) expect(rows[value], `${value} at ${at}`).toBe(action[value])
  }
  expect(checks).toBeGreaterThan(0)
})

it('takes the times and the long wait from one reading of the clock', () => {
  // A clock that moves at every reading.
  let at = -1
  const steps = JoinSteps.joining(() => ++at)
  at = 9998
  expect([steps.list()[0].seconds, steps.slow]).toEqual([9, false])
})
