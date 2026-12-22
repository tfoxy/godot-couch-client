const CACHE_PREFIX = 'couch-client-site-'

async function deleteAppCaches(keep) {
  const names = await caches.keys()
  await Promise.all(names.filter(name => name.startsWith(CACHE_PREFIX) && name !== keep)
    .map(name => caches.delete(name)))
}

// Only the window requesting an update may be open, including uncontrolled windows.
self.addEventListener('message', event => {
  const reply = event.ports[0]
  const source = event.source
  if (event.data?.type !== 'activate-update' || !reply || source?.type !== 'window') return
  event.waitUntil((async () => {
    const windows = await self.clients.matchAll({ type: 'window', includeUncontrolled: true })
    if (windows.length !== 1 || windows[0].id !== source.id) {
      reply.postMessage('other-windows')
      return
    }
    await self.skipWaiting()
    reply.postMessage('accepted')
  })().catch(() => reply.postMessage('failed')))
})
