// The web twin of the native client's `HostOrigin.scanned_address`. Both pass the vectors in
// `docs/vectors/session/scan-links.json`; change the two together.
import { enteredAddress } from '../session-host'

/**
 * What a join link says to connect to. `others` are the origins of the same game's other addresses that a plain
 * HTTP link lists. `local-name` is a `.local` name over HTTP, which a page cannot resolve.
 */
export type ScannedAddress = { origin: string; others?: string[] } | { unsupported: 'local-name' }

// In characters, more than a join link needs. Longer text is something else.
const scanLimit = 2048
// What a link's list of other addresses follows, and how many it may add to the one in front.
const listMarker = '#a='
const listLimit = 3
// Control and direction characters, U+FFFD, which stands for undecodable bytes, and lone surrogates.
const unprintable = /[\p{Cc}\p{Cf}\p{Cs}\uFFFD]/u
const outerSpace = /^[\s\p{Z}]+|[\s\p{Z}]+$/gu

/**
 * Reads the text of a scanned join link, or `null` when it names no host that may be checked.
 * The link's own site is neither contacted nor checked.
 */
export function scannedAddress(text: string): ScannedAddress | null {
  if ([...text].length > scanLimit) return null
  const value = text.replace(outerSpace, '')
  if (unprintable.test(value)) return null
  if (/^https?:\/\//i.test(value)) {
    if (value.includes('#host=')) return target(enteredAddress(value))
    const named = queryValues(value, 'h')
    // With none or several, the link is read as an address, which takes no query.
    if (named.length === 1) return target(percentDecoded(named[0]))
    const marker = value.indexOf(listMarker)
    if (marker >= 0 && value.startsWith('http://'))
      return listed(value.slice(0, marker), value.slice(marker + listMarker.length))
  }
  return target(value)
}

/**
 * A link with a list. A list with anything wrong in it is ignored as a whole, and the link reads without it.
 * An IPv4 address in front that HTTP does not allow, such as a VPN's, gives way to the list's first and is
 * never used.
 */
function listed(front: string, list: string): ScannedAddress | null {
  const named = target(front)
  const parts = authority(front)
  if (!parts || (!named && !ipv4(parts.host))) return null
  const others = listOrigins(list, parts.host, parts.port)
  if (named) return 'origin' in named && others.length ? { ...named, others } : named
  const [origin, ...rest] = others
  if (!origin) return null
  return rest.length ? { origin, others: rest } : { origin }
}

/** The origins that a list adds to the host in front; none when it is malformed. */
function listOrigins(list: string, front: string, port: number) {
  const hosts = list.split(',')
  if (!hosts.every(localIPv4)) return []
  const others = [...new Set(hosts)].filter(host => host !== front)
  return others.length > listLimit ? [] : others.map(host => `http://${host}:${port}`)
}

function target(address: string): ScannedAddress | null {
  const secure = address.startsWith('https://')
  const parts = authority(address)
  if (!parts) return null
  if (secure) return { origin: 'https://' + parts.text }
  if (localIPv4(parts.host)) return { origin: `http://${parts.host}:${parts.port}` }
  // HTTP takes addresses only, and a local name would have to become one first.
  const labels = parts.host.split('.')
  if ([...parts.host].length > 253 || labels.length < 2 || labels.includes('') ||
      labels[labels.length - 1].toLowerCase() !== 'local') return null
  return { unsupported: 'local-name' }
}

/** The `host:port` of an address with or without its scheme, or `null` when it has none. */
function authority(address: string) {
  let text = address.replace(/\/$/, '')
  let defaultPort = 13337
  if (address.startsWith('https://')) {
    text = text.replace(/^https:\/\//, '')
    defaultPort = 443
  } else if (address.startsWith('http://')) {
    text = text.replace(/^http:\/\//, '')
    defaultPort = 80
  }
  if (!text || text.includes('/')) return null
  if (!text.includes(':') || text.endsWith(']')) text += ':' + defaultPort
  const matched = /^(\[[0-9a-fA-F:.]+\]|[\p{L}\p{N}\p{M}_.-]+):0*([0-9]{1,5})$/u.exec(text)
  if (!matched) return null
  const port = Number(matched[2])
  if (port < 1 || port > 65535) return null
  if (matched[1].startsWith('[') && !validIPv6(matched[1].slice(1, -1))) return null
  // Up to the first colon, which for a bracketed address is no IPv4 address or name.
  return { text, host: text.split(':')[0], port }
}

/** A dotted quad as it is written one way only. */
function ipv4(host: string) {
  const octets = host.split('.')
  return octets.length === 4 && octets.every(o => /^(0|[1-9]\d{0,2})$/.test(o) && Number(o) <= 255)
}

function localIPv4(host: string) {
  if (!ipv4(host)) return false
  const [a, b] = host.split('.').map(Number)
  return a === 10 || (a === 172 && b >= 16 && b <= 31) || (a === 192 && b === 168) ||
    (a === 169 && b === 254) || host === '127.0.0.1'
}

function validIPv6(host: string) {
  const compressed = host.indexOf('::')
  if (compressed !== host.lastIndexOf('::') || host.includes(':::')) return false
  if ((host.startsWith(':') && !host.startsWith('::')) || (host.endsWith(':') && !host.endsWith('::'))) return false
  const groups = host.split(':').filter(group => group)
  let count = groups.length
  if (host.includes('.')) {
    const ipv4 = groups.pop() ?? ''
    const octets = ipv4.split('.')
    if (!host.endsWith(ipv4) || octets.length !== 4 || !octets.every(o => /^\d+$/.test(o) && Number(o) <= 255))
      return false
    count += 1
  }
  if (!groups.every(group => /^[0-9a-f]{1,4}$/i.test(group))) return false
  return compressed >= 0 ? count < 8 : count === 8
}

/** Every value of a query key, undecoded. A key without `=` has an empty value. */
function queryValues(link: string, key: string) {
  const head = link.split('#')[0]
  const start = head.indexOf('?')
  if (start < 0) return []
  return head.slice(start + 1).split('&')
    .filter(pair => pair.split('=')[0] === key)
    .map(pair => pair.slice(key.length + 1))
}

/** Decodes once, into well-formed UTF-8 that a link could hold. An empty string refuses the value. */
function percentDecoded(value: string) {
  let decoded: string
  try {
    decoded = decodeURIComponent(value)
  } catch {
    return ''
  }
  return unprintable.test(decoded) || /[\s\p{Z}]/u.test(decoded) ? '' : decoded
}
