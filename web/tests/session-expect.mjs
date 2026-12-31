// What a movement run expects of the host it joins: the session minor and the scope of its settings.
// Both come from the runner, never from the offer, so a client or host that disagrees fails the run.
import assert from 'node:assert/strict'

/** The value the check gives each setting, away from the profile's default. */
export const changes = { refresh_rate: 30, stream_freeze_spines: true }

export function expectation(env = process.env) {
  const minor = env.SESSION_EXPECT_MINOR || '1'
  const scope = env.SESSION_EXPECT_SCOPE || 'seat'
  assert(['0', '1'].includes(minor), 'SESSION_EXPECT_MINOR is 0 or 1')
  assert(['host', 'seat'].includes(scope), 'SESSION_EXPECT_SCOPE is host or seat')
  return { minor: Number(minor), scope }
}

/** The offer is always asked for minor 1 and a language; the profile only where the host has them. */
export const offerPath = '/client/session/offer.json?minor=1&lang=en'
export const profilePath = ({ minor }) => '/client/session/profile.json' + (minor ? '?minor=1&lang=en' : '')

export function checkJoin(join, { minor }) {
  assert(join, 'Missing join')
  assert.equal(join.minor, minor || undefined, 'Join minor')
}

export function checkScopes(profile, { scope }) {
  for (const key of Object.keys(changes))
    assert.equal(profile?.settings.find(setting => setting.key === key)?.scope, scope, key + ' scope')
}

/** Only a change that reaches every seat is asked about. */
export function checkQuestion(key, asked, { scope }) {
  assert.equal(asked, scope === 'host', key + ' question')
}

export function checkExchange(key, record, reply) {
  assert.deepEqual(record?.values, { [key]: changes[key] }, key + ' record')
  assert.deepEqual(reply?.values, { [key]: changes[key] }, key + ' reply')
}
