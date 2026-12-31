import { beforeEach, expect, it, vi } from 'vitest'

const key = 'couch-client.join'
beforeEach(() => {
  vi.resetModules()
  localStorage.clear()
})

it('defaults to sound off and volume 100, including for an older saved choice', async () => {
  const { preferences } = await import('../src/join/preferences')
  expect(preferences).toMatchObject({ sound: false, soundVolume: 100 })
  localStorage.setItem(key, JSON.stringify({ name: 'Ana', awake: true, layer: 'B' }))
  vi.resetModules()
  expect((await import('../src/join/preferences')).preferences).toMatchObject({
    name: 'Ana', awake: true, layer: 'B', sound: false, soundVolume: 100,
  })
})

it('remembers the device choice and volume with the other preferences', async () => {
  const { preferences } = await import('../src/join/preferences')
  Object.assign(preferences, { name: 'Ana', awake: true, sound: true, soundVolume: 35 })
  vi.resetModules()
  expect((await import('../src/join/preferences')).preferences).toMatchObject({
    name: 'Ana', awake: true, sound: true, soundVolume: 35,
  })
})

it.each([[0, 0], [35.4, 35], [-10, 0], [150, 100], ['20', 100], [null, 100]])(
  'reads volume %s as %s', async (saved, expected) => {
    localStorage.setItem(key, JSON.stringify({ sound: true, soundVolume: saved }))
    expect((await import('../src/join/preferences')).preferences).toMatchObject({ sound: true, soundVolume: expected })
  },
)

it('keeps the choices for this page if storage refuses the write, then writes them on a later change', async () => {
  const { preferences } = await import('../src/join/preferences')
  const store = vi.spyOn(Storage.prototype, 'setItem').mockImplementation(() => { throw new Error('refused') })
  try {
    preferences.sound = true
    preferences.soundVolume = 70
    expect(preferences).toMatchObject({ sound: true, soundVolume: 70 })
  } finally { store.mockRestore() }
  preferences.awake = true
  expect(JSON.parse(localStorage.getItem(key)!)).toMatchObject({ sound: true, soundVolume: 70, awake: true })
})
