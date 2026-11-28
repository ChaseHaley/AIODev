self.addEventListener('install', (event) => {
  self.skipWaiting();
});

self.addEventListener('activate', (event) => {
  event.waitUntil(self.clients.claim());
});

self.addEventListener('push', (event) => {
  let payload = { title: 'AIODev', body: 'An agent needs your attention.', pane: 0, tag: 'aiodev' };
  if (event.data) {
    try {
      payload = Object.assign(payload, event.data.json());
    } catch (_) {
      payload.body = event.data.text() || payload.body;
    }
  }
  const options = {
    body: payload.body,
    icon: '/icon.png',
    badge: '/icon.png',
    tag: payload.tag || ('pane-' + (payload.pane || 0)),
    renotify: true,
    data: { pane: payload.pane || 0 }
  };
  event.waitUntil(self.registration.showNotification(payload.title || 'AIODev', options));
});

self.addEventListener('notificationclick', (event) => {
  event.notification.close();
  const pane = event.notification.data && event.notification.data.pane ? event.notification.data.pane : 0;
  const targetUrl = pane ? ('/#pane=' + pane) : '/';
  event.waitUntil(
    self.clients.matchAll({ type: 'window', includeUncontrolled: true }).then((list) => {
      for (const client of list) {
        if ('focus' in client) {
          client.postMessage({ type: 'open_pane', pane });
          return client.focus();
        }
      }
      if (self.clients.openWindow) {
        return self.clients.openWindow(targetUrl);
      }
    })
  );
});
