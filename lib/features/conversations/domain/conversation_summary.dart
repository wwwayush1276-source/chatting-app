import '../../auth/domain/user_profile.dart';

class ConversationSummary {
  const ConversationSummary({
    required this.conversationId,
    required this.isGroup,
    required this.title,
    required this.createdAt,
    this.avatarUrl,
    this.senderKeyEpoch = 1,
    this.memberCount = 2,
    this.myRole,
    this.peerProfile,
    this.lastMessagePreview,
    this.lastMessageAt,
    this.lastMessageIsMine = false,
    this.unreadCount = 0,
  });

  final String conversationId;
  final bool isGroup;
  final String title;
  final DateTime createdAt;
  final String? avatarUrl;
  final int senderKeyEpoch;
  final int memberCount;
  final String? myRole;
  final UserProfile? peerProfile;
  final String? lastMessagePreview;
  final DateTime? lastMessageAt;
  final bool lastMessageIsMine;
  final int unreadCount;

  bool get isMyRoleAdmin => myRole == 'admin';

  DateTime get sortTimestamp => lastMessageAt ?? createdAt;
}
