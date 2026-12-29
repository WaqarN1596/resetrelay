/**
 * ResetRelay Mobile PWA Service Worker.
 * - Versioned static asset cache for offline launch.
 * - Network-first cache strictly for public GET /api/v1/snapshot and /api/v1/events.
 * - NEVER caches auth, pairing, preferences, subscriptions, or test-notification requests.
 * - Handles Web Push delivery & notification click routing.
 */

const STATIC_CACHE = "resetrelay-static-v1";
const DATA_CACHE = "resetrelay-data-v1";

const STATIC_ASSETS = [
  "/",
  "/index.html",
  "/styles.css",
  "/app.js",
  "/helpers.js",
  "/manifest.webmanifest",
  "/icons/icon-192.png",
  "/icons/icon-512.png",
  "/icons/icon-maskable-512.png",
  "/icons/apple-touch-icon.png",
];

function isPublicCacheableData(request) {
  if (request.method !== "GET") return false;
  if (request.headers.has("authorization")) return false;
  const url = new URL(request.url);
  if (url.origin !== self.location.origin) return false;
  return url.pathname === "/api/v1/snapshot" || url.pathname === "/api/v1/events";
}

function isSensitiveApiPath(pathname) {
  return (
    pathname.startsWith("/api/v1/pair") ||
    pathname.startsWith("/api/v1/devices") ||
    pathname.startsWith("/api/v1/preferences") ||
    pathname.startsWith("/api/v1/subscriptions") ||
    pathname.startsWith("/api/v1/test-notification")
  );
}

self.addEventListener("install", (event) => {
  event.waitUntil(
    caches
      .open(STATIC_CACHE)
      .then((cache) => cache.addAll(STATIC_ASSETS))
      .then(() => self.skipWaiting())
  );
});

self.addEventListener("activate", (event) => {
  const keep = new Set([STATIC_CACHE, DATA_CACHE]);
  event.waitUntil(
    caches
      .keys()
      .then((keys) => Promise.all(keys.filter((k) => !keep.has(k)).map((k) => caches.delete(k))))
      .then(() => self.clients.claim())
  );
});

self.addEventListener("fetch", (event) => {
  const { request } = event;
  const url = new URL(request.url);

  // Never intercept cross-origin requests, mutations, or sensitive API routes
  if (url.origin !== self.location.origin || request.method !== "GET" || isSensitiveApiPath(url.pathname)) {
    return;
  }

  // Network-first for public read-only snapshot & events (skip caching 304/non-200)
  if (isPublicCacheableData(request)) {
    event.respondWith(
      fetch(request)
        .then((resp) => {
          if (resp.status === 200) {
            const copy = resp.clone();
            caches.open(DATA_CACHE).then((cache) => cache.put(request, copy)).catch(() => {});
          }
          return resp;
        })
        .catch(async () => {
          const cached = await caches.match(url.pathname + url.search);
          if (cached) {
            const headers = new Headers(cached.headers);
            headers.set("X-ResetRelay-Cached", "1");
            return new Response(cached.body, { status: cached.status, statusText: cached.statusText, headers });
          }
          return new Response(JSON.stringify({ error: "Offline and no cached data available" }), {
            status: 503,
            headers: { "Content-Type": "application/json; charset=utf-8" },
          });
        })
    );
    return;
  }

  // Other API paths (e.g., health, capabilities): network only
  if (url.pathname.startsWith("/api/")) {
    return;
  }

  // Static assets: stale-while-revalidate for fast loads without sticking on old versions
  event.respondWith(
    caches.match(request).then((cached) => {
      const network = fetch(request)
        .then((resp) => {
          if (resp.status === 200) {
            const copy = resp.clone();
            caches.open(STATIC_CACHE).then((cache) => cache.put(request, copy)).catch(() => {});
          }
          return resp;
        })
        .catch(() => cached);
      return cached || network;
    })
  );
});

self.addEventListener("push", (event) => {
  let payload = {
    title: "ResetRelay",
    body: "A Codex reset update is available.",
    url: "/#overview",
    category: "update",
  };
  try {
    if (event.data) {
      const parsed = event.data.json();
      if (parsed && typeof parsed === "object") {
        payload = {
          title: typeof parsed.title === "string" ? parsed.title : payload.title,
          body: typeof parsed.body === "string" ? parsed.body : payload.body,
          url: typeof parsed.url === "string" ? parsed.url : payload.url,
          category: typeof parsed.category === "string" ? parsed.category : payload.category,
        };
      }
    }
  } catch {
    // Ignore malformed push payloads and fall back to generic message
  }

  event.waitUntil(
    self.registration.showNotification(payload.title, {
      body: payload.body,
      icon: "/icons/icon-192.png",
      badge: "/icons/icon-192.png",
      tag: `resetrelay-${payload.category}`,
      renotify: false,
      data: { url: payload.url, category: payload.category },
    })
  );
});

self.addEventListener("notificationclick", (event) => {
  event.notification.close();
  const rawUrl = event.notification.data && typeof event.notification.data.url === "string"
    ? event.notification.data.url
    : "/#overview";

  const isLocalRoute = rawUrl.startsWith("/#") || rawUrl === "/";
  const targetUrl = isLocalRoute ? new URL(rawUrl, self.location.origin).toString() : rawUrl;
  const openLocalApp = isLocalRoute ? targetUrl : new URL("/#overview", self.location.origin).toString();

  event.waitUntil(
    self.clients.matchAll({ type: "window", includeUncontrolled: true }).then((clients) => {
      for (const client of clients) {
        if (new URL(client.url).origin === self.location.origin && "focus" in client) {
          if (isLocalRoute && "navigate" in client) {
            client.navigate(openLocalApp).catch(() => {});
          }
          return client.focus();
        }
      }
      if (self.clients.openWindow) {
        return self.clients.openWindow(isLocalRoute ? openLocalApp : targetUrl);
      }
      return undefined;
    })
  );
});
