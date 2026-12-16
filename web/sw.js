// 離線快取：程式用快取（背景更新），測速資料先抓網路、沒訊號用快取
const V = 'sc-v1';
const SHELL = ['./', 'index.html', 'style.css', 'core.js', 'app.js', 'manifest.webmanifest', 'icon-180.png', 'icon-512.png'];
self.addEventListener('install', (e) => {
  e.waitUntil(caches.open(V).then((c) => c.addAll(SHELL)).then(() => self.skipWaiting()));
});
self.addEventListener('activate', (e) => {
  e.waitUntil(caches.keys().then((ks) => Promise.all(ks.filter((k) => k !== V).map((k) => caches.delete(k))))
    .then(() => self.clients.claim()));
});
self.addEventListener('fetch', (e) => {
  const req = e.request;
  if (req.method !== 'GET' || new URL(req.url).origin !== location.origin) return;
  const put = (res) => { if (res.ok) { const copy = res.clone(); caches.open(V).then((c) => c.put(req, copy)); } return res; };
  if (req.url.includes('/data/')) {
    e.respondWith(Promise.race([
      fetch(req).then(put),
      new Promise((_, rej) => setTimeout(rej, 6000)),
    ]).catch(() => caches.match(req, { ignoreSearch: true }).then((r) => r || fetch(req))));
  } else {
    e.respondWith(caches.match(req, { ignoreSearch: true }).then((hit) => {
      const net = fetch(req).then(put).catch(() => hit);
      return hit || net;
    }));
  }
});
