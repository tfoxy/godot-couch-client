// Only the static offline page belongs to the worker. The host may personalize every navigation.
const cacheName = 'hosted-client-offline'
const offline = '/offline.html'

self.addEventListener('install', event => {
  event.waitUntil((async () => {
    const cache = await caches.open(cacheName)
    await cache.add(new Request(offline, { cache: 'no-store', redirect: 'error' }))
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
