import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:chat_app/features/chat/data/local_message_cache.dart';
import 'package:chat_app/features/chat/data/message_repository.dart';
import 'package:chat_app/features/chat/data/offline_outbox_queue.dart';
import 'package:chat_app/features/chat/data/outbox_sync_service.dart';
import 'package:chat_app/features/chat/domain/decrypted_message.dart';
import 'package:chat_app/features/chat/presentation/widgets/message_bubble.dart';
import 'package:chat_app/features/crypto/data/storage/key_value_store.dart';
import 'package:chat_app/features/notifications/data/fcm_service.dart';

class _MemKv implements SecureKeyValueStore {
  final Map<String, String> map = {};

  @override
  Future<void> delete(String key) async => map.remove(key);

  @override
  Future<String?> read(String key) async => map[key];

  @override
  Future<void> write(String key, String value) async => map[key] = value;
}

class _FakeOfflineAwareMessageRepo implements MessageRepository {
  _FakeOfflineAwareMessageRepo({
    required this.uid,
    required this.cache,
    required this.outbox,
    required this.isOnlineFn,
  });

  final String uid;
  final LocalMessageCache cache;
  final OfflineOutboxQueue outbox;
  final bool Function() isOnlineFn;

  int serverSendCalls = 0;

  @override
  String? get currentUserId => uid;

  @override
  OfflineOutboxQueue? outboxQueueForCurrentUser() => outbox;

  @override
  Future<List<DecryptedMessage>> sendTextMessage({
    required String conversationId,
    required String text,
    String? replyToMessageId,
    String? replyToSnippet,
    String? replyToSenderId,
  }) async {
    final now = DateTime.now();
    const localId = 'local-queued-1';
    if (!isOnlineFn()) {
      await outbox.enqueue(
        QueuedOutgoingAction(
          localMessageId: localId,
          conversationId: conversationId,
          actionType: OutgoingActionType.text,
          createdAt: now,
          nextRetryAt: now.add(OfflineOutboxQueue.backoffForAttempt(1)),
          text: text,
        ),
      );
      return cache.saveMessage(
        DecryptedMessage(
          messageId: localId,
          conversationId: conversationId,
          senderId: uid,
          senderDeviceUuid: 'queued',
          body: text,
          createdAt: now,
          isMine: true,
          deliveryStatus: MessageDeliveryStatus.queued,
        ),
      );
    }

    serverSendCalls++;
    return cache.saveMessage(
      DecryptedMessage(
        messageId: 'server-msg-$serverSendCalls',
        conversationId: conversationId,
        senderId: uid,
        senderDeviceUuid: 'dev-1',
        body: text,
        createdAt: now,
        isMine: true,
        deliveryStatus: MessageDeliveryStatus.sent,
      ),
    );
  }

  @override
  Future<Set<String>> flushPendingOutbox({bool force = false}) async {
    if (!isOnlineFn()) return const {};
    final items = await outbox.loadAll();
    if (items.isEmpty) return const {};

    final updated = <String>{};
    for (final item in items) {
      serverSendCalls++;
      await outbox.remove(item.localMessageId);
      await cache.replaceLocalMessage(
        conversationId: item.conversationId,
        localMessageId: item.localMessageId,
        replacement: DecryptedMessage(
          messageId: 'server-msg-$serverSendCalls',
          conversationId: item.conversationId,
          senderId: uid,
          senderDeviceUuid: 'dev-1',
          body: item.text ?? '',
          createdAt: item.createdAt,
          isMine: true,
          deliveryStatus: MessageDeliveryStatus.sent,
        ),
      );
      updated.add(item.conversationId);
    }
    return updated;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('FcmService.buildZeroPlaintextWakeupPayload includes zero message text', () {
    final payload = FcmService.buildZeroPlaintextWakeupPayload(
      conversationId: 'conv-123',
      messageId: 'msg-456',
    );

    expect(payload['type'], 'new_encrypted_message');
    expect(payload['conversation_id'], 'conv-123');
    expect(payload['message_id'], 'msg-456');
    expect(payload.containsKey('body'), isFalse);
    expect(payload.containsKey('text'), isFalse);
    expect(payload.containsKey('preview'), isFalse);
    expect(payload.containsKey('title'), isFalse);
  });

  test('OfflineOutboxQueue persists queued items and computes exponential backoff',
      () async {
    final kv = _MemKv();
    final queue = OfflineOutboxQueue(userId: 'alice', storage: kv);

    await queue.enqueue(
      QueuedOutgoingAction(
        localMessageId: 'local-1',
        conversationId: 'conv-1',
        actionType: OutgoingActionType.text,
        createdAt: DateTime.utc(2026, 12, 18, 1, 0),
        nextRetryAt: DateTime.utc(2026, 12, 18, 1, 0, 5),
        text: 'Queued while offline',
      ),
    );

    final reloaded = OfflineOutboxQueue(userId: 'alice', storage: kv);
    final items = await reloaded.loadAll();
    expect(items.length, 1);
    expect(items.first.text, 'Queued while offline');

    expect(OfflineOutboxQueue.backoffForAttempt(1).inSeconds, 5);
    expect(OfflineOutboxQueue.backoffForAttempt(2).inSeconds, 15);
    expect(OfflineOutboxQueue.backoffForAttempt(3).inSeconds, 30);
    expect(OfflineOutboxQueue.backoffForAttempt(4).inSeconds, 60);
  });

  test('Queued offline message automatically flushes and upgrades to sent when back online',
      () async {
    final kv = _MemKv();
    final cache = LocalMessageCache(userId: 'alice', storage: kv);
    final outbox = OfflineOutboxQueue(userId: 'alice', storage: kv);
    var online = false;

    final repo = _FakeOfflineAwareMessageRepo(
      uid: 'alice',
      cache: cache,
      outbox: outbox,
      isOnlineFn: () => online,
    );
    final syncService = OutboxSyncService(messageRepository: repo);

    final queuedMsgs = await repo.sendTextMessage(
      conversationId: 'conv-1',
      text: 'Offline hello',
    );
    expect(queuedMsgs.length, 1);
    expect(queuedMsgs.first.deliveryStatus, MessageDeliveryStatus.queued);
    expect((await outbox.loadAll()).length, 1);

    // Still offline -> flush does nothing.
    expect(await syncService.flushQueue(force: true), 0);

    // Reconnect -> flush sends & upgrades status to sent.
    online = true;
    final flushedEvents = <String>[];
    final sub = syncService.conversationFlushedStream.listen(flushedEvents.add);
    final flushedCount = await syncService.flushQueue(force: true);
    await Future<void>.delayed(Duration.zero);
    await sub.cancel();

    expect(flushedCount, 1);
    expect(flushedEvents, ['conv-1']);
    expect(await outbox.loadAll(), isEmpty);

    final finalMsgs = await cache.loadMessages('conv-1');
    expect(finalMsgs.length, 1);
    expect(finalMsgs.first.messageId, 'server-msg-1');
    expect(finalMsgs.first.deliveryStatus, MessageDeliveryStatus.sent);
  });

  test('MessageRepository.isTransientNetworkError detects network drops without dart:io',
      () {
    expect(
      MessageRepository.isTransientNetworkError(
        TimeoutException('Connection timed out'),
      ),
      isTrue,
    );
    expect(
      MessageRepository.isTransientNetworkError(
        Exception('ClientException: Failed to fetch'),
      ),
      isTrue,
    );
    expect(
      MessageRepository.isTransientNetworkError(
        Exception('Invalid argument'),
      ),
      isFalse,
    );
  });

  testWidgets('MessageBubble renders queued clock, failed error, sent check, and read double-check',
      (WidgetTester tester) async {
    final now = DateTime(2026, 12, 18, 1, 5);
    DecryptedMessage makeMsg(MessageDeliveryStatus status) => DecryptedMessage(
          messageId: 'm-${status.name}',
          conversationId: 'c1',
          senderId: 'alice',
          senderDeviceUuid: 'd1',
          body: 'Test ${status.name}',
          createdAt: now,
          isMine: true,
          deliveryStatus: status,
        );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              MessageBubble(message: makeMsg(MessageDeliveryStatus.queued), currentUserId: 'alice'),
              MessageBubble(message: makeMsg(MessageDeliveryStatus.failed), currentUserId: 'alice'),
              MessageBubble(message: makeMsg(MessageDeliveryStatus.sent), currentUserId: 'alice'),
              MessageBubble(message: makeMsg(MessageDeliveryStatus.read), currentUserId: 'alice'),
            ],
          ),
        ),
      ),
    );

    expect(find.byIcon(Icons.schedule), findsOneWidget);
    expect(find.byIcon(Icons.error_outline), findsOneWidget);
    expect(find.byIcon(Icons.check), findsOneWidget);
    expect(find.byIcon(Icons.done_all), findsOneWidget);
  });
}
