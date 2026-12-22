// Stage this worker to retire a broken installed release. It activates after the
// old windows close or a player requests the update from the sole open window.
self.addEventListener('activate', event => {
  event.waitUntil((async () => {
    await deleteAppCaches()
    await self.registration.unregister()
  })())
})
