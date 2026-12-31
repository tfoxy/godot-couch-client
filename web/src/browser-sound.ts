import { ref, watch } from 'vue'
import { preferences } from './join/preferences'
import { SoundSession, type SoundTrack, type SoundTrackRequest } from './sound'
import type { Descriptor } from './session-host'
import type { AudioTrack } from '@scenewire/render-stream-client/audio'

// The package uses a main-thread sink on pages without an AudioWorklet.
export const supportsSound = typeof AudioContext === 'function'
let context: AudioContext | undefined
let output: GainNode | undefined
const unlocked = ref(false)

/** Run synchronously in a player gesture, even if the seat has yet to open. */
export function unlockSound() {
  if (!supportsSound || !preferences.sound) return
  // A call or another app can pause the context after the first gesture.
  if (unlocked.value && (preferences.soundVolume === 0 ||
      (context?.state !== 'suspended' && context?.state !== 'interrupted'))) return
  try {
    context ??= new AudioContext()
    void context.resume().then(() => { unlocked.value = true }, () => {})
  } catch {
    // Leave the prompt up for another gesture. Sound cannot prevent a join.
  }
}

function open(request: SoundTrackRequest): SoundTrack {
  const page = context!
  if (!output) {
    output = page.createGain()
    output.connect(page.destination)
  }
  const gain = output
  gain.gain.value = request.volume
  const lifetime = new AbortController()
  let track: AudioTrack | undefined
  // The attempt can end or the volume change during the first module load.
  const finished = import('./audio').then(({ play }) => {
    if (lifetime.signal.aborted) return
    track = play(request, page, gain, lifetime.signal)
    return track.finished
  })
  return {
    finished,
    setVolume(volume) { gain.gain.value = volume },
    close() {
      lifetime.abort()
      track?.close()
    },
  }
}

/** Only the active attempt follows the device. A retained picture cannot restart its sound. */
export function viewSound(descriptor: Descriptor, offered: boolean, ask: (on: boolean) => void) {
  const reason = ref('')
  const session = new SoundSession({
    offered, playable: supportsSound, unlocked: unlocked.value, visible: !document.hidden,
    wanted: preferences.sound, volume: preferences.soundVolume, ask, open,
    changed() { reason.value = session.reason() },
  })
  session.describe(descriptor)
  const stopWatching = watch([() => preferences.sound, () => preferences.soundVolume, unlocked],
    ([on, volume, started]) => {
      if (session.volume !== volume) session.setVolume(volume)
      session.wish(on)
      if (started) session.unlock()
    }, { flush: 'sync' })
  const visibility = () => session.setVisible(!document.hidden)
  document.addEventListener('visibilitychange', visibility)
  return {
    session, reason,
    stop() {
      document.removeEventListener('visibilitychange', visibility)
      stopWatching()
      session.stop()
    },
  }
}
