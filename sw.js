// เก็บตัวแอปไว้เปิดตอนไม่มีเน็ต (ดึงของใหม่ก่อนเสมอ) — ไม่เก็บข้อมูลจากฐานข้อมูล
const C = 'tt-v1';
const FILES = ['./', 'index.html', 'config.js', 'manifest.webmanifest',
  ...['react.js','react-dom.js','dc-runtime.js','lucide.js','qrcode.js','map.js','caprasimo.woff2','caprasimo-ext.woff2','figtree.woff2','figtree-ext.woff2'].map(f => 'assets/' + f)];
self.addEventListener('install', e => e.waitUntil(caches.open(C).then(c => c.addAll(FILES)).then(() => self.skipWaiting())));
self.addEventListener('activate', e => e.waitUntil(caches.keys().then(k => Promise.all(k.filter(n => n !== C).map(n => caches.delete(n)))).then(() => self.clients.claim())));
self.addEventListener('fetch', e => {
  const u = new URL(e.request.url);
  if (e.request.method !== 'GET' || u.origin !== location.origin) return;
  e.respondWith(fetch(e.request).then(r => {
    if (r.ok) { const copy = r.clone(); caches.open(C).then(c => c.put(e.request, copy)); }
    return r;
  }).catch(() => caches.match(e.request, { ignoreSearch: true })));
});
