// The staging script supplies VERSION and FILES, the exact client file inventory.
const CACHE_NAME = CACHE_PREFIX + VERSION

async function fetchVerified(path) {
  const response = await fetch(path, { cache: 'reload', redirect: 'error' })
  if (response.status !== 200) throw new Error(`Cannot load ${path}`)
  const bytes = await response.clone().arrayBuffer()
  const digest = new Uint8Array(await crypto.subtle.digest('SHA-256', bytes))
  const hex = Array.from(digest, byte => byte.toString(16).padStart(2, '0')).join('')
  if (hex !== FILES.get(path)) throw new Error(`Client file digest mismatch: ${path}`)
  return response
}

async function installRelease() {
  const verified = []
  for (const path of FILES.keys()) verified.push([path, await fetchVerified(path)])
  const existed = await caches.has(CACHE_NAME)
  const cache = await caches.open(CACHE_NAME)
  try {
    for (const [path, response] of verified) await cache.put(path, response)
  } catch (error) {
    if (!existed) await caches.delete(CACHE_NAME)
    throw error
  }
}

self.addEventListener('install', event => {
  event.waitUntil(installRelease())
})

self.addEventListener('activate', event => {
  event.waitUntil((async () => {
    await deleteAppCaches(CACHE_NAME)
    // The installing tab may first need its receiver after the site changes.
    await self.clients.claim()
  })())
})

self.addEventListener('fetch', event => {
  const request = event.request
  if (request.method !== 'GET') return
  const url = new URL(request.url)
  if (url.origin !== self.location.origin) return
  const page = url.pathname === '/'
  if (!FILES.has(url.pathname) || (url.search && !page)) return
  event.respondWith((async () => {
    try {
      // Match by name without recreating an evicted cache.
      const cached = await caches.match(url.pathname, { cacheName: CACHE_NAME })
      if (cached) return cached
    } catch {
      // An unavailable cache is a miss.
    }
    return page ? fetch(request) : fetchVerified(url.pathname)
  })())
})
