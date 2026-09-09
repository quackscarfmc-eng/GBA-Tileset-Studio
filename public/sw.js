/* GBA Tileset Studio — service worker (hand-written, minimal but robust) */

const CACHE = 'gts-v1';

self.addEventListener('install', (event) => {
  event.waitUntil(
    (async () => {
      self.skipWaiting();
      try {
        const cache = await caches.open(CACHE);
        // cache: 'reload' bypasses the HTTP cache so we store the real shell.
        await cache.add(new Request('/', { cache: 'reload' })).catch(() => {});
      } catch (err) {
        // Install must never fail hard; offline shell is best-effort.
        console.warn('[sw] precache "/" failed:', err);
      }
    })()
  );
});

self.addEventListener('activate', (event) => {
  event.waitUntil(
    (async () => {
      const names = await caches.keys();
      await Promise.all(
        names.filter((name) => name !== CACHE).map((name) => caches.delete(name))
      );
      await self.clients.claim();
    })()
  );
});

self.addEventListener('fetch', (event) => {
  const { request } = event;

  if (request.method !== 'GET') return;

  const url = new URL(request.url);
  if (url.origin !== self.location.origin) return;

  // Navigations: network-first, fall back to the cached app shell at '/'.
  if (request.mode === 'navigate') {
    event.respondWith(
      (async () => {
        try {
          const fresh = await fetch(request);
          // Opportunistically refresh the shell copy; ignore failures.
          if (url.pathname === '/') {
            const cache = await caches.open(CACHE);
            cache.put('/', fresh.clone()).catch(() => {});
          }
          return fresh;
        } catch (err) {
          const cached = await caches.match('/');
          if (cached) return cached;
          return new Response('Offline', { status: 503, statusText: 'Offline' });
        }
      })()
    );
    return;
  }

  // Everything else (GET, same-origin): cache-first, populate on the way through.
  event.respondWith(
    (async () => {
      const cached = await caches.match(request, { ignoreSearch: url.pathname.startsWith('/_next/static') });
      if (cached) return cached;

      try {
        const fresh = await fetch(request);
        // Runtime-cache every successful response — this guarantees the
        // immutable prefixes ('/_next/static', '/icons', '/manifest.webmanifest')
        // always land in CACHE. Ignore put() failures; they are non-fatal.
        if (fresh && fresh.ok) {
          const cache = await caches.open(CACHE);
          cache.put(request, fresh.clone()).catch(() => {});
        }
        return fresh;
      } catch (err) {
        const fallback = await caches.match(request);
        if (fallback) return fallback;
        return new Response('Offline', { status: 503, statusText: 'Offline' });
      }
    })()
  );
});
