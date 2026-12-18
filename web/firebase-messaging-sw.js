// Zero-plaintext background Web Push handler for Secure Chat.
// Incoming FCM data payloads contain only `{ type, conversation_id, message_id }`
// — never message text or sender previews.

self.addEventListener('push', function (event) {
  let data = {};
  try {
    const payload = event.data ? event.data.json() : {};
    data = payload.data || payload || {};
  } catch (_) {
    data = {};
  }

  const conversationId = data.conversation_id || '';
  const isIncomingCall = data.type === 'incoming_call';
  const callId = data.call_id || '';
  event.waitUntil(
    self.registration.showNotification('Secure Chat', {
      body: isIncomingCall
          ? 'Incoming encrypted call. Open to answer.'
          : 'New encrypted message. Open to decrypt.',
      icon: '/icons/Icon-192.png',
      tag: isIncomingCall
          ? (callId || 'incoming-call')
          : (conversationId || 'encrypted-message'),
      data: {
        type: data.type || 'new_encrypted_message',
        conversation_id: conversationId,
        call_id: callId,
      },
    }),
  );
});

self.addEventListener('notificationclick', function (event) {
  event.notification.close();
  event.waitUntil(
    clients.matchAll({ type: 'window', includeUncontrolled: true }).then(
      function (clientList) {
        for (const client of clientList) {
          if ('focus' in client) {
            return client.focus();
          }
        }
        if (clients.openWindow) {
          return clients.openWindow('/');
        }
      },
    ),
  );
});
