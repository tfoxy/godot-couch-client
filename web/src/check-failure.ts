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

const sameWifi = 'Use the same Wi-Fi as the game\u2019s computer. Guest Wi-Fi and mobile data won\u2019t work.'
const gameOpen = 'Check that the game is open on the computer and use the address it shows now.'
const firewall = 'On the game\u2019s computer, let the game through the firewall.'
const askedAccess = 'If your browser asks about your local network, allow it.'
const outOfReach = 'The game may be out of reach'
// The ranges the device's own addresses are read from, so that a host in one of them can match.
const privateHost = /^(10(\.\d+){3}|192\.168(\.\d+){2}|172\.(1[6-9]|2\d|3[01])(\.\d+){2})$/
// Private, link-local, carrier-grade NAT and loopback: every other IPv4 literal is public.
const nearHost = /^(10|127|169\.254|192\.168|172\.(1[6-9]|2\d|3[01])|100\.(6[4-9]|[7-9]\d|1[01]\d|12[0-7]))\./

/** Whether the address is a public IP literal, which no local network permission guards. A name does not tell. */
function publicAddress(host: string) {
  // Of IPv6, only 2000::/3 is public.
  if (host.startsWith('[')) return /^\[[23][0-9a-f]{3}:/.test(host)
  return /^\d+(\.\d+){3}$/.test(host) && !nearHost.test(host)
}

/** Where home networks usually are, first. The others are more often a VPN's or a virtual machine's. */
const rank = (address: string) => address.startsWith('192.168.') ? 0 : address.startsWith('10.') ? 1 : 2

export function checkFailure({ origin, own, blocked, denied, undecided }: Facts): Failure {
  // The scanner's words for the same block.
  if (blocked) return { cause: 'blocked', title: 'This browser can\u2019t connect from here', advice: [] }
  const game = new URL(origin).hostname
  const local = !publicAddress(game)
  if (denied && local) return {
    cause: 'denied', title: 'This browser is blocking your home network',
    advice: ['Open this site\u2019s settings in your browser, allow local network access, then try again.'],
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
      cause: 'other_network', title: 'You\u2019re probably on a different Wi-Fi than the game',
      advice: ['This device and the game\u2019s computer must use the same home network. Check which Wi-Fi the ' +
        'computer uses, then join it here. Guest Wi-Fi and mobile data won\u2019t work.'],
      compared: { device, game, part: differs(device) },
    }
  }
  return { cause: 'unknown', title: outOfReach, advice: [...ask, sameWifi, gameOpen, firewall] }
}

/** The app to use instead, where one is released. */
export function appNote(userAgent = navigator.userAgent) {
  return /Android/.test(userAgent) ? 'You can also use the Couch Client app for Android.' : undefined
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
