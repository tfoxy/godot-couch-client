// The device's own network addresses, to compare with a host's when a check fails. They are
// kept in memory for this visit: never stored, sent or logged.

const limitMs = 1000

const privateIPv4 = /^(10(\.\d{1,3}){3}|192\.168(\.\d{1,3}){2}|172\.(1[6-9]|2\d|3[01])(\.\d{1,3}){2})$/

let reading: Promise<string[]> | undefined

/** The private IPv4 address of a host candidate. An mDNS name or any other address is nothing. */
function candidateAddress(candidate: string) {
  // candidate:<foundation> <component> <transport> <priority> <address> <port> typ <type>
  const fields = candidate.split(' ')
  return fields[6] === 'typ' && fields[7] === 'host' && privateIPv4.test(fields[4]) ? fields[4] : undefined
}

/** What a connection with no server learns about this device. It contacts nothing. */
function gather() {
  return new Promise<string[]>((resolve, reject) => {
    const found = new Set<string>()
    const connection = new RTCPeerConnection({ iceServers: [] })
    const done = () => {
      clearTimeout(timer)
      connection.close()
      resolve([...found])
    }
    const timer = setTimeout(done, limitMs)
    connection.onicecandidate = ({ candidate }) => {
      if (!candidate) return done()
      const address = candidateAddress(candidate.candidate)
      if (address) found.add(address)
    }
    // Candidates are gathered only for a connection that has something to carry.
    connection.createDataChannel('')
    connection.createOffer().then(offer => connection.setLocalDescription(offer)).catch(reject)
  }).catch(() => [])
}

/** Reads the addresses anew. A browser shows them only while the page may use the camera. */
export function readOwnAddresses() {
  reading = gather()
}

/** The last reading, once it has ended. Empty where the browser revealed no address. */
export function ownAddresses() {
  return reading ?? Promise.resolve<string[]>([])
}

// A device that lost its network may come back on another one.
window.addEventListener('offline', () => { reading = undefined })
