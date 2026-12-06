// The old web app's service worker: unregister itself so browsers stop
// serving the removed frontend from cache.
self.addEventListener('install', function () {
  self.skipWaiting();
});

self.addEventListener('activate', function (event) {
  event.waitUntil(
    self.registration.unregister().then(function () {
      return self.clients.matchAll().then(function (clients) {
        return Promise.all(clients.map(function (c) { return c.navigate(c.url); }));
      });
    })
  );
});
