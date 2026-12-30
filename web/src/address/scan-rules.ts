// What the scanner makes of a read code. Wording and timing follow the native scanner
// (`shell/ui/scan_screen.gd`); change the two together.
import { scannedAddress } from './scanned-address'
import { sessionOrigin } from '../session-host'

export interface Warning { title: string; advice: string }
/** `others` are the other addresses that the code lists for the same game. */
export type Reading = { origin: string; others?: string[] } | { warning: Warning }

export const notACode: Warning = {
  title: 'This isn\u2019t a game code',
  advice: 'Scan the code shown on the game\u2019s screen.',
}
export const localName: Warning = {
  title: 'This code only works in the app or the game\u2019s own page.',
  advice: 'In the game, choose Direct address.',
}
export const warningMs = 3000
/** A code that was warned about is warned about again once it was out of view this long. */
export const goneMs = 2000

export class ScanRules {
  /** The codes warned about, and when each was last read. */
  private seen = new Map<string, number>()

  /** The host a code names, the warning it calls for, or nothing while a warned code stays in view. */
  read(text: string, now: number): Reading | undefined {
    const last = this.seen.get(text)
    if (last !== undefined && now - last < goneMs) {
      this.seen.set(text, now)
      return
    }
    const target = scannedAddress(text)
    if (target && 'origin' in target) {
      // Only an address that the check accepts closes the scanner.
      try {
        const origin = sessionOrigin(target.origin)
        return target.others ? { origin, others: target.others.map(sessionOrigin) } : { origin }
      } catch {
        // Warned about below.
      }
    }
    this.seen.set(text, now)
    return { warning: target && 'unsupported' in target ? localName : notACode }
  }
}

/** Whether this browser blocks the unencrypted host from the HTTPS page: WebKit and Firefox do. */
export function cannotConnect(origin: string, userAgent = navigator.userAgent) {
  const webkit = /AppleWebKit\//.test(userAgent) && !/Chrom(e|ium)\//.test(userAgent)
  return origin.startsWith('http:') && (webkit || /Firefox\//.test(userAgent))
}
