import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/errors/app_failure.dart';
import '../../../core/utils/uuid_v4.dart';
import '../../crypto/data/device_key_service.dart';
import '../../crypto/data/key_verification_service.dart';
import '../../crypto/data/signal_protocol_service.dart';
import '../../crypto/data/storage/secure_signal_store.dart';
import '../../crypto/domain/signal_decrypted_payload.dart';
import '../../media/data/encrypted_media_repository.dart';
import '../domain/decrypted_message.dart';
import '../domain/raw_ciphertext_record.dart';
import 'local_message_cache.dart';
import 'offline_outbox_queue.dart';

class MessageRepository {
  MessageRepository(
    this._client, {
    DeviceKeyService? deviceKeyService,
    SignalProtocolService? signalService,
    LocalMessageCache? messageCache,
    OfflineOutboxQueue? outboxQueue,
    this.keyVerificationService,
    this.isOnlineCheck,
  })  : _deviceKeyService = deviceKeyService ?? DeviceKeyService(_client),
        _signalService = signalService ?? SignalProtocolService(_client),
        _explicitCache = messageCache,
        _explicitOutbox = outboxQueue;

  final SupabaseClient _client;
  final DeviceKeyService _deviceKeyService;
  final SignalProtocolService _signalService;
  final LocalMessageCache? _explicitCache;
  final OfflineOutboxQueue? _explicitOutbox;
  final KeyVerificationService? keyVerificationService;
  final Future<bool> Function()? isOnlineCheck;

  final Map<String, int> _deviceSignalIdCache = {};
  bool _sendReadReceipts = true;
  bool _showTypingIndicators = true;
  bool _privacyLoaded = false;

  Future<void> refreshPrivacyFlags() async {
    final uid = currentUserId;
    if (uid == null) return;
    try {
      final row = await _client
          .from('profiles')
          .select('send_read_receipts, show_typing_indicators')
          .eq('id', uid)
          .maybeSingle();
      if (row != null) {
        _sendReadReceipts = (row['send_read_receipts'] as bool?) ?? true;
        _showTypingIndicators = (row['show_typing_indicators'] as bool?) ?? true;
      }
      _privacyLoaded = true;
    } catch (_) {}
  }

  void setPrivacyFlags({
    required bool sendReadReceipts,
    required bool showTypingIndicators,
  }) {
    _sendReadReceipts = sendReadReceipts;
    _showTypingIndicators = showTypingIndicators;
    _privacyLoaded = true;
  }

  String? get currentUserId => _client.auth.currentUser?.id;

  LocalMessageCache _cacheFor(String userId) =>
      _explicitCache ?? LocalMessageCache(userId: userId);

  OfflineOutboxQueue? outboxQueueForCurrentUser() {
    final uid = currentUserId;
    if (uid == null) return null;
    return _explicitOutbox ?? OfflineOutboxQueue(userId: uid);
  }

  Future<bool> _isOnline() async {
    final override = isOnlineCheck;
    if (override != null) return override();
    try {
      final results = await Connectivity().checkConnectivity();
      return results.any((r) => r != ConnectivityResult.none);
    } catch (_) {
      return true;
    }
  }

  static bool isTransientNetworkError(Object error) {
    if (error is TimeoutException || error is AuthRetryableFetchException) {
      return true;
    }
    final msg = error.toString().toLowerCase();
    return msg.contains('socketexception') ||
        msg.contains('clientexception') ||
        msg.contains('failed host lookup') ||
        msg.contains('failed to fetch') ||
        msg.contains('xmlhttprequest') ||
        msg.contains('networkerror') ||
        msg.contains('connection refused') ||
        msg.contains('connection reset') ||
        msg.contains('network is unreachable') ||
        msg.contains('timed out');
  }

  Future<List<DecryptedMessage>> loadCachedMessages(
    String conversationId,
  ) async {
    final uid = currentUserId;
    if (uid == null) return const [];
    return _cacheFor(uid).loadMessages(conversationId);
  }

  /// Syncs new encrypted envelopes targeted at this device (text, replies,
  /// edits, deletes, reactions) and updates sender delivery/read ticks.
  Future<List<DecryptedMessage>> syncConversationMessages(
    String conversationId,
  ) async {
    final uid = currentUserId;
    if (uid == null) return const [];

    final status = await _deviceKeyService.ensureDeviceKeysRegistered();
    final store = _deviceKeyService.storeForUser(uid);
    await store.load();
    final cache = _cacheFor(uid);
    final cached = await cache.loadMessages(conversationId);
    final knownTextIds = cached.map((m) => m.messageId).toSet();
    final processedControlIds =
        await cache.loadProcessedControlIds(conversationId);

    try {
      final rows = await _client
          .from('message_ciphertexts')
          .select()
          .eq('conversation_id', conversationId)
          .eq('recipient_device_uuid', status.deviceUuid)
          .order('created_at', ascending: true);

      final records = (rows as List<dynamic>)
          .cast<Map<String, dynamic>>()
          .map(RawCiphertextRecord.fromMap)
          .where(
            (r) =>
                !knownTextIds.contains(r.messageId) &&
                !processedControlIds.contains(r.messageId),
          )
          .toList(growable: false);

      for (final record in records) {
        await _processIncomingRecord(
          uid: uid,
          store: store,
          cache: cache,
          record: record,
          markRead: true,
        );
      }

      await _syncSenderReceipts(
        uid: uid,
        conversationId: conversationId,
        cache: cache,
      );

      await cache.markConversationRead(conversationId);
      return await cache.loadMessages(conversationId);
    } on PostgrestException catch (e) {
      throw AppFailure('Failed to sync encrypted messages: ${e.message}');
    }
  }

  /// Syncs pending incoming envelopes across all conversations so Chat List
  /// previews and unread badges update accurately.
  Future<void> syncAllPendingInbox() async {
    final uid = currentUserId;
    if (uid == null) return;

    final status = await _deviceKeyService.ensureDeviceKeysRegistered();
    final store = _deviceKeyService.storeForUser(uid);
    await store.load();
    final cache = _cacheFor(uid);

    try {
      final rows = await _client
          .from('message_ciphertexts')
          .select()
          .eq('recipient_device_uuid', status.deviceUuid)
          .isFilter('delivered_at', null)
          .order('created_at', ascending: true)
          .limit(100);

      for (final map
          in (rows as List<dynamic>).cast<Map<String, dynamic>>()) {
        final record = RawCiphertextRecord.fromMap(map);
        final existing = await cache.loadMessages(record.conversationId);
        final controls =
            await cache.loadProcessedControlIds(record.conversationId);
        if (existing.any((m) => m.messageId == record.messageId) ||
            controls.contains(record.messageId)) {
          continue;
        }
        await _processIncomingRecord(
          uid: uid,
          store: store,
          cache: cache,
          record: record,
          markRead: false,
        );
      }
    } catch (_) {
      // Non-fatal during list refresh; thread view can retry.
    }
  }

  Future<void> markConversationRead(String conversationId) async {
    final uid = currentUserId;
    if (uid == null) return;

    final cache = _cacheFor(uid);
    await cache.markConversationRead(conversationId);

    if (!_privacyLoaded) await refreshPrivacyFlags();
    if (!_sendReadReceipts) return;

    final nowIso = DateTime.now().toUtc().toIso8601String();
    try {
      await _client
          .from('message_ciphertexts')
          .update({'delivered_at': nowIso, 'read_at': nowIso})
          .eq('conversation_id', conversationId)
          .eq('recipient_user_id', uid)
          .isFilter('read_at', null);
    } catch (_) {
      // Best-effort read receipt update.
    }
  }

  Future<List<DecryptedMessage>> sendTextMessage({
    required String conversationId,
    required String text,
    String? replyToMessageId,
    String? replyToSnippet,
    String? replyToSenderId,
  }) async {
    final cleanText = text.trim();
    if (cleanText.isEmpty) {
      throw const AppFailure('Message cannot be empty.');
    }

    final uid = currentUserId;
    if (uid == null) {
      throw const AppFailure('Sign in before sending messages.');
    }

    final localId = generateUuidV4();
    final now = DateTime.now();
    final cache = _cacheFor(uid);
    final outbox = outboxQueueForCurrentUser()!;

    Future<List<DecryptedMessage>> queueOffline(String? reason) async {
      await outbox.enqueue(
        QueuedOutgoingAction(
          localMessageId: localId,
          conversationId: conversationId,
          actionType: OutgoingActionType.text,
          createdAt: now,
          nextRetryAt: now.add(OfflineOutboxQueue.backoffForAttempt(1)),
          text: cleanText,
          replyToMessageId: replyToMessageId,
          replyToSnippet: replyToSnippet,
          replyToSenderId: replyToSenderId,
          retryCount: 0,
          lastError: reason,
        ),
      );
      return await cache.saveMessage(
        DecryptedMessage(
          messageId: localId,
          conversationId: conversationId,
          senderId: uid,
          senderDeviceUuid: 'queued',
          body: cleanText,
          createdAt: now,
          isMine: true,
          deliveryStatus: MessageDeliveryStatus.queued,
          replyToMessageId: replyToMessageId,
          replyToSnippet: replyToSnippet,
          replyToSenderId: replyToSenderId,
        ),
      );
    }

    if (!await _isOnline()) {
      return await queueOffline('Offline — queued for retry');
    }

    try {
      final sentAt = now.toUtc();
      final result = await _sendEncryptedPayload(
        conversationId: conversationId,
        clientMsgIdOverride: localId,
        payload: {
          'v': 1,
          'type': 'text',
          'text': cleanText,
          'sentAt': sentAt.toIso8601String(),
          'replyToMessageId': ?replyToMessageId,
          'replyToSnippet': ?replyToSnippet,
          'replyToSenderId': ?replyToSenderId,
        },
      );

      final localMessage = DecryptedMessage(
        messageId: result.messageId,
        conversationId: conversationId,
        senderId: uid,
        senderDeviceUuid: result.senderDeviceUuid,
        body: cleanText,
        createdAt: result.createdAt,
        isMine: true,
        protocolType: result.firstProtocolType,
        deliveryStatus: MessageDeliveryStatus.sent,
        replyToMessageId: replyToMessageId,
        replyToSnippet: replyToSnippet,
        replyToSenderId: replyToSenderId,
      );

      return await cache.saveMessage(localMessage);
    } catch (e) {
      if (isTransientNetworkError(e)) {
        return await queueOffline('$e');
      }
      rethrow;
    }
  }

  Future<List<DecryptedMessage>> sendAttachmentMessage({
    required String conversationId,
    required ChatAttachment attachment,
    String caption = '',
    String? replyToMessageId,
    String? replyToSnippet,
    String? replyToSenderId,
  }) async {
    final uid = currentUserId;
    if (uid == null) {
      throw const AppFailure('Sign in before sending attachments.');
    }

    final cleanCaption = caption.trim();
    final sentAt = DateTime.now().toUtc();
    final result = await _sendEncryptedPayload(
      conversationId: conversationId,
      payload: {
        'v': 1,
        'type': 'text',
        'text': cleanCaption,
        'sentAt': sentAt.toIso8601String(),
        'attachment': attachment.toJson(),
        'replyToMessageId': ?replyToMessageId,
        'replyToSnippet': ?replyToSnippet,
        'replyToSenderId': ?replyToSenderId,
      },
    );

    final localMessage = DecryptedMessage(
      messageId: result.messageId,
      conversationId: conversationId,
      senderId: uid,
      senderDeviceUuid: result.senderDeviceUuid,
      body: cleanCaption,
      createdAt: result.createdAt,
      isMine: true,
      protocolType: result.firstProtocolType,
      deliveryStatus: MessageDeliveryStatus.sent,
      replyToMessageId: replyToMessageId,
      replyToSnippet: replyToSnippet,
      replyToSenderId: replyToSenderId,
      attachment: attachment,
    );

    return await _cacheFor(uid).saveMessage(localMessage);
  }

  Future<List<DecryptedMessage>> editMessage({
    required String conversationId,
    required String targetMessageId,
    required String newText,
  }) async {
    final clean = newText.trim();
    if (clean.isEmpty) {
      throw const AppFailure('Edited message cannot be empty.');
    }
    final uid = currentUserId;
    if (uid == null) {
      throw const AppFailure('Sign in before editing messages.');
    }

    final editedAt = DateTime.now().toUtc();
    final payload = {
      'v': 1,
      'type': 'edit',
      'targetMessageId': targetMessageId,
      'newText': clean,
      'editedAt': editedAt.toIso8601String(),
    };

    if (!await _isOnline()) {
      await outboxQueueForCurrentUser()!.enqueue(
        QueuedOutgoingAction(
          localMessageId: generateUuidV4(),
          conversationId: conversationId,
          actionType: OutgoingActionType.edit,
          createdAt: editedAt.toLocal(),
          nextRetryAt: DateTime.now().add(OfflineOutboxQueue.backoffForAttempt(1)),
          text: clean,
          targetMessageId: targetMessageId,
        ),
      );
    } else {
      try {
        await _sendEncryptedPayload(
          conversationId: conversationId,
          payload: payload,
        );
      } catch (e) {
        if (!isTransientNetworkError(e)) rethrow;
        await outboxQueueForCurrentUser()!.enqueue(
          QueuedOutgoingAction(
            localMessageId: generateUuidV4(),
            conversationId: conversationId,
            actionType: OutgoingActionType.edit,
            createdAt: editedAt.toLocal(),
            nextRetryAt:
                DateTime.now().add(OfflineOutboxQueue.backoffForAttempt(1)),
            text: clean,
            targetMessageId: targetMessageId,
            lastError: '$e',
          ),
        );
      }
    }

    return await _cacheFor(uid).applyEdit(
      conversationId: conversationId,
      targetMessageId: targetMessageId,
      actorUserId: uid,
      newText: clean,
      editedAt: editedAt.toLocal(),
    );
  }

  Future<List<DecryptedMessage>> deleteMessageForEveryone({
    required String conversationId,
    required String targetMessageId,
  }) async {
    final uid = currentUserId;
    if (uid == null) {
      throw const AppFailure('Sign in before deleting messages.');
    }

    final now = DateTime.now().toUtc();
    final payload = {
      'v': 1,
      'type': 'delete',
      'targetMessageId': targetMessageId,
      'deletedAt': now.toIso8601String(),
    };

    if (!await _isOnline()) {
      await outboxQueueForCurrentUser()!.enqueue(
        QueuedOutgoingAction(
          localMessageId: generateUuidV4(),
          conversationId: conversationId,
          actionType: OutgoingActionType.delete,
          createdAt: now.toLocal(),
          nextRetryAt: DateTime.now().add(OfflineOutboxQueue.backoffForAttempt(1)),
          targetMessageId: targetMessageId,
        ),
      );
    } else {
      try {
        await _sendEncryptedPayload(
          conversationId: conversationId,
          payload: payload,
        );
      } catch (e) {
        if (!isTransientNetworkError(e)) rethrow;
        await outboxQueueForCurrentUser()!.enqueue(
          QueuedOutgoingAction(
            localMessageId: generateUuidV4(),
            conversationId: conversationId,
            actionType: OutgoingActionType.delete,
            createdAt: now.toLocal(),
            nextRetryAt:
                DateTime.now().add(OfflineOutboxQueue.backoffForAttempt(1)),
            targetMessageId: targetMessageId,
            lastError: '$e',
          ),
        );
      }
    }

    return await _cacheFor(uid).applyDelete(
      conversationId: conversationId,
      targetMessageId: targetMessageId,
      actorUserId: uid,
    );
  }

  Future<List<DecryptedMessage>> deleteMessageForMe({
    required String conversationId,
    required String targetMessageId,
  }) async {
    final uid = currentUserId;
    if (uid == null) return const [];
    return await _cacheFor(uid).applyDelete(
      conversationId: conversationId,
      targetMessageId: targetMessageId,
      actorUserId: uid,
      allowAnySender: true,
    );
  }

  Future<List<DecryptedMessage>> toggleReaction({
    required String conversationId,
    required String targetMessageId,
    required String emoji,
  }) async {
    final uid = currentUserId;
    if (uid == null) {
      throw const AppFailure('Sign in before reacting.');
    }

    final cache = _cacheFor(uid);
    final existing = await cache.loadMessages(conversationId);
    final target = existing.where((m) => m.messageId == targetMessageId).firstOrNull;
    final alreadyReacted =
        target?.reactions[emoji]?.contains(uid) ?? false;
    final action = alreadyReacted ? 'remove' : 'add';

    final payload = {
      'v': 1,
      'type': 'reaction',
      'targetMessageId': targetMessageId,
      'emoji': emoji,
      'action': action,
    };

    if (!await _isOnline()) {
      await outboxQueueForCurrentUser()!.enqueue(
        QueuedOutgoingAction(
          localMessageId: generateUuidV4(),
          conversationId: conversationId,
          actionType: OutgoingActionType.reaction,
          createdAt: DateTime.now(),
          nextRetryAt: DateTime.now().add(OfflineOutboxQueue.backoffForAttempt(1)),
          targetMessageId: targetMessageId,
          emoji: emoji,
          reactionAction: action,
        ),
      );
    } else {
      try {
        await _sendEncryptedPayload(
          conversationId: conversationId,
          payload: payload,
        );
      } catch (e) {
        if (!isTransientNetworkError(e)) rethrow;
        await outboxQueueForCurrentUser()!.enqueue(
          QueuedOutgoingAction(
            localMessageId: generateUuidV4(),
            conversationId: conversationId,
            actionType: OutgoingActionType.reaction,
            createdAt: DateTime.now(),
            nextRetryAt:
                DateTime.now().add(OfflineOutboxQueue.backoffForAttempt(1)),
            targetMessageId: targetMessageId,
            emoji: emoji,
            reactionAction: action,
            lastError: '$e',
          ),
        );
      }
    }

    return await cache.applyReaction(
      conversationId: conversationId,
      targetMessageId: targetMessageId,
      reactorUserId: uid,
      emoji: emoji,
      action: action,
    );
  }

  /// Flushes queued offline messages/actions that are ready for retry.
  /// Returns the set of conversation IDs whose caches were updated.
  Future<Set<String>> flushPendingOutbox({bool force = false}) async {
    final uid = currentUserId;
    final outbox = outboxQueueForCurrentUser();
    if (uid == null || outbox == null) return const {};

    if (!await _isOnline()) return const {};

    final items = await outbox.loadAll();
    if (items.isEmpty) return const {};

    final cache = _cacheFor(uid);
    final updatedConversations = <String>{};
    final now = DateTime.now();

    for (final item in items) {
      if (!force && now.isBefore(item.nextRetryAt)) {
        continue;
      }

      try {
        switch (item.actionType) {
          case OutgoingActionType.text:
            final result = await _sendEncryptedPayload(
              conversationId: item.conversationId,
              clientMsgIdOverride: item.localMessageId,
              payload: {
                'v': 1,
                'type': 'text',
                'text': item.text ?? '',
                'sentAt': item.createdAt.toUtc().toIso8601String(),
                'replyToMessageId': ?item.replyToMessageId,
                'replyToSnippet': ?item.replyToSnippet,
                'replyToSenderId': ?item.replyToSenderId,
              },
            );
            await outbox.remove(item.localMessageId);
            await cache.replaceLocalMessage(
              conversationId: item.conversationId,
              localMessageId: item.localMessageId,
              replacement: DecryptedMessage(
                messageId: result.messageId,
                conversationId: item.conversationId,
                senderId: uid,
                senderDeviceUuid: result.senderDeviceUuid,
                body: item.text ?? '',
                createdAt: result.createdAt,
                isMine: true,
                protocolType: result.firstProtocolType,
                deliveryStatus: MessageDeliveryStatus.sent,
                replyToMessageId: item.replyToMessageId,
                replyToSnippet: item.replyToSnippet,
                replyToSenderId: item.replyToSenderId,
              ),
            );
            updatedConversations.add(item.conversationId);
            break;
          case OutgoingActionType.edit:
            await _sendEncryptedPayload(
              conversationId: item.conversationId,
              clientMsgIdOverride: item.localMessageId,
              payload: {
                'v': 1,
                'type': 'edit',
                'targetMessageId': item.targetMessageId,
                'newText': item.text ?? '',
                'editedAt': item.createdAt.toUtc().toIso8601String(),
              },
            );
            await outbox.remove(item.localMessageId);
            updatedConversations.add(item.conversationId);
            break;
          case OutgoingActionType.delete:
            await _sendEncryptedPayload(
              conversationId: item.conversationId,
              clientMsgIdOverride: item.localMessageId,
              payload: {
                'v': 1,
                'type': 'delete',
                'targetMessageId': item.targetMessageId,
                'deletedAt': item.createdAt.toUtc().toIso8601String(),
              },
            );
            await outbox.remove(item.localMessageId);
            updatedConversations.add(item.conversationId);
            break;
          case OutgoingActionType.reaction:
            await _sendEncryptedPayload(
              conversationId: item.conversationId,
              clientMsgIdOverride: item.localMessageId,
              payload: {
                'v': 1,
                'type': 'reaction',
                'targetMessageId': item.targetMessageId,
                'emoji': item.emoji,
                'action': item.reactionAction ?? 'add',
              },
            );
            await outbox.remove(item.localMessageId);
            updatedConversations.add(item.conversationId);
            break;
        }
      } catch (e) {
        if (isTransientNetworkError(e)) {
          final nextAttempt = item.retryCount + 1;
          await outbox.update(
            item.copyWith(
              retryCount: nextAttempt,
              nextRetryAt: DateTime.now()
                  .add(OfflineOutboxQueue.backoffForAttempt(nextAttempt)),
              lastError: '$e',
            ),
          );
          break; // Stop flushing remaining items while network is down.
        } else {
          await outbox.remove(item.localMessageId);
          if (item.actionType == OutgoingActionType.text) {
            await cache.updateDeliveryStatus(
              item.conversationId,
              item.localMessageId,
              MessageDeliveryStatus.failed,
            );
            updatedConversations.add(item.conversationId);
          }
        }
      }
    }

    return updatedConversations;
  }

  Future<List<DecryptedMessage>> searchLocalMessages({
    String? conversationId,
    required String query,
  }) async {
    final uid = currentUserId;
    if (uid == null) return const [];
    final cache = _cacheFor(uid);
    if (conversationId != null) {
      return cache.searchInConversation(conversationId, query);
    }
    return cache.searchAllCachedMessages(query);
  }

  Future<({String messageId, DateTime createdAt, String senderDeviceUuid, String firstProtocolType})>
      _sendEncryptedPayload({
    required String conversationId,
    required Map<String, dynamic> payload,
    String? clientMsgIdOverride,
  }) async {
    final uid = currentUserId!;
    final status = await _deviceKeyService.ensureDeviceKeysRegistered();
    final store = _deviceKeyService.storeForUser(uid);
    await store.load();

    final convRow = await _client
        .from('conversations')
        .select('is_group, sender_key_epoch')
        .eq('id', conversationId)
        .single();
    final isGroup = (convRow['is_group'] as bool?) ?? false;
    final senderKeyEpoch = (convRow['sender_key_epoch'] as int?) ?? 1;

    final memberRows = await _client
        .from('conversation_members')
        .select('user_id')
        .eq('conversation_id', conversationId);

    final memberIds = (memberRows as List<dynamic>)
        .cast<Map<String, dynamic>>()
        .map((r) => r['user_id'] as String)
        .toList(growable: false);

    if (memberIds.isEmpty) {
      throw const AppFailure('No conversation members found.');
    }

    final verifier = keyVerificationService;
    if (verifier != null) {
      for (final peerUid in memberIds) {
        if (peerUid == uid) continue;
        await verifier.assertTrustedBeforeSend(peerUid);
      }
    }

    final deviceRows = await _client
        .from('devices')
        .select('id, user_id, signal_device_id')
        .inFilter('user_id', memberIds)
        .isFilter('revoked_at', null);

    final targets = (deviceRows as List<dynamic>)
        .cast<Map<String, dynamic>>()
        .where((d) => d['id'] != status.deviceUuid)
        .map(
          (d) => RemoteDeviceTarget(
            deviceUuid: d['id'] as String,
            userId: d['user_id'] as String,
            signalDeviceId: d['signal_device_id'] as int,
          ),
        )
        .toList(growable: false);

    List<EncryptedEnvelope> envelopes;
    if (isGroup) {
      final batch = await _signalService.encryptGroupPayload(
        store: store,
        conversationId: conversationId,
        senderKeyEpoch: senderKeyEpoch,
        senderUserId: uid,
        senderSignalDeviceId: status.signalDeviceId,
        targets: targets,
        payload: payload,
      );

      if (batch.distributionEnvelopes.isNotEmpty) {
        try {
          await _client.rpc(
            'send_encrypted_message',
            params: {
              'p_conversation_id': conversationId,
              'p_sender_device_uuid': status.deviceUuid,
              'p_client_msg_id': generateUuidV4(),
              'p_envelopes': batch.distributionEnvelopes
                  .map((e) => e.toRpcJson())
                  .toList(),
            },
          );
          await store.markTargetsDistributed(
            batch.groupEpochKey,
            batch.newlyDistributedDeviceUuids,
          );
        } on PostgrestException catch (e) {
          throw AppFailure('Failed to distribute sender key: ${e.message}');
        }
      }
      envelopes = batch.groupEnvelopes;
    } else {
      envelopes = await _signalService.encryptPayload(
        store: store,
        targets: targets,
        payload: payload,
      );
    }

    final clientMsgId = clientMsgIdOverride ?? generateUuidV4();
    try {
      final rpcResult = await _client.rpc(
        'send_encrypted_message',
        params: {
          'p_conversation_id': conversationId,
          'p_sender_device_uuid': status.deviceUuid,
          'p_client_msg_id': clientMsgId,
          'p_envelopes': envelopes.map((e) => e.toRpcJson()).toList(),
        },
      );

      final resultList =
          (rpcResult as List<dynamic>).cast<Map<String, dynamic>>();
      final row = resultList.first;
      return (
        messageId: row['message_id'] as String,
        createdAt: DateTime.parse(row['created_at'] as String).toLocal(),
        senderDeviceUuid: status.deviceUuid,
        firstProtocolType:
            envelopes.isEmpty ? 'local' : envelopes.first.protocolType,
      );
    } on PostgrestException catch (e) {
      throw AppFailure('Failed to send encrypted message: ${e.message}');
    }
  }

  /// Subscribes to real-time encrypted envelopes, delivery/read receipt updates,
  /// and ephemeral typing broadcasts for [conversationId].
  RealtimeChannel subscribeToConversation({
    required String conversationId,
    required void Function(List<DecryptedMessage> messages) onUpdated,
    void Function(bool isPeerTyping)? onPeerTyping,
    void Function(String error)? onError,
  }) {
    final channel = _client.channel('chat:$conversationId');

    channel
        .onPostgresChanges(
          event: PostgresChangeEvent.insert,
          schema: 'public',
          table: 'message_ciphertexts',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'conversation_id',
            value: conversationId,
          ),
          callback: (payload) async {
            try {
              final uid = currentUserId;
              if (uid == null) return;
              final status =
                  await _deviceKeyService.ensureDeviceKeysRegistered();
              final record = RawCiphertextRecord.fromMap(payload.newRecord);
              if (record.recipientDeviceUuid != status.deviceUuid) return;

              final cache = _cacheFor(uid);
              final existing = await cache.loadMessages(conversationId);
              final controls =
                  await cache.loadProcessedControlIds(conversationId);
              if (existing.any((m) => m.messageId == record.messageId) ||
                  controls.contains(record.messageId)) {
                return;
              }

              final store = _deviceKeyService.storeForUser(uid);
              await store.load();
              final updated = await _processIncomingRecord(
                uid: uid,
                store: store,
                cache: cache,
                record: record,
                markRead: true,
              );
              onUpdated(updated);
            } catch (e) {
              onError?.call('$e');
            }
          },
        )
        .onPostgresChanges(
          event: PostgresChangeEvent.update,
          schema: 'public',
          table: 'message_ciphertexts',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'conversation_id',
            value: conversationId,
          ),
          callback: (payload) async {
            try {
              final uid = currentUserId;
              if (uid == null) return;
              final record = RawCiphertextRecord.fromMap(payload.newRecord);
              if (record.senderId != uid) return;

              final nextStatus = record.readAt != null
                  ? MessageDeliveryStatus.read
                  : record.deliveredAt != null
                      ? MessageDeliveryStatus.delivered
                      : MessageDeliveryStatus.sent;

              final updated = await _cacheFor(uid).updateDeliveryStatus(
                conversationId,
                record.messageId,
                nextStatus,
              );
              onUpdated(updated);
            } catch (_) {
              // Ignore malformed receipt updates.
            }
          },
        )
        .onBroadcast(
          event: 'typing',
          callback: (payload) {
            final uid = currentUserId;
            final senderUid = payload['user_id'];
            final isTyping = payload['is_typing'] == true;
            if (uid != null && senderUid is String && senderUid != uid) {
              onPeerTyping?.call(isTyping);
            }
          },
        )
        .subscribe();

    return channel;
  }

  Future<void> sendTypingSignal(RealtimeChannel? channel, bool isTyping) async {
    final uid = currentUserId;
    if (channel == null || uid == null) return;
    if (!_privacyLoaded) await refreshPrivacyFlags();
    if (!_showTypingIndicators) return;
    try {
      await channel.sendBroadcastMessage(
        event: 'typing',
        payload: {'user_id': uid, 'is_typing': isTyping},
      );
    } catch (_) {
      // Ephemeral typing broadcast is best-effort.
    }
  }

  /// Subscribes to all incoming ciphertexts for the signed-in user so the
  /// Chat List refreshes previews and unread counts in real time.
  RealtimeChannel subscribeToInbox({
    required void Function() onIncomingEnvelope,
  }) {
    final uid = currentUserId;
    final channel = _client.channel('inbox:${uid ?? 'anon'}');
    if (uid == null) return channel;

    channel
        .onPostgresChanges(
          event: PostgresChangeEvent.insert,
          schema: 'public',
          table: 'message_ciphertexts',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'recipient_user_id',
            value: uid,
          ),
          callback: (_) => onIncomingEnvelope(),
        )
        .subscribe();

    return channel;
  }

  Future<void> unsubscribeChannel(RealtimeChannel? channel) async {
    if (channel != null) {
      await _client.removeChannel(channel);
    }
  }

  Future<List<RawCiphertextRecord>> fetchRawCiphertextRows(
    String conversationId, {
    int limit = 25,
  }) async {
    try {
      final rows = await _client
          .from('message_ciphertexts')
          .select()
          .eq('conversation_id', conversationId)
          .order('created_at', ascending: false)
          .limit(limit);

      return (rows as List<dynamic>)
          .cast<Map<String, dynamic>>()
          .map(RawCiphertextRecord.fromMap)
          .toList(growable: false);
    } on PostgrestException catch (e) {
      throw AppFailure('Failed to inspect database rows: ${e.message}');
    }
  }

  Future<List<DecryptedMessage>> _processIncomingRecord({
    required String uid,
    required SecureSignalStore store,
    required LocalMessageCache cache,
    required RawCiphertextRecord record,
    required bool markRead,
  }) async {
    SignalDecryptedPayload? payload;
    String? failureText;
    try {
      final senderSignalId =
          await _resolveSignalDeviceId(record.senderDeviceUuid);
      payload = await _signalService.decryptPayload(
        store: store,
        conversationId: record.conversationId,
        senderUserId: record.senderId,
        senderSignalDeviceId: senderSignalId,
        protocolType: record.protocolType,
        ciphertextBase64: record.ciphertext,
      );
    } catch (e) {
      failureText = '[Unable to decrypt message on this device: $e]';
    }

    // Mark delivered/read receipt on server (respecting send_read_receipts).
    if (!_privacyLoaded) await refreshPrivacyFlags();
    final nowIso = DateTime.now().toUtc().toIso8601String();
    try {
      await _client
          .from('message_ciphertexts')
          .update({
            'delivered_at': nowIso,
            if (markRead && _sendReadReceipts) 'read_at': nowIso,
          })
          .eq('id', record.id)
          .eq('recipient_user_id', uid);
    } catch (_) {
      // Best-effort receipt update.
    }

    if (payload == null) {
      return await cache.saveMessage(
        DecryptedMessage(
          messageId: record.messageId,
          conversationId: record.conversationId,
          senderId: record.senderId,
          senderDeviceUuid: record.senderDeviceUuid,
          body: failureText!,
          createdAt: record.createdAt,
          isMine: record.senderId == uid,
          protocolType: record.protocolType,
          decryptionError: true,
        ),
        incrementUnread: !markRead && record.senderId != uid,
      );
    }

    switch (payload.type) {
      case SignalPayloadType.senderKeyDistribution:
        final groupId = payload.groupId;
        if (groupId != null &&
            groupId.startsWith('${record.conversationId}:') &&
            payload.distributionBase64 != null) {
          final senderSignalId =
              await _resolveSignalDeviceId(record.senderDeviceUuid);
          await _signalService.processSenderKeyDistribution(
            store: store,
            groupId: groupId,
            senderUserId: record.senderId,
            senderSignalDeviceId: senderSignalId,
            distributionBase64: payload.distributionBase64!,
          );
          await cache.markControlProcessed(
            record.conversationId,
            record.messageId,
          );
        }
        return await cache.loadMessages(record.conversationId);
      case SignalPayloadType.text:
        ChatAttachment? validatedAttachment = payload.attachment;
        if (validatedAttachment != null) {
          try {
            EncryptedMediaRepository.validateStoragePath(
              validatedAttachment.storagePath,
              expectedConversationId: record.conversationId,
            );
          } catch (_) {
            validatedAttachment = null;
          }
        }
        return await cache.saveMessage(
          DecryptedMessage(
            messageId: record.messageId,
            conversationId: record.conversationId,
            senderId: record.senderId,
            senderDeviceUuid: record.senderDeviceUuid,
            body: payload.text,
            createdAt: record.createdAt,
            isMine: record.senderId == uid,
            protocolType: record.protocolType,
            replyToMessageId: payload.replyToMessageId,
            replyToSnippet: payload.replyToSnippet,
            replyToSenderId: payload.replyToSenderId,
            attachment: validatedAttachment,
          ),
          incrementUnread: !markRead && record.senderId != uid,
        );
      case SignalPayloadType.edit:
        if (payload.targetMessageId != null && payload.newText != null) {
          return await cache.applyEdit(
            conversationId: record.conversationId,
            targetMessageId: payload.targetMessageId!,
            actorUserId: record.senderId,
            newText: payload.newText!,
            editedAt: payload.editedAt ?? record.createdAt,
            controlMessageId: record.messageId,
          );
        }
        return await cache.loadMessages(record.conversationId);
      case SignalPayloadType.delete:
        if (payload.targetMessageId != null) {
          return await cache.applyDelete(
            conversationId: record.conversationId,
            targetMessageId: payload.targetMessageId!,
            actorUserId: record.senderId,
            controlMessageId: record.messageId,
          );
        }
        return await cache.loadMessages(record.conversationId);
      case SignalPayloadType.reaction:
        if (payload.targetMessageId != null && payload.emoji != null) {
          return await cache.applyReaction(
            conversationId: record.conversationId,
            targetMessageId: payload.targetMessageId!,
            reactorUserId: record.senderId,
            emoji: payload.emoji!,
            action: payload.reactionAction ?? 'add',
            controlMessageId: record.messageId,
          );
        }
        return await cache.loadMessages(record.conversationId);
      case SignalPayloadType.callSignal:
        return await cache.loadMessages(record.conversationId);
    }
  }

  Future<void> _syncSenderReceipts({
    required String uid,
    required String conversationId,
    required LocalMessageCache cache,
  }) async {
    try {
      final rows = await _client
          .from('message_ciphertexts')
          .select('message_id, delivered_at, read_at')
          .eq('conversation_id', conversationId)
          .eq('sender_id', uid);

      final statusByMessage = <String, MessageDeliveryStatus>{};
      for (final row in (rows as List<dynamic>).cast<Map<String, dynamic>>()) {
        final msgId = row['message_id'] as String;
        final next = row['read_at'] != null
            ? MessageDeliveryStatus.read
            : row['delivered_at'] != null
                ? MessageDeliveryStatus.delivered
                : MessageDeliveryStatus.sent;
        final prev = statusByMessage[msgId];
        if (prev == null || next.index > prev.index) {
          statusByMessage[msgId] = next;
        }
      }

      for (final entry in statusByMessage.entries) {
        await cache.updateDeliveryStatus(
          conversationId,
          entry.key,
          entry.value,
        );
      }
    } catch (_) {
      // Non-fatal receipt sync.
    }
  }

  Future<int> _resolveSignalDeviceId(String deviceUuid) async {
    final cached = _deviceSignalIdCache[deviceUuid];
    if (cached != null) return cached;

    final row = await _client
        .from('devices')
        .select('signal_device_id')
        .eq('id', deviceUuid)
        .single();
    final signalId = row['signal_device_id'] as int;
    _deviceSignalIdCache[deviceUuid] = signalId;
    return signalId;
  }
}
