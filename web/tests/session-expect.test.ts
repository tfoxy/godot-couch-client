import { expect, it } from 'vitest'
// @ts-expect-error A plain module of the movement runner, without types.
import { changes, checkExchange, checkJoin, checkQuestion, checkScopes, expectation, profilePath } from './session-expect.mjs'

const seat = expectation({})
const old = expectation({ SESSION_EXPECT_MINOR: '0', SESSION_EXPECT_SCOPE: 'host' })
const profile = (scope: string) => ({ settings: Object.keys(changes).map(key => ({ key, scope })) })

it('fails a movement run whose join or scope differs from what the runner expects', () => {
  expect([seat, old]).toEqual([{ minor: 1, scope: 'seat' }, { minor: 0, scope: 'host' }])
  checkJoin({ minor: 1 }, seat)
  checkJoin({}, old)
  expect(() => checkJoin({}, seat)).toThrow('Join minor')
  expect(() => checkJoin({ minor: 1 }, old)).toThrow('Join minor')
  checkScopes(profile('seat'), seat)
  checkScopes(profile('host'), old)
  expect(() => checkScopes(profile('host'), seat)).toThrow('scope')
  expect(() => checkScopes(profile('seat'), old)).toThrow('scope')
  checkQuestion('refresh_rate', false, seat)
  checkQuestion('refresh_rate', true, old)
  expect(() => checkQuestion('refresh_rate', true, seat)).toThrow('question')
  expect(() => checkQuestion('refresh_rate', false, old)).toThrow('question')
  expect([profilePath(seat), profilePath(old)])
    .toEqual(['/client/session/profile.json?minor=1&lang=en', '/client/session/profile.json'])
  expect(() => expectation({ SESSION_EXPECT_SCOPE: 'device' })).toThrow('SESSION_EXPECT_SCOPE')
})

it('fails a movement run whose record or reply is not the one change', () => {
  const one = { values: { refresh_rate: changes.refresh_rate } }
  checkExchange('refresh_rate', one, one)
  expect(() => checkExchange('refresh_rate', { values: changes }, one)).toThrow('record')
  expect(() => checkExchange('refresh_rate', one, { values: { refresh_rate: 60 } })).toThrow('reply')
})
