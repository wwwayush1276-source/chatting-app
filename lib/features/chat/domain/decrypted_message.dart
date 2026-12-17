enum MessageDeliveryStatus {
  queued,
  failed,
  sent,
  delivered,
  read;

  int get statusRank => switch (this) {
        MessageDeliveryStatus.queued => 0,
        MessageDeliveryStatus.failed => 0,
        MessageDeliveryStatus.sent => 1,
        MessageDeliveryStatus.delivered => 2,
        MessageDeliveryStatus.read => 3,
      };
}

enum AttachmentKind { image, video, document }

class ChatAttachment {
  const ChatAttachment({
    required this.kind,
    required this.storagePath,
    required this.fileName,
    required this.mimeType,
    required this.sizeBytes,
    required this.keyBase64,
    required this.sha256Hex,
  });

  final AttachmentKind kind;
  final String storagePath;
  final String fileName;
  final String mimeType;
  final int sizeBytes;
  final String keyBase64;
  final String sha256Hex;

  Map<String, dynamic> toJson() => {
        'kind': kind.name,
        'storagePath': storagePath,
        'fileName': fileName,
        'mimeType': mimeType,
        'sizeBytes': sizeBytes,
        'keyBase64': keyBase64,
        'sha256Hex': sha256Hex,
      };

  factory ChatAttachment.fromJson(Map<String, dynamic> json) {
    final rawKind = (json['kind'] as String?) ?? 'document';
    final kind = AttachmentKind.values.firstWhere(
      (k) => k.name == rawKind,
      orElse: () => AttachmentKind.document,
    );
    return ChatAttachment(
      kind: kind,
      storagePath: json['storagePath'] as String,
      fileName: json['fileName'] as String,
      mimeType: (json['mimeType'] as String?) ?? 'application/octet-stream',
      sizeBytes: (json['sizeBytes'] as int?) ?? 0,
      keyBase64: json['keyBase64'] as String,
      sha256Hex: json['sha256Hex'] as String,
    );
  }
}

class DecryptedMessage {
  const DecryptedMessage({
    required this.messageId,
    required this.conversationId,
    required this.senderId,
    required this.senderDeviceUuid,
    required this.body,
    required this.createdAt,
    required this.isMine,
    this.protocolType = 'whisper',
    this.decryptionError = false,
    this.deliveryStatus = MessageDeliveryStatus.sent,
    this.replyToMessageId,
    this.replyToSnippet,
    this.replyToSenderId,
    this.editedAt,
    this.isDeleted = false,
    this.reactions = const {},
    this.attachment,
  });

  final String messageId;
  final String conversationId;
  final String senderId;
  final String senderDeviceUuid;
  final String body;
  final DateTime createdAt;
  final bool isMine;
  final String protocolType;
  final bool decryptionError;
  final MessageDeliveryStatus deliveryStatus;
  final String? replyToMessageId;
  final String? replyToSnippet;
  final String? replyToSenderId;
  final DateTime? editedAt;
  final bool isDeleted;
  final Map<String, List<String>> reactions;
  final ChatAttachment? attachment;

  bool get isEdited => editedAt != null && !isDeleted;

  String get previewText {
    if (isDeleted) return 'This message was deleted';
    if (attachment != null) {
      final tag = switch (attachment!.kind) {
        AttachmentKind.image => '[Image]',
        AttachmentKind.video => '[Video]',
        AttachmentKind.document => '[File: ${attachment!.fileName}]',
      };
      return body.trim().isEmpty ? tag : '$tag $body';
    }
    return body;
  }

  DecryptedMessage copyWith({
    String? messageId,
    DateTime? createdAt,
    String? body,
    MessageDeliveryStatus? deliveryStatus,
    String? replyToMessageId,
    String? replyToSnippet,
    String? replyToSenderId,
    DateTime? editedAt,
    bool? isDeleted,
    Map<String, List<String>>? reactions,
    ChatAttachment? attachment,
    bool clearAttachment = false,
  }) {
    return DecryptedMessage(
      messageId: messageId ?? this.messageId,
      conversationId: conversationId,
      senderId: senderId,
      senderDeviceUuid: senderDeviceUuid,
      body: body ?? this.body,
      createdAt: createdAt ?? this.createdAt,
      isMine: isMine,
      protocolType: protocolType,
      decryptionError: decryptionError,
      deliveryStatus: deliveryStatus ?? this.deliveryStatus,
      replyToMessageId: replyToMessageId ?? this.replyToMessageId,
      replyToSnippet: replyToSnippet ?? this.replyToSnippet,
      replyToSenderId: replyToSenderId ?? this.replyToSenderId,
      editedAt: editedAt ?? this.editedAt,
      isDeleted: isDeleted ?? this.isDeleted,
      reactions: reactions ?? this.reactions,
      attachment: clearAttachment ? null : (attachment ?? this.attachment),
    );
  }

  Map<String, dynamic> toJson() => {
        'messageId': messageId,
        'conversationId': conversationId,
        'senderId': senderId,
        'senderDeviceUuid': senderDeviceUuid,
        'body': body,
        'createdAt': createdAt.toUtc().toIso8601String(),
        'isMine': isMine,
        'protocolType': protocolType,
        'decryptionError': decryptionError,
        'deliveryStatus': deliveryStatus.name,
        'replyToMessageId': replyToMessageId,
        'replyToSnippet': replyToSnippet,
        'replyToSenderId': replyToSenderId,
        'editedAt': editedAt?.toUtc().toIso8601String(),
        'isDeleted': isDeleted,
        'reactions': reactions,
        'attachment': attachment?.toJson(),
      };

  factory DecryptedMessage.fromJson(Map<String, dynamic> json) {
    final rawStatus = (json['deliveryStatus'] as String?) ?? 'sent';
    final status = MessageDeliveryStatus.values.firstWhere(
      (s) => s.name == rawStatus,
      orElse: () => MessageDeliveryStatus.sent,
    );

    final rawReactions = json['reactions'];
    final parsedReactions = <String, List<String>>{};
    if (rawReactions is Map) {
      for (final entry in rawReactions.entries) {
        if (entry.key is String && entry.value is List) {
          parsedReactions[entry.key as String] =
              (entry.value as List).cast<String>().toList(growable: false);
        }
      }
    }

    final rawAttachment = json['attachment'];
    return DecryptedMessage(
      messageId: json['messageId'] as String,
      conversationId: json['conversationId'] as String,
      senderId: json['senderId'] as String,
      senderDeviceUuid: json['senderDeviceUuid'] as String,
      body: json['body'] as String,
      createdAt: DateTime.parse(json['createdAt'] as String).toLocal(),
      isMine: json['isMine'] as bool,
      protocolType: (json['protocolType'] as String?) ?? 'whisper',
      decryptionError: (json['decryptionError'] as bool?) ?? false,
      deliveryStatus: status,
      replyToMessageId: json['replyToMessageId'] as String?,
      replyToSnippet: json['replyToSnippet'] as String?,
      replyToSenderId: json['replyToSenderId'] as String?,
      editedAt: json['editedAt'] != null
          ? DateTime.parse(json['editedAt'] as String).toLocal()
          : null,
      isDeleted: (json['isDeleted'] as bool?) ?? false,
      reactions: parsedReactions,
      attachment: rawAttachment is Map<String, dynamic>
          ? ChatAttachment.fromJson(rawAttachment)
          : null,
    );
  }
}

class CachedConversationPreview {
  const CachedConversationPreview({
    required this.conversationId,
    required this.lastMessageText,
    required this.lastMessageAt,
    required this.isMine,
    this.unreadCount = 0,
  });

  final String conversationId;
  final String lastMessageText;
  final DateTime lastMessageAt;
  final bool isMine;
  final int unreadCount;

  CachedConversationPreview copyWith({
    String? lastMessageText,
    DateTime? lastMessageAt,
    bool? isMine,
    int? unreadCount,
  }) {
    return CachedConversationPreview(
      conversationId: conversationId,
      lastMessageText: lastMessageText ?? this.lastMessageText,
      lastMessageAt: lastMessageAt ?? this.lastMessageAt,
      isMine: isMine ?? this.isMine,
      unreadCount: unreadCount ?? this.unreadCount,
    );
  }

  Map<String, dynamic> toJson() => {
        'conversationId': conversationId,
        'lastMessageText': lastMessageText,
        'lastMessageAt': lastMessageAt.toUtc().toIso8601String(),
        'isMine': isMine,
        'unreadCount': unreadCount,
      };

  factory CachedConversationPreview.fromJson(Map<String, dynamic> json) {
    return CachedConversationPreview(
      conversationId: json['conversationId'] as String,
      lastMessageText: json['lastMessageText'] as String,
      lastMessageAt:
          DateTime.parse(json['lastMessageAt'] as String).toLocal(),
      isMine: (json['isMine'] as bool?) ?? false,
      unreadCount: (json['unreadCount'] as int?) ?? 0,
    );
  }
}
