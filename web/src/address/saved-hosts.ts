import { sessionOrigin } from '../session-host'

export interface SavedHost {
  origin: string
  lastUse: number
}

const key = 'couch-client.saved-hosts'
const limit = 20

export function loadSavedHosts(): SavedHost[] {
  try {
    const data: unknown = JSON.parse(localStorage.getItem(key) ?? '[]')
    if (!Array.isArray(data)) return []
    const entries: SavedHost[] = []
    for (const entry of data) {
      if (!entry || typeof entry.origin !== 'string' || !Number.isSafeInteger(entry.lastUse) || entry.lastUse < 0)
        return []
      entries.push({ origin: sessionOrigin(entry.origin), lastUse: entry.lastUse })
    }
    entries.sort((a, b) => b.lastUse - a.lastUse)
    const distinct: SavedHost[] = []
    for (const entry of entries) {
      if (distinct.some(host => host.origin === entry.origin)) continue
      distinct.push(entry)
      if (distinct.length === limit) break
    }
    return distinct
  } catch {
    return []
  }
}

function save(hosts: SavedHost[]): SavedHost[] {
  try {
    localStorage.setItem(key, JSON.stringify(hosts))
    return hosts
  } catch {
    return []
  }
}

export function rememberHost(origin: string): SavedHost[] {
  const remaining = loadSavedHosts().filter(host => host.origin !== origin)
  return save([{ origin, lastUse: Date.now() }, ...remaining].slice(0, limit))
}

export function forgetHost(origin: string): SavedHost[] {
  return save(loadSavedHosts().filter(host => host.origin !== origin))
}
