import { openAudioTrack } from '@scenewire/render-stream-client/audio'
import workerUrl from '@scenewire/render-stream-client/audio/transport.worker.js?worker&url'
import workletUrl from '@scenewire/render-stream-client/audio/mixer.worklet.js?worker&url'
import type { SoundTrackRequest } from './sound'

export function play(request: SoundTrackRequest, context: AudioContext, output: GainNode, signal: AbortSignal) {
  const { connection, credential, connectTimeoutMs, viewToken } = request
  // The web picture currently negotiates only the relay. Never switch carriers.
  if (connection.kind !== 'websocket') throw new Error('Unsupported sound connection')
  return openAudioTrack({
    context, output, workerUrl, workletUrl, credential, connectTimeoutMs,
    url: connection.url, carrier: connection.kind,
    async fetchAsset(hash, { cache }) {
      if (!/^[a-f0-9]{64}$/.test(hash)) throw new Error('Invalid sound asset')
      const response = await fetch(connection.resourceBase + '/resources/sha256/' + hash, {
        cache, signal, redirect: 'error', credentials: 'omit', headers: { Authorization: 'Bearer ' + viewToken },
      })
      if (!response.ok) throw new Error('Sound asset unavailable')
      return response.arrayBuffer()
    },
  })
}
