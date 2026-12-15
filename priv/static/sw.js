const CACHE = "redus-pwa-v1"
const OFFLINE = "/pwa/offline.html"

self.addEventListener("install", event => {
  event.waitUntil(caches.open(CACHE).then(cache => cache.add(
    new Request(OFFLINE, {cache: "reload", credentials: "omit"})
  )).then(() => self.skipWaiting()))
})

self.addEventListener("activate", event => {
  event.waitUntil(
    caches.keys()
      .then(keys => Promise.all(keys
        .filter(key => key.startsWith("redus-pwa-") && key !== CACHE)
        .map(key => caches.delete(key))))
      .then(() => self.clients.claim())
  )
})

self.addEventListener("fetch", event => {
  const {request} = event
  if (request.method !== "GET" || request.mode !== "navigate" ||
      new URL(request.url).origin !== self.location.origin) return

  event.respondWith(fetch(request).catch(async () => (
    (await caches.match(OFFLINE, {cacheName: CACHE})) || Response.error()
  )))
})

self.addEventListener("push", event => {
  event.waitUntil(self.registration.showNotification("Redus", {
    body: "You have new messages.",
    icon: "/pwa/icon-192.png",
    tag: "redus-messages",
  }))
})

self.addEventListener("notificationclick", event => {
  event.notification.close()
  event.waitUntil((async () => {
    const url = new URL("/", self.location.origin).href
    const windows = await self.clients.matchAll({type: "window", includeUncontrolled: true})
    // Keep an admin panel, sign-up or password reset form open in its own window.
    const chat = windows.find(client => /^\/f\/[^/]+\/chat(?:\/|$)/.test(new URL(client.url).pathname))
    if (chat) {
      try {
        const client = await chat.navigate(url)
        if (client) return client.focus()
      } catch {
        // A window can close between matchAll and navigate.
      }
    }
    return self.clients.openWindow(url)
  })())
})
