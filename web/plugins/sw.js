// Keeps the app itself, so it opens at once and without a network, and the covers. Everything else
// under /api belongs to an account and goes straight past.
const CACHE = `privsong-shell-${__VERSION__}`
const SHELL = __SHELL__
/** Named in src/state/cache.ts too, which measures and clears it. */
const COVERS = 'privsong-covers'
const MOST_COVERS = 2000

self.addEventListener('install', (event) => {
  event.waitUntil(caches.open(CACHE).then((cache) => cache.addAll(SHELL)).then(() => self.skipWaiting()))
})

self.addEventListener('activate', (event) => {
  event.waitUntil((async () => {
    for (const name of await caches.keys()) if (name !== CACHE && name !== COVERS) await caches.delete(name)
    await self.clients.claim()
  })())
})

/** The address holds the account and the server's id for the picture, so what's kept never goes to another account. */
async function cover(event) {
  const cache = await caches.open(COVERS)
  const kept = await cache.match(event.request)
  if (kept) return kept
  const response = await fetch(event.request)
  if (response.ok) event.waitUntil(cache.put(event.request, response.clone()).then(() => trim(cache)))
  return response
}

let added = 0
async function trim(cache) {
  // Listing them all isn't free, so only every so often. The oldest come first.
  if (++added % 50) return
  const kept = await cache.keys()
  for (const request of kept.slice(0, Math.max(0, kept.length - MOST_COVERS))) await cache.delete(request)
}

self.addEventListener('fetch', (event) => {
  const { request } = event
  const url = new URL(request.url)
  if (request.method !== 'GET' || url.origin !== location.origin) return
  if (url.pathname === '/api/cover') {
    event.respondWith(cover(event))
    return
  }
  if (url.pathname.startsWith('/api/')) return
  if (request.mode === 'navigate') {
    // The page names this build's scripts, so a fresh one is worth a moment's wait.
    event.respondWith(fetch(request).catch(() => caches.match('/')))
    return
  }
  event.respondWith(caches.match(request).then((cached) => cached ?? fetch(request)))
})
