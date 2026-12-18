import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/errors/app_failure.dart';
import '../../auth/domain/user_profile.dart';
import '../../chat/data/local_message_cache.dart';
import '../../crypto/data/storage/key_value_store.dart';
import '../../crypto/data/storage/secure_signal_store.dart';

class PrivacySettings {
  const PrivacySettings({
    this.showLastSeen = true,
    this.showOnlineStatus = true,
    this.sendReadReceipts = true,
    this.showTypingIndicators = true,
    this.allowIncomingCalls = true,
  });

  final bool showLastSeen;
  final bool showOnlineStatus;
  final bool sendReadReceipts;
  final bool showTypingIndicators;
  final bool allowIncomingCalls;

  PrivacySettings copyWith({
    bool? showLastSeen,
    bool? showOnlineStatus,
    bool? sendReadReceipts,
    bool? showTypingIndicators,
    bool? allowIncomingCalls,
  }) {
    return PrivacySettings(
      showLastSeen: showLastSeen ?? this.showLastSeen,
      showOnlineStatus: showOnlineStatus ?? this.showOnlineStatus,
      sendReadReceipts: sendReadReceipts ?? this.sendReadReceipts,
      showTypingIndicators: showTypingIndicators ?? this.showTypingIndicators,
      allowIncomingCalls: allowIncomingCalls ?? this.allowIncomingCalls,
    );
  }

  factory PrivacySettings.fromProfileMap(Map<String, dynamic> map) {
    return PrivacySettings(
      showLastSeen: (map['show_last_seen'] as bool?) ?? true,
      showOnlineStatus: (map['show_online_status'] as bool?) ?? true,
      sendReadReceipts: (map['send_read_receipts'] as bool?) ?? true,
      showTypingIndicators: (map['show_typing_indicators'] as bool?) ?? true,
      allowIncomingCalls: (map['allow_incoming_calls'] as bool?) ?? true,
    );
  }
}

class BlockStatus {
  const BlockStatus({
    required this.iBlockedPeer,
    required this.peerBlockedMe,
  });

  final bool iBlockedPeer;
  final bool peerBlockedMe;

  bool get isEitherBlocked => iBlockedPeer || peerBlockedMe;
}

class SafetyRepository {
  SafetyRepository(
    this._client, {
    SecureKeyValueStore? keyValueStore,
  }) : _keyValueStore = keyValueStore ?? FlutterSecureStorageAdapter();

  final SupabaseClient _client;
  final SecureKeyValueStore _keyValueStore;

  static const List<String> reportReasons = [
    'spam',
    'harassment',
    'impersonation',
    'scam',
    'other',
  ];

  String? get currentUserId => _client.auth.currentUser?.id;

  Future<PrivacySettings> fetchPrivacySettings() async {
    final uid = currentUserId;
    if (uid == null) return const PrivacySettings();
    try {
      final row = await _client
          .from('profiles')
          .select(
            'show_last_seen, show_online_status, send_read_receipts, show_typing_indicators, allow_incoming_calls',
          )
          .eq('id', uid)
          .maybeSingle();
      if (row == null) return const PrivacySettings();
      return PrivacySettings.fromProfileMap(row);
    } on PostgrestException catch (e) {
      throw AppFailure('Failed to load privacy settings: ${e.message}');
    }
  }

  Future<PrivacySettings> updatePrivacySettings(PrivacySettings settings) async {
    final uid = currentUserId;
    if (uid == null) throw const AppFailure('Not authenticated.');
    try {
      final row = await _client
          .from('profiles')
          .update({
            'show_last_seen': settings.showLastSeen,
            'show_online_status': settings.showOnlineStatus,
            'send_read_receipts': settings.sendReadReceipts,
            'show_typing_indicators': settings.showTypingIndicators,
            'allow_incoming_calls': settings.allowIncomingCalls,
            if (!settings.showLastSeen) 'last_seen_at': null,
          })
          .eq('id', uid)
          .select(
            'show_last_seen, show_online_status, send_read_receipts, show_typing_indicators, allow_incoming_calls',
          )
          .single();
      return PrivacySettings.fromProfileMap(row);
    } on PostgrestException catch (e) {
      throw AppFailure('Failed to save privacy settings: ${e.message}');
    }
  }

  Future<BlockStatus> getBlockStatus(String peerUserId) async {
    final uid = currentUserId;
    if (uid == null) {
      return const BlockStatus(iBlockedPeer: false, peerBlockedMe: false);
    }
    try {
      final rows = await _client
          .from('user_blocks')
          .select('blocker_id, blocked_id')
          .or(
            'and(blocker_id.eq.$uid,blocked_id.eq.$peerUserId),'
            'and(blocker_id.eq.$peerUserId,blocked_id.eq.$uid)',
          );
      final list = (rows as List<dynamic>).cast<Map<String, dynamic>>();
      final iBlocked = list.any(
        (r) => r['blocker_id'] == uid && r['blocked_id'] == peerUserId,
      );
      final peerBlocked = list.any(
        (r) => r['blocker_id'] == peerUserId && r['blocked_id'] == uid,
      );
      return BlockStatus(iBlockedPeer: iBlocked, peerBlockedMe: peerBlocked);
    } on PostgrestException catch (e) {
      throw AppFailure('Failed to check block status: ${e.message}');
    }
  }

  Future<void> blockUser(String peerUserId) async {
    final uid = currentUserId;
    if (uid == null) throw const AppFailure('Not authenticated.');
    if (peerUserId == uid) {
      throw const AppFailure('You cannot block yourself.');
    }
    try {
      await _client.from('user_blocks').upsert({
        'blocker_id': uid,
        'blocked_id': peerUserId,
      });
    } on PostgrestException catch (e) {
      throw AppFailure('Failed to block user: ${e.message}');
    }
  }

  Future<void> unblockUser(String peerUserId) async {
    final uid = currentUserId;
    if (uid == null) throw const AppFailure('Not authenticated.');
    try {
      await _client
          .from('user_blocks')
          .delete()
          .eq('blocker_id', uid)
          .eq('blocked_id', peerUserId);
    } on PostgrestException catch (e) {
      throw AppFailure('Failed to unblock user: ${e.message}');
    }
  }

  Future<List<UserProfile>> listBlockedUsers() async {
    final uid = currentUserId;
    if (uid == null) return const [];
    try {
      final rows = await _client
          .from('user_blocks')
          .select('blocked_id, profiles!user_blocks_blocked_id_fkey(*)')
          .eq('blocker_id', uid);

      return (rows as List<dynamic>)
          .cast<Map<String, dynamic>>()
          .where((r) => r['profiles'] != null)
          .map((r) => UserProfile.fromMap(r['profiles'] as Map<String, dynamic>))
          .toList(growable: false);
    } on PostgrestException catch (e) {
      throw AppFailure('Failed to load blocked users: ${e.message}');
    }
  }

  Future<void> reportUser({
    required String reportedUserId,
    required String reason,
    String details = '',
    String? conversationId,
  }) async {
    final uid = currentUserId;
    if (uid == null) throw const AppFailure('Not authenticated.');
    if (!reportReasons.contains(reason)) {
      throw const AppFailure('Select a valid report reason.');
    }
    final cleanDetails = details.trim();
    if (cleanDetails.length > 500) {
      throw const AppFailure('Report details must be 500 characters or fewer.');
    }
    try {
      await _client.from('user_reports').insert({
        'reporter_id': uid,
        'reported_user_id': reportedUserId,
        'conversation_id': ?conversationId,
        'reason': reason,
        'details': cleanDetails,
      });
    } on PostgrestException catch (e) {
      throw AppFailure('Failed to submit report: ${e.message}');
    }
  }

  /// Calls the `delete-account` Edge Function (verified by caller JWT),
  /// wipes local private keys and caches, and signs out.
  Future<void> deleteAccount() async {
    final uid = currentUserId;
    if (uid == null) throw const AppFailure('Not authenticated.');

    try {
      final response = await _client.functions.invoke('delete-account');
      if (response.status >= 400) {
        throw AppFailure(
          'Account deletion failed (${response.status}): ${response.data}',
        );
      }
    } on FunctionException catch (e) {
      throw AppFailure('Account deletion failed: ${e.details ?? e.reasonPhrase}');
    }

    try {
      await SecureSignalStore(userId: uid, storage: _keyValueStore).clearAll();
      await LocalMessageCache(userId: uid, storage: _keyValueStore).clearAll();
      await _keyValueStore.delete('outbox_v1:$uid');
    } catch (_) {}

    await _client.auth.signOut();
  }
}
