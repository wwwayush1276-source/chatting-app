class UserProfile {
  const UserProfile({
    required this.id,
    required this.username,
    required this.displayName,
    this.bio = '',
    this.avatarUrl,
    required this.createdAt,
    this.updatedAt,
    this.lastSeenAt,
    this.showLastSeen = true,
    this.showOnlineStatus = true,
    this.sendReadReceipts = true,
    this.showTypingIndicators = true,
    this.allowIncomingCalls = true,
  });

  final String id;
  final String username;
  final String displayName;
  final String bio;
  final String? avatarUrl;
  final DateTime createdAt;
  final DateTime? updatedAt;
  final DateTime? lastSeenAt;
  final bool showLastSeen;
  final bool showOnlineStatus;
  final bool sendReadReceipts;
  final bool showTypingIndicators;
  final bool allowIncomingCalls;

  UserProfile copyWith({
    String? username,
    String? displayName,
    String? bio,
    String? avatarUrl,
    bool clearAvatarUrl = false,
    DateTime? updatedAt,
    DateTime? lastSeenAt,
    bool? showLastSeen,
    bool? showOnlineStatus,
    bool? sendReadReceipts,
    bool? showTypingIndicators,
    bool? allowIncomingCalls,
  }) {
    return UserProfile(
      id: id,
      username: username ?? this.username,
      displayName: displayName ?? this.displayName,
      bio: bio ?? this.bio,
      avatarUrl: clearAvatarUrl ? null : (avatarUrl ?? this.avatarUrl),
      createdAt: createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      lastSeenAt: lastSeenAt ?? this.lastSeenAt,
      showLastSeen: showLastSeen ?? this.showLastSeen,
      showOnlineStatus: showOnlineStatus ?? this.showOnlineStatus,
      sendReadReceipts: sendReadReceipts ?? this.sendReadReceipts,
      showTypingIndicators: showTypingIndicators ?? this.showTypingIndicators,
      allowIncomingCalls: allowIncomingCalls ?? this.allowIncomingCalls,
    );
  }

  factory UserProfile.fromMap(Map<String, dynamic> map) {
    return UserProfile(
      id: map['id'] as String,
      username: map['username'] as String,
      displayName: map['display_name'] as String,
      bio: (map['bio'] as String?) ?? '',
      avatarUrl: map['avatar_url'] as String?,
      createdAt: DateTime.parse(map['created_at'] as String),
      updatedAt: map['updated_at'] != null
          ? DateTime.parse(map['updated_at'] as String)
          : null,
      lastSeenAt: map['last_seen_at'] != null
          ? DateTime.parse(map['last_seen_at'] as String).toLocal()
          : null,
      showLastSeen: (map['show_last_seen'] as bool?) ?? true,
      showOnlineStatus: (map['show_online_status'] as bool?) ?? true,
      sendReadReceipts: (map['send_read_receipts'] as bool?) ?? true,
      showTypingIndicators: (map['show_typing_indicators'] as bool?) ?? true,
      allowIncomingCalls: (map['allow_incoming_calls'] as bool?) ?? true,
    );
  }
}
