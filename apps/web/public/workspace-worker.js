/* global self, clients, caches */
const name = "barya-workspace-v1";
const shell = "/workspace";

function isAsset(url) {
  return url.origin === self.location.origin && (
    url.pathname.startsWith("/brand/") || url.pathname.startsWith("/_next/static/")
  );
}

self.addEventListener("install", (event) => event.waitUntil(self.skipWaiting()));
self.addEventListener("activate", (event) => event.waitUntil((async () => {
  for (const key of await caches.keys()) {
    if (key.startsWith("barya-workspace-") && key !== name) await caches.delete(key);
  }
  await clients.claim();
})()));

async function save(cache, request, response) {
  if (response.ok && response.type === "basic") await cache.put(request, response.clone());
  return response;
}

self.addEventListener("message", (event) => {
  if (event.data?.type !== "PREFETCH_SHELL" || !Array.isArray(event.data.assets)) return;
  event.waitUntil((async () => {
    const cache = await caches.open(name);
    await Promise.allSettled([shell, ...event.data.assets.slice(0, 50).filter((asset) => {
      try { return isAsset(new URL(asset)); } catch { return false; }
    })].map(async (path) => {
      const immutable = path !== shell && new URL(path).pathname.startsWith("/_next/static/");
      if (immutable && await cache.match(path)) return;
      await save(cache, path, await fetch(path, { cache: immutable ? "force-cache" : "no-store" }));
    }));
    const keys = await cache.keys();
    const assets = keys.filter((key) => isAsset(new URL(key.url)));
    for (const key of assets.slice(0, Math.max(0, assets.length - 80))) await cache.delete(key);
  })());
});

self.addEventListener("fetch", (event) => {
  const request = event.request;
  const url = new URL(request.url);
  if (request.method !== "GET" || url.origin !== self.location.origin) return;
  const appNavigation = request.mode === "navigate" && url.pathname === shell;
  if (!appNavigation && !isAsset(url)) return;
  event.respondWith((async () => {
    const cache = await caches.open(name);
    const key = appNavigation ? shell : request;
    if (!appNavigation) {
      const cached = await cache.match(key);
      if (cached) return cached;
    }
    try {
      return await save(cache, key, await fetch(request));
    } catch (error) {
      const cached = await cache.match(key);
      if (cached) return cached;
      throw error;
    }
  })());
});
