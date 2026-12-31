import { t as translate } from '../i18n'
// Why a check did not reach the host, in the words of the native client's help view
// (`shell/ui/connection_help.gd`). A page cannot tell a refused connection from a dropped
// one or a TLS failure, so no cause here is stated as certain.

export interface Facts {
  origin: string
  /** The device's own private IPv4 addresses, where the browser revealed any. */
  own: string[]
  /** This browser blocks the host from this page. */
  blocked: boolean
  /** The browser says that it refuses this page the local network. */
  denied: boolean
  /** The browser may still ask the player about the local network. */
  undecided: boolean
}

export interface Failure {
  cause: 'blocked' | 'denied' | 'other_network' | 'same_network' | 'unknown'
  title: string
  /** What to do: one sentence, or checks in the order to make them. */
  advice: string[]
  /** The two addresses to compare, and the first of their leading three numbers that differs. */
  compared?: { device: string, game: string, part: number }
}

// The ranges the device's own addresses are read from, so that a host in one of them can match.
const privateHost = /^(10(\.\d+){3}|192\.168(\.\d+){2}|172\.(1[6-9]|2\d|3[01])(\.\d+){2})$/
// Private, link-local, carrier-grade NAT and loopback: every other IPv4 literal is public.
const nearHost = /^(10|127|169\.254|192\.168|172\.(1[6-9]|2\d|3[01])|100\.(6[4-9]|[7-9]\d|1[01]\d|12[0-7]))\./

// 100.64.0.0/10, which VPNs such as Tailscale hand out. Such a host need not be on this device's Wi-Fi.
const vpnHost = /^100\.(6[4-9]|[7-9]\d|1[01]\d|12[0-7])(\.\d+){2}$/

/** Whether the address is a public IP literal, which no local network permission guards. A name does not tell. */
function publicAddress(host: string) {
  // Of IPv6, only 2000::/3 is public.
  if (host.startsWith('[')) return /^\[[23][0-9a-f]{3}:/.test(host)
  return /^\d+(\.\d+){3}$/.test(host) && !nearHost.test(host)
}

/** Where home networks usually are, first. The others are more often a VPN's or a virtual machine's. */
const rank = (address: string) => address.startsWith('192.168.') ? 0 : address.startsWith('10.') ? 1 : 2

export function checkFailure({ origin, own, blocked, denied, undecided }: Facts, t = translate): Failure {
  const sameWifi = t('help.same_wifi')
  const gameOpen = t('help.game_open')
  const firewall = t('help.firewall')
  const askedAccess = t('help.ask_access')
  const outOfReach = t('help.out_of_reach')
  // The scanner's words for the same block.
  if (blocked) return { cause: 'blocked', title: t('hosts.blocked'), advice: [] }
  const game = new URL(origin).hostname
  const local = !publicAddress(game)
  if (denied && local) return {
    cause: 'denied', title: t('help.denied'),
    advice: [t('help.allow_access')],
  }
  const ask = undecided && local ? [askedAccess] : []
  if (privateHost.test(game) && own.length) {
    const theirs = game.split('.')
    const differs = (address: string) => address.split('.').findIndex((number, i) => number !== theirs[i])
    // Only the leading three numbers tell networks apart.
    if (own.some(address => [-1, 3].includes(differs(address))))
      return { cause: 'same_network', title: outOfReach, advice: [...ask, firewall, gameOpen] }
    const device = [...own].sort((a, b) => rank(a) - rank(b))[0]
    return {
      cause: 'other_network', title: t('help.other_network'),
      advice: [t('help.other_network_advice')],
      compared: { device, game, part: differs(device) },
    }
  }
  const network = vpnHost.test(game) ? [] : [sameWifi]
  return { cause: 'unknown', title: outOfReach, advice: [...ask, ...network, gameOpen, firewall] }
}

/** The app to use instead, where one is released. */
export function appNote(userAgent = navigator.userAgent, t = translate) {
  return /Android/.test(userAgent) ? t('help.app_note') : undefined
}

/** Plain text for the player to copy: what the page shows, with no name of any kind. */
export function reportText(failure: Failure, origin: string, note?: string) {
  const { protocol, hostname, port } = new URL(origin)
  const secure = protocol === 'https:'
  // A host name can name a person or a home.
  const host = hostname.startsWith('[') || /^\d+(\.\d+){3}$/.test(hostname) ? hostname : 'a host name'
  const lines = ['Couch Client web', failure.title]
  if (failure.compared) lines.push('This device: ' + failure.compared.device)
  lines.push(`Game: ${host}, port ${port || (secure ? 443 : 80)}, ${secure ? 'HTTPS' : 'HTTP'}.`,
    ...failure.advice)
  if (note) lines.push(note)
  return lines.join('\n') + '\n'
}
