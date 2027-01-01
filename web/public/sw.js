// NewsRo service worker: the app shell works offline, and the last feed is served when there is no connection.
const VERSION = 'newsro-v3';
const SHELL = [
  '/', '/index.html', '/styles.css', '/app.js', '/search-core.js', '/manifest.webmanifest',
  '/icons/icon.svg', '/icons/apple-touch-icon.png', '/icons/icon-192.png',
  ...['digi24', 'protv', 'observator', 'observator-mark', 'agerpres', 'agerpres-dark', 'agerpres-mark', 'kanald', 'hotnews', 'hotnews-mark']
    .map((n) => `/logos/${n}.png`),
];

self.addEventListener('install', (event) => {
  event.waitUntil(caches.open(VERSION).then((c) => c.addAll(SHELL)).then(() => self.skipWaiting()));
});

self.addEventListener('activate', (event) => {
  event.waitUntil(
    caches.keys().then((keys) => Promise.all(keys.filter((k) => !k.startsWith(VERSION)).map((k) => caches.delete(k))))
      .then(() => self.clients.claim()),
  );
});

self.addEventListener('fetch', (event) => {
  const url = new URL(event.request.url);
  if (event.request.method !== 'GET' || url.origin !== self.location.origin) return;

  if (url.pathname.startsWith('/api/')) {
    // Network first; the last good feed / article is kept for offline reading.
    if (url.pathname === '/api/search' || url.pathname === '/api/latest') return;
    event.respondWith(
      fetch(event.request).then((res) => {
        if (res.ok) { const copy = res.clone(); caches.open(VERSION + '-api').then((c) => c.put(event.request, copy)); }
        return res;
      }).catch(() => caches.match(event.request).then((r) => r ?? Response.json({ error: 'offline' }, { status: 503 }))),
    );
    return;
  }

  // App shell: stale-while-revalidate.
  event.respondWith(
    caches.match(event.request, { ignoreSearch: true }).then((cached) => {
      const network = fetch(event.request).then((res) => {
        if (res.ok) { const copy = res.clone(); caches.open(VERSION).then((c) => c.put(event.request, copy)); }
        return res;
      }).catch(() => cached ?? caches.match('/index.html'));
      return cached ?? network;
    }),
  );
});
