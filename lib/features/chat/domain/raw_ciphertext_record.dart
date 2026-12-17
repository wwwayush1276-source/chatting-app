class RawCiphertextRecord {
  const RawCiphertextRecord({
    required this.id,
    required this.messageId,
    required this.conversationId,
    required this.senderId,
    required this.senderDeviceUuid,
    required this.recipientUserId,
    required this.recipientDeviceUuid,
    required this.protocolType,
    required this.ciphertext,
    required this.createdAt,
    this.deliveredAt,
    this.readAt,
  });

  final String id;
  final String messageId;
  final String conversationId;
  final String senderId;
  final String senderDeviceUuid;
  final String recipientUserId;
  final String recipientDeviceUuid;
  final String protocolType;
  final String ciphertext;
  final DateTime createdAt;
  final DateTime? deliveredAt;
  final DateTime? readAt;

  factory RawCiphertextRecord.fromMap(Map<String, dynamic> map) {
    return RawCiphertextRecord(
      id: map['id'] as String,
      messageId: map['message_id'] as String,
      conversationId: map['conversation_id'] as String,
      senderId: map['sender_id'] as String,
      senderDeviceUuid: map['sender_device_uuid'] as String,
      recipientUserId: map['recipient_user_id'] as String,
      recipientDeviceUuid: map['recipient_device_uuid'] as String,
      protocolType: map['protocol_type'] as String,
      ciphertext: map['ciphertext'] as String,
      createdAt: DateTime.parse(map['created_at'] as String).toLocal(),
      deliveredAt: map['delivered_at'] != null
          ? DateTime.parse(map['delivered_at'] as String).toLocal()
          : null,
      readAt: map['read_at'] != null
          ? DateTime.parse(map['read_at'] as String).toLocal()
          : null,
    );
  }
}
