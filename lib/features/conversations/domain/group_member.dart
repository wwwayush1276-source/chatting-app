import '../../auth/domain/user_profile.dart';

class GroupMember {
  const GroupMember({
    required this.conversationId,
    required this.userId,
    required this.role,
    required this.joinedAt,
    required this.profile,
  });

  final String conversationId;
  final String userId;
  final String role;
  final DateTime joinedAt;
  final UserProfile profile;

  bool get isAdmin => role == 'admin';

  factory GroupMember.fromMap(Map<String, dynamic> map) {
    return GroupMember(
      conversationId: map['conversation_id'] as String,
      userId: map['user_id'] as String,
      role: (map['role'] as String?) ?? 'member',
      joinedAt: DateTime.parse(map['joined_at'] as String).toLocal(),
      profile: UserProfile.fromMap(map['profiles'] as Map<String, dynamic>),
    );
  }
}
