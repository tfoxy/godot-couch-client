import { accessPermission } from './session-host'

/** The optional, validated members from the session core. */
export interface SecureWays { site?: string; address?: string; way?: string }
interface Browser {
  userAgent: string
  maxTouchPoints: number
  localNetwork: boolean
}
export type SecureHint = { kind: 'link' | 'copy' | 'scan'; value: string; faster: boolean }

const chromium = /(?:Chrome|Chromium)\//i

/** The browser's usable HTTPS way. An advertised but unreachable address rules out its QR code too. */
export function chooseSecureHint(protocol: string, browser: Browser, ways: SecureWays,
  addressWorks: boolean | undefined): SecureHint | undefined {
  if (protocol !== 'http:') return
  const ua = browser.userAgent
  const ios = /iPhone|iPad|iPod/i.test(ua) || (/Macintosh/.test(ua) && browser.maxTouchPoints > 1)
  const webkit = ios || (/AppleWebKit\//.test(ua) && !chromium.test(ua) && !/Firefox\//.test(ua))
  if (webkit) {
    if (ways.address) return addressWorks ? { kind: 'copy', value: ways.address, faster: ios } : undefined
    if (ways.way && addressWorks !== false) return { kind: 'scan', value: ways.way, faster: ios }
    return
  }
  const url = chromium.test(ua) && browser.localNetwork && ways.site
    || (addressWorks && ways.address)
  if (url) return { kind: 'link', value: url, faster: false }
}

// One probe for the page visit, shared by both hint surfaces and subsequent offers.
let probe: { address: string; answer: Promise<boolean> } | undefined
function reachable(address: string) {
  probe ??= {
    address,
    answer: fetch(address, {
      mode: 'no-cors', credentials: 'omit', cache: 'no-store',
      referrerPolicy: 'no-referrer', signal: AbortSignal.timeout(5000),
    }).then(() => true, () => false),
  }
  // A different address in a later offer has no verified answer for this visit.
  return probe.address === address ? probe.answer : false
}

export async function resolveSecureHint(ways?: SecureWays): Promise<SecureHint | undefined> {
  if (location.protocol !== 'http:' || !ways) return
  const permission = ways.site && chromium.test(navigator.userAgent) ? await accessPermission(location.origin) : undefined
  const browser = {
    userAgent: navigator.userAgent, maxTouchPoints: navigator.maxTouchPoints,
    // Recognition of either permission name is enough. The dedicated site can ask for its own grant.
    localNetwork: !!permission,
  }
  const site = chooseSecureHint(location.protocol, browser, ways, undefined)
  if (site?.kind === 'link') return site
  const addressWorks = await (ways.address ? reachable(ways.address) : probe?.answer)
  return chooseSecureHint(location.protocol, browser, ways, addressWorks)
}
