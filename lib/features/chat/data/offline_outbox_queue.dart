import 'dart:convert';

import '../../crypto/data/storage/key_value_store.dart';

enum OutgoingActionType { text, edit, delete, reaction }

class QueuedOutgoingAction {
  const QueuedOutgoingAction({
    required this.localMessageId,
    required this.conversationId,
    required this.actionType,
    required this.createdAt,
    required this.nextRetryAt,
    this.text,
    this.targetMessageId,
    this.replyToMessageId,
    this.replyToSnippet,
    this.replyToSenderId,
    this.emoji,
    this.reactionAction,
    this.retryCount = 0,
    this.lastError,
  });

  final String localMessageId;
  final String conversationId;
  final OutgoingActionType actionType;
  final DateTime createdAt;
  final DateTime nextRetryAt;
  final String? text;
  final String? targetMessageId;
  final String? replyToMessageId;
  final String? replyToSnippet;
  final String? replyToSenderId;
  final String? emoji;
  final String? reactionAction;
  final int retryCount;
  final String? lastError;

  QueuedOutgoingAction copyWith({
    int? retryCount,
    DateTime? nextRetryAt,
    String? lastError,
  }) {
    return QueuedOutgoingAction(
      localMessageId: localMessageId,
      conversationId: conversationId,
      actionType: actionType,
      createdAt: createdAt,
      nextRetryAt: nextRetryAt ?? this.nextRetryAt,
      text: text,
      targetMessageId: targetMessageId,
      replyToMessageId: replyToMessageId,
      replyToSnippet: replyToSnippet,
      replyToSenderId: replyToSenderId,
      emoji: emoji,
      reactionAction: reactionAction,
      retryCount: retryCount ?? this.retryCount,
      lastError: lastError ?? this.lastError,
    );
  }

  Map<String, dynamic> toJson() => {
        'localMessageId': localMessageId,
        'conversationId': conversationId,
        'actionType': actionType.name,
        'createdAt': createdAt.toUtc().toIso8601String(),
        'nextRetryAt': nextRetryAt.toUtc().toIso8601String(),
        'text': text,
        'targetMessageId': targetMessageId,
        'replyToMessageId': replyToMessageId,
        'replyToSnippet': replyToSnippet,
        'replyToSenderId': replyToSenderId,
        'emoji': emoji,
        'reactionAction': reactionAction,
        'retryCount': retryCount,
        'lastError': lastError,
      };

  factory QueuedOutgoingAction.fromJson(Map<String, dynamic> json) {
    final rawType = (json['actionType'] as String?) ?? 'text';
    final type = OutgoingActionType.values.firstWhere(
      (t) => t.name == rawType,
      orElse: () => OutgoingActionType.text,
    );
    return QueuedOutgoingAction(
      localMessageId: json['localMessageId'] as String,
      conversationId: json['conversationId'] as String,
      actionType: type,
      createdAt: DateTime.parse(json['createdAt'] as String).toLocal(),
      nextRetryAt: DateTime.parse(json['nextRetryAt'] as String).toLocal(),
      text: json['text'] as String?,
      targetMessageId: json['targetMessageId'] as String?,
      replyToMessageId: json['replyToMessageId'] as String?,
      replyToSnippet: json['replyToSnippet'] as String?,
      replyToSenderId: json['replyToSenderId'] as String?,
      emoji: json['emoji'] as String?,
      reactionAction: json['reactionAction'] as String?,
      retryCount: (json['retryCount'] as int?) ?? 0,
      lastError: json['lastError'] as String?,
    );
  }
}

/// Persistent encrypted outbox queue backed by [SecureKeyValueStore]
/// (Android Keystore AES-GCM / WebCrypto AES-GCM).
class OfflineOutboxQueue {
  OfflineOutboxQueue({
    required this.userId,
    SecureKeyValueStore? storage,
  }) : _storage = storage ?? FlutterSecureStorageAdapter();

  final String userId;
  final SecureKeyValueStore _storage;

  String get _queueKey => 'outbox_v1:$userId';

  static Duration backoffForAttempt(int retryCount) {
    if (retryCount <= 1) return const Duration(seconds: 5);
    if (retryCount == 2) return const Duration(seconds: 15);
    if (retryCount == 3) return const Duration(seconds: 30);
    return const Duration(seconds: 60);
  }

  Future<List<QueuedOutgoingAction>> loadAll() async {
    final raw = await _storage.read(_queueKey);
    if (raw == null || raw.isEmpty) return const [];
    final decoded = jsonDecode(raw) as List<dynamic>;
    final list = decoded
        .cast<Map<String, dynamic>>()
        .map(QueuedOutgoingAction.fromJson)
        .toList();
    list.sort((a, b) => a.createdAt.compareTo(b.createdAt));
    return list;
  }

  Future<void> enqueue(QueuedOutgoingAction action) async {
    final list = List<QueuedOutgoingAction>.from(await loadAll());
    list.removeWhere((item) => item.localMessageId == action.localMessageId);
    list.add(action);
    await _save(list);
  }

  Future<void> update(QueuedOutgoingAction updated) async {
    final list = List<QueuedOutgoingAction>.from(await loadAll());
    final idx = list.indexWhere(
      (item) => item.localMessageId == updated.localMessageId,
    );
    if (idx == -1) return;
    list[idx] = updated;
    await _save(list);
  }

  Future<void> remove(String localMessageId) async {
    final list = List<QueuedOutgoingAction>.from(await loadAll());
    list.removeWhere((item) => item.localMessageId == localMessageId);
    await _save(list);
  }

  Future<void> _save(List<QueuedOutgoingAction> list) async {
    await _storage.write(
      _queueKey,
      jsonEncode(list.map((a) => a.toJson()).toList(growable: false)),
    );
  }
}
