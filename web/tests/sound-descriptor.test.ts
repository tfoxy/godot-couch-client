// @vitest-environment node
import { expect, it, vi } from 'vitest'
import { relay, type Descriptor } from '../src/session-host'

it('never gives the picture receiver the audio credential', () => {
  const base = '/render-stream/' + '01'.repeat(16)
  const descriptor: Descriptor = {
    protocol: 24, presentation: [1280, 720], url: base + '/ws', resourceBase: base,
    token: 'cd'.repeat(32), audio: { token: 'ef'.repeat(32) },
  }
  vi.stubGlobal('location', new URL('https://client.example'))
  try {
    expect(relay('https://host.example', descriptor)).not.toHaveProperty('audio')
    expect(descriptor.audio?.token).toBe('ef'.repeat(32))
    expect(relay('https://host.example', descriptor).token).toBe(descriptor.token)
  } finally { vi.unstubAllGlobals() }
})
