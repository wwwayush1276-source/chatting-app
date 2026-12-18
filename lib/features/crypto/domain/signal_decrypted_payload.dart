import '../../chat/domain/decrypted_message.dart';

enum SignalPayloadType {
  text,
  edit,
  delete,
  reaction,
  senderKeyDistribution,
  callSignal,
}

class SignalDecryptedPayload {
  const SignalDecryptedPayload({
    required this.type,
    this.text = '',
    this.replyToMessageId,
    this.replyToSnippet,
    this.replyToSenderId,
    this.targetMessageId,
    this.newText,
    this.editedAt,
    this.emoji,
    this.reactionAction,
    this.groupId,
    this.distributionBase64,
    this.attachment,
    this.callSignal,
  });

  final SignalPayloadType type;
  final String text;
  final String? replyToMessageId;
  final String? replyToSnippet;
  final String? replyToSenderId;
  final String? targetMessageId;
  final String? newText;
  final DateTime? editedAt;
  final String? emoji;
  final String? reactionAction;
  final String? groupId;
  final String? distributionBase64;
  final ChatAttachment? attachment;
  final Map<String, dynamic>? callSignal;

  factory SignalDecryptedPayload.fromMap(Map<String, dynamic> map) {
    final typeName = (map['type'] as String?) ?? 'text';
    switch (typeName) {
      case 'sk_dist':
        return SignalDecryptedPayload(
          type: SignalPayloadType.senderKeyDistribution,
          groupId: map['groupId'] as String?,
          distributionBase64: map['distributionBase64'] as String?,
        );
      case 'edit':
        return SignalDecryptedPayload(
          type: SignalPayloadType.edit,
          targetMessageId: map['targetMessageId'] as String?,
          newText: (map['newText'] as String?) ?? '',
          editedAt: map['editedAt'] != null
              ? DateTime.parse(map['editedAt'] as String).toLocal()
              : DateTime.now(),
        );
      case 'delete':
        return SignalDecryptedPayload(
          type: SignalPayloadType.delete,
          targetMessageId: map['targetMessageId'] as String?,
        );
      case 'reaction':
        return SignalDecryptedPayload(
          type: SignalPayloadType.reaction,
          targetMessageId: map['targetMessageId'] as String?,
          emoji: map['emoji'] as String?,
          reactionAction: (map['action'] as String?) ?? 'add',
        );
      case 'call_signal':
        return SignalDecryptedPayload(
          type: SignalPayloadType.callSignal,
          callSignal: map,
        );
      case 'text':
      default:
        final rawAtt = map['attachment'];
        return SignalDecryptedPayload(
          type: SignalPayloadType.text,
          text: (map['text'] as String?) ?? '',
          replyToMessageId: map['replyToMessageId'] as String?,
          replyToSnippet: map['replyToSnippet'] as String?,
          replyToSenderId: map['replyToSenderId'] as String?,
          attachment: rawAtt is Map<String, dynamic>
              ? ChatAttachment.fromJson(rawAtt)
              : null,
        );
    }
  }
}
