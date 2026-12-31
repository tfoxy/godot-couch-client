// Only the static offline page belongs to the worker. The host may personalize every navigation.
const cacheName = 'hosted-client-offline'
const offline = '/offline.html'

self.addEventListener('install', event => {
  event.waitUntil((async () => {
    const cache = await caches.open(cacheName)
    const language = new URL(self.location.href).searchParams.get('lang')
    const selected = language && /^[a-z]{2}(?:-[A-Za-z0-9]+)?$/.test(language)
      ? `/offline-${language}.html` : offline
    const fetchPage = path => fetch(new Request(path, { cache: 'no-store', redirect: 'error' }))
    let response = await fetchPage(selected)
    if (!response.ok && selected !== offline) response = await fetchPage(offline)
    if (!response.ok) throw new Error('Offline page unavailable')
    await cache.put(offline, response)
    await self.skipWaiting()
  })())
})

self.addEventListener('activate', event => {
  event.waitUntil((async () => {
    const old = (await caches.keys()).filter(key => key.startsWith('couchcoop-'))
    await Promise.all(old.map(key => caches.delete(key)))
    await self.clients.claim()
  })())
})

self.addEventListener('fetch', event => {
  const request = event.request
  if (request.method !== 'GET' || request.mode !== 'navigate' || new URL(request.url).origin !== self.location.origin) return
  event.respondWith(fetch(request).catch(async () => {
    const page = await caches.match(offline, { cacheName })
    return page ?? Response.error()
  }))
})
