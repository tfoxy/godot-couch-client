import type { Core } from '../../core'
import { isLoopback, lateGrantLimit, promptLimit, SessionHost, undecidedAccess } from '../session-host'

const frontMs = 300
const limitMs = 2000

interface Check {
  core: Core
  installed: string[]
  preference: string
  signal: AbortSignal
  /** The player's choice on the performance clock. */
  since: number
  prompting: (waiting: boolean) => void
}

type Decision = { winner: string } | { fallbackSince: number } | { explain: true }
  | { host: SessionHost, failure: unknown }

/** Picks from the scanner's validated list. Only the subsequent check may use the page's session. */
export async function raceAddresses({ front, others }: { front: string, others: string[] },
  { core, installed, preference, signal, since, prompting }: Check): Promise<Decision> {
  // A loopback probe could open a second permission prompt. Keep that address for a manual try or fallback.
  const origins = [front, ...others].filter(origin => !isLoopback(origin))
  const permission = await undecidedAccess(origins[0])
  signal.throwIfAborted()
  if (permission) prompting(true)

  return new Promise((resolve, reject) => {
    function run(start: number, prompt?: PermissionStatus) {
      const probes = new AbortController()
      const hosts = origins.map(origin => new SessionHost(origin))
      const frontProbe = hosts.find(host => host.origin === front)
      let frontFailure: unknown
      let pending = hosts.length
      let frontPending = Boolean(frontProbe)
      let earliest: string | undefined
      let preferUntil = start + frontMs
      let timer: ReturnType<typeof setTimeout> | undefined
      const until = start + (prompt ? promptLimit : limitMs)
      const limit = setTimeout(expire, Math.ceil(until - performance.now()))

      function expire() {
        if (earliest) finish({ winner: earliest })
        else if (prompt) endPrompt()
        else finish({ fallbackSince: start })
      }

      function endPrompt(fallbackSince?: number) {
        // Loopback was never asked. Its own budget excludes the wait for LAN permission,
        // unless the entire prompt limit expired, in which case no more requests are made.
        if (!frontProbe && fallbackSince !== undefined) return finish({ fallbackSince })
        if (!frontProbe?.answered) return finish({ explain: true })
        // Headers may have arrived while the body is still pending at the deadline.
        finish({ host: frontProbe, failure: frontFailure ?? new DOMException('', 'TimeoutError') })
      }

      function stop() {
        clearTimeout(limit)
        clearTimeout(timer)
        signal.removeEventListener('abort', cancel)
        prompt?.removeEventListener('change', changed)
        probes.abort()
      }
      function cancel() {
        stop()
        reject(signal.reason)
      }
      function finish(decision: Decision) {
        stop()
        resolve(decision)
      }
      function changed() {
        if (performance.now() >= until) return expire()
        if (prompt?.state === 'denied') return endPrompt(performance.now())
        if (prompt?.state === 'granted') {
          // Chromium can fail a fetch held behind the prompt even when the player allowed it.
          const granted = performance.now()
          stop()
          prompting(false)
          run(granted)
        }
      }

      function answered(origin: string, opened: boolean, failure?: unknown) {
        if (probes.signal.aborted) return
        pending--
        if (origin === front) {
          frontPending = false
          frontFailure = failure
        }
        const now = performance.now()
        if (now > until) return expire()
        if (opened && !earliest) {
          earliest = origin
          // An answer while still undecided means the browser isn't holding the requests.
          if (prompt) preferUntil = now + frontMs
        }
        if (opened && origin === front && now <= preferUntil) return finish({ winner: front })
        if (earliest) {
          const winner = earliest
          if (!frontPending || now > preferUntil) return finish({ winner })
          // The front still wins at exactly 300 ms.
          timer ??= setTimeout(() => finish({ winner }), Math.floor(preferUntil - now) + 1)
        } else if (!pending) {
          if (!prompt) return finish({ fallbackSince: start })
          // Like a single check, allow the permission change to arrive just after the failures.
          timer = setTimeout(() => endPrompt(now), lateGrantLimit)
        }
      }

      if (performance.now() >= until) return expire()
      signal.addEventListener('abort', cancel)
      prompt?.addEventListener('change', changed)
      for (const host of hosts) {
        void host.probe(core, probes.signal, installed, preference)
          .then(() => answered(host.origin, true), error => answered(host.origin, false, error))
      }
    }
    run(since, permission)
  })
}
