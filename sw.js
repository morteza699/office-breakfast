/* دُنگ صبحانه — Service Worker سادهٔ آفلاین‌اول */
const CACHE_NAME = 'dang-sobhaneh-v15';
const NAV_TIMEOUT_MS = 2000;
const APP_SHELL = [
  './',
  './index.html',
  './manifest.json',
  './icon.svg',
  './icon-180.png',
  './icon-192.png',
  './icon-512.png',
  './icon-512-maskable.png',
  './assets/breakfast-hero.jpg',
  './assets/egg-mascot.webp',
];

self.addEventListener('install', (event) => {
  event.waitUntil(
    caches.open(CACHE_NAME)
      .then((cache) => cache.addAll(APP_SHELL).catch(() => {}))
      .then(() => self.skipWaiting())
  );
});

self.addEventListener('activate', (event) => {
  event.waitUntil(
    caches.keys()
      .then((keys) => Promise.all(keys.filter((k) => k !== CACHE_NAME).map((k) => caches.delete(k))))
      .then(() => self.clients.claim())
  );
});

self.addEventListener('fetch', (event) => {
  const req = event.request;
  if (req.method !== 'GET') return;

  let url;
  try { url = new URL(req.url); } catch (e) { return; }
  if (url.origin !== self.location.origin) return; // درخواست‌های Supabase دست‌نخورده رد می‌شوند

  // صفحه‌ها: اول شبکه (تازه‌ترین نسخه)؛ اگر نسخهٔ کش‌شده هست و شبکه تا ۲ ثانیه پاسخ ok نداد، کش فوری
  if (req.mode === 'navigate') {
    const networkRes = fetch(req).then((res) => {
      if (res && res.ok) {
        const copy = res.clone();
        caches.open(CACHE_NAME).then((cache) => cache.put('./index.html', copy)).catch(() => {});
      }
      return res;
    });
    event.waitUntil(networkRes.then(() => {}, () => {}));
    event.respondWith((async () => {
      const cached = (await caches.match('./index.html')) || (await caches.match('./'));
      if (!cached) {
        return networkRes.catch(() => caches.match('./index.html').then((c) => c || caches.match('./')));
      }
      const networkOk = networkRes.then((res) => (res && res.ok ? res : null)).catch(() => null);
      const timeout = new Promise((resolve) => setTimeout(() => resolve(cached), NAV_TIMEOUT_MS));
      return Promise.race([networkOk.then((res) => res || cached), timeout]);
    })());
    return;
  }

  // بقیه فایل‌های خود اپ: اول کش، همزمان به‌روزرسانی بی‌صدا
  event.respondWith(
    caches.match(req).then((cached) => {
      const network = fetch(req)
        .then((res) => {
          if (res && res.ok) {
            const copy = res.clone();
            caches.open(CACHE_NAME).then((cache) => cache.put(req, copy)).catch(() => {});
          }
          return res;
        })
        .catch(() => cached);
      return cached || network;
    })
  );
});
