import 'dart:convert';

import '../../crypto/data/storage/key_value_store.dart';
import '../domain/decrypted_message.dart';

/// Encrypted on-device message cache backed by [SecureKeyValueStore]
/// (Android Keystore AES-GCM on Android; WebCrypto AES-GCM on Web).
/// Essential for Signal Double Ratchet forward secrecy because received messages
/// can only be decrypted once before their ephemeral message keys are erased.
class LocalMessageCache {
  LocalMessageCache({
    required this.userId,
    SecureKeyValueStore? storage,
  }) : _storage = storage ?? FlutterSecureStorageAdapter();

  final String userId;
  final SecureKeyValueStore _storage;

  static const int maxMessagesPerConversation = 200;
  static const int maxControlIdsPerConversation = 400;

  String _convKey(String conversationId) =>
      'chat_cache_v1:$userId:conv:$conversationId';
  String _controlsKey(String conversationId) =>
      'chat_cache_v1:$userId:ctrl:$conversationId';
  String get _previewsKey => 'chat_cache_v1:$userId:previews';

  Future<List<DecryptedMessage>> loadMessages(String conversationId) async {
    final raw = await _storage.read(_convKey(conversationId));
    if (raw == null || raw.isEmpty) return const [];
    final decoded = jsonDecode(raw) as List<dynamic>;
    final list = decoded
        .cast<Map<String, dynamic>>()
        .map(DecryptedMessage.fromJson)
        .toList();
    list.sort((a, b) => a.createdAt.compareTo(b.createdAt));
    return list;
  }

  Future<Set<String>> loadProcessedControlIds(String conversationId) async {
    final raw = await _storage.read(_controlsKey(conversationId));
    if (raw == null || raw.isEmpty) return <String>{};
    final decoded = (jsonDecode(raw) as List<dynamic>).cast<String>();
    return decoded.toSet();
  }

  Future<void> markControlProcessed(
    String conversationId,
    String controlMessageId,
  ) async {
    final ids = (await loadProcessedControlIds(conversationId)).toList();
    if (ids.contains(controlMessageId)) return;
    ids.add(controlMessageId);
    final trimmed = ids.length > maxControlIdsPerConversation
        ? ids.sublist(ids.length - maxControlIdsPerConversation)
        : ids;
    await _storage.write(_controlsKey(conversationId), jsonEncode(trimmed));
  }

  Future<List<DecryptedMessage>> saveMessage(
    DecryptedMessage message, {
    bool incrementUnread = false,
  }) {
    return saveMessages(
      message.conversationId,
      [message],
      incrementUnreadCount: incrementUnread ? 1 : 0,
    );
  }

  Future<List<DecryptedMessage>> saveMessages(
    String conversationId,
    List<DecryptedMessage> incoming, {
    int incrementUnreadCount = 0,
  }) async {
    if (incoming.isEmpty) return loadMessages(conversationId);

    final existing = await loadMessages(conversationId);
    final byId = <String, DecryptedMessage>{
      for (final m in existing) m.messageId: m,
    };

    for (final m in incoming) {
      byId[m.messageId] = m;
    }

    final merged = byId.values.toList()
      ..sort((a, b) => a.createdAt.compareTo(b.createdAt));

    final trimmed = merged.length > maxMessagesPerConversation
        ? merged.sublist(merged.length - maxMessagesPerConversation)
        : merged;

    await _persistConversation(
      conversationId,
      trimmed,
      incrementUnreadBy: incrementUnreadCount,
    );

    return trimmed;
  }

  Future<List<DecryptedMessage>> updateDeliveryStatus(
    String conversationId,
    String messageId,
    MessageDeliveryStatus status,
  ) async {
    final list = await loadMessages(conversationId);
    var changed = false;
    final updated = list.map((m) {
      if (m.messageId != messageId) return m;
      if (status != MessageDeliveryStatus.failed &&
          status.statusRank <= m.deliveryStatus.statusRank) {
        return m;
      }
      if (m.deliveryStatus == status) return m;
      changed = true;
      return m.copyWith(deliveryStatus: status);
    }).toList(growable: false);

    if (changed) {
      await _persistConversation(conversationId, updated);
    }
    return updated;
  }

  Future<List<DecryptedMessage>> replaceLocalMessage({
    required String conversationId,
    required String localMessageId,
    required DecryptedMessage replacement,
  }) async {
    final list = await loadMessages(conversationId);
    final updated = list
        .where((m) => m.messageId != localMessageId && m.messageId != replacement.messageId)
        .toList()
      ..add(replacement)
      ..sort((a, b) => a.createdAt.compareTo(b.createdAt));

    final trimmed = updated.length > maxMessagesPerConversation
        ? updated.sublist(updated.length - maxMessagesPerConversation)
        : updated;

    await _persistConversation(conversationId, trimmed, forceUpdatePreview: true);
    return trimmed;
  }

  Future<List<DecryptedMessage>> applyEdit({
    required String conversationId,
    required String targetMessageId,
    required String actorUserId,
    required String newText,
    required DateTime editedAt,
    String? controlMessageId,
  }) async {
    if (controlMessageId != null) {
      final processed = await loadProcessedControlIds(conversationId);
      if (processed.contains(controlMessageId)) {
        return loadMessages(conversationId);
      }
      await markControlProcessed(conversationId, controlMessageId);
    }

    final list = await loadMessages(conversationId);
    var changed = false;
    final updated = list.map((m) {
      if (m.messageId != targetMessageId) return m;
      if (m.senderId != actorUserId || m.isDeleted) return m;
      changed = true;
      return m.copyWith(body: newText, editedAt: editedAt);
    }).toList(growable: false);

    if (changed) {
      await _persistConversation(conversationId, updated, forceUpdatePreview: true);
    }
    return updated;
  }

  Future<List<DecryptedMessage>> applyDelete({
    required String conversationId,
    required String targetMessageId,
    required String actorUserId,
    bool allowAnySender = false,
    String? controlMessageId,
  }) async {
    if (controlMessageId != null) {
      final processed = await loadProcessedControlIds(conversationId);
      if (processed.contains(controlMessageId)) {
        return loadMessages(conversationId);
      }
      await markControlProcessed(conversationId, controlMessageId);
    }

    final list = await loadMessages(conversationId);
    var changed = false;
    final updated = list.map((m) {
      if (m.messageId != targetMessageId) return m;
      if (!allowAnySender && m.senderId != actorUserId) return m;
      changed = true;
      return m.copyWith(
        body: 'This message was deleted',
        isDeleted: true,
        reactions: const {},
        clearAttachment: true,
      );
    }).toList(growable: false);

    if (changed) {
      await _persistConversation(conversationId, updated, forceUpdatePreview: true);
    }
    return updated;
  }

  Future<List<DecryptedMessage>> applyReaction({
    required String conversationId,
    required String targetMessageId,
    required String reactorUserId,
    required String emoji,
    required String action,
    String? controlMessageId,
  }) async {
    if (controlMessageId != null) {
      final processed = await loadProcessedControlIds(conversationId);
      if (processed.contains(controlMessageId)) {
        return loadMessages(conversationId);
      }
      await markControlProcessed(conversationId, controlMessageId);
    }

    final list = await loadMessages(conversationId);
    var changed = false;
    final updated = list.map((m) {
      if (m.messageId != targetMessageId || m.isDeleted) return m;
      final nextReactions = <String, List<String>>{
        for (final entry in m.reactions.entries)
          entry.key: List<String>.from(entry.value),
      };
      final users = nextReactions.putIfAbsent(emoji, () => <String>[]);
      if (action == 'remove') {
        if (users.remove(reactorUserId)) changed = true;
        if (users.isEmpty) nextReactions.remove(emoji);
      } else {
        if (!users.contains(reactorUserId)) {
          users.add(reactorUserId);
          changed = true;
        }
      }
      if (!changed) return m;
      return m.copyWith(reactions: nextReactions);
    }).toList(growable: false);

    if (changed) {
      await _persistConversation(conversationId, updated);
    }
    return updated;
  }

  Future<void> markConversationRead(String conversationId) async {
    final current = Map<String, CachedConversationPreview>.from(
      await loadPreviews(),
    );
    final existing = current[conversationId];
    if (existing == null || existing.unreadCount == 0) return;
    current[conversationId] = existing.copyWith(unreadCount: 0);
    await _writePreviews(current);
  }

  Future<List<DecryptedMessage>> searchInConversation(
    String conversationId,
    String query,
  ) async {
    final clean = query.trim().toLowerCase();
    if (clean.isEmpty) return const [];
    final messages = await loadMessages(conversationId);
    return messages
        .where((m) => !m.isDeleted && m.body.toLowerCase().contains(clean))
        .toList(growable: false);
  }

  Future<List<DecryptedMessage>> searchAllCachedMessages(String query) async {
    final clean = query.trim().toLowerCase();
    if (clean.isEmpty) return const [];
    final previews = await loadPreviews();
    final matches = <DecryptedMessage>[];
    for (final convId in previews.keys) {
      final found = await searchInConversation(convId, clean);
      matches.addAll(found);
    }
    matches.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return matches;
  }

  Future<Map<String, CachedConversationPreview>> loadPreviews() async {
    final raw = await _storage.read(_previewsKey);
    if (raw == null || raw.isEmpty) return const {};
    final decoded = jsonDecode(raw) as Map<String, dynamic>;
    return {
      for (final entry in decoded.entries)
        entry.key: CachedConversationPreview.fromJson(
          entry.value as Map<String, dynamic>,
        ),
    };
  }

  Future<void> _persistConversation(
    String conversationId,
    List<DecryptedMessage> messages, {
    int incrementUnreadBy = 0,
    bool forceUpdatePreview = false,
  }) async {
    await _storage.write(
      _convKey(conversationId),
      jsonEncode(messages.map((m) => m.toJson()).toList(growable: false)),
    );

    if (messages.isEmpty) return;
    final latest = messages.last;
    final current = Map<String, CachedConversationPreview>.from(
      await loadPreviews(),
    );
    final existing = current[conversationId];
    final nextUnread = (existing?.unreadCount ?? 0) + incrementUnreadBy;

    if (!forceUpdatePreview &&
        existing != null &&
        existing.lastMessageAt.isAfter(latest.createdAt)) {
      if (incrementUnreadBy != 0) {
        current[conversationId] = existing.copyWith(unreadCount: nextUnread);
        await _writePreviews(current);
      }
      return;
    }

    current[conversationId] = CachedConversationPreview(
      conversationId: conversationId,
      lastMessageText: latest.previewText,
      lastMessageAt: latest.createdAt,
      isMine: latest.isMine,
      unreadCount: nextUnread,
    );
    await _writePreviews(current);
  }

  Future<void> _writePreviews(
    Map<String, CachedConversationPreview> previews,
  ) async {
    await _storage.write(
      _previewsKey,
      jsonEncode({
        for (final entry in previews.entries) entry.key: entry.value.toJson(),
      }),
    );
  }

  /// Erases all cached messages, control IDs, and previews for [userId].
  Future<void> clearAll() async {
    try {
      final previews = await loadPreviews();
      for (final convId in previews.keys) {
        await _storage.delete(_convKey(convId));
        await _storage.delete(_controlsKey(convId));
      }
    } catch (_) {}
    await _storage.delete(_previewsKey);
  }
}
