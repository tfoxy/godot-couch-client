import { afterEach, expect, it, vi } from 'vitest'
import { preferences } from '../src/join/preferences'

afterEach(() => {
  preferences.sound = false
  preferences.soundVolume = 100
  vi.unstubAllGlobals()
})

it('resumes the same context on a later gesture only when sound is wanted and playback paused', async () => {
  const resume = vi.fn(async () => {})
  const context = { state: 'suspended', resume }
  const create = vi.fn(function () { return context })
  vi.stubGlobal('AudioContext', create)
  const { unlockSound } = await import('../src/browser-sound')
  preferences.sound = true
  unlockSound()
  await Promise.resolve()
  expect(resume).toHaveBeenCalledOnce()
  context.state = 'running'
  unlockSound()
  expect(resume).toHaveBeenCalledOnce()
  context.state = 'suspended'
  unlockSound()
  expect(resume).toHaveBeenCalledTimes(2)
  context.state = 'interrupted'
  unlockSound()
  expect(resume).toHaveBeenCalledTimes(3)
  preferences.soundVolume = 0
  unlockSound()
  expect(resume).toHaveBeenCalledTimes(3)
  preferences.soundVolume = 100
  preferences.sound = false
  unlockSound()
  expect(resume).toHaveBeenCalledTimes(3)
  expect(create).toHaveBeenCalledOnce()
})
