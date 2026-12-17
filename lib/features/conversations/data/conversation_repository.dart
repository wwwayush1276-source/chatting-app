import 'dart:typed_data';

import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/errors/app_failure.dart';
import '../../auth/domain/user_profile.dart';
import '../../chat/data/local_message_cache.dart';
import '../../chat/data/storage_key_helper.dart';
import '../domain/conversation_summary.dart';
import '../domain/group_member.dart';

class _CachedSignedUrl {
  const _CachedSignedUrl({required this.url, required this.expiresAt});

  final String url;
  final DateTime expiresAt;
}

class ConversationRepository {
  ConversationRepository(
    this._client, {
    LocalMessageCache? messageCache,
  }) : _explicitCache = messageCache;

  final SupabaseClient _client;
  final LocalMessageCache? _explicitCache;

  static const String groupAvatarBucket = 'group-avatars';
  static const int maxAvatarBytes = 2 * 1024 * 1024;
  final Map<String, _CachedSignedUrl> _groupAvatarCache = {};

  String? get currentUserId => _client.auth.currentUser?.id;

  LocalMessageCache _cacheFor(String userId) =>
      _explicitCache ?? LocalMessageCacheFactory.forUser(userId);

  Future<ConversationSummary> getOrCreateDirectConversation(
    UserProfile peer,
  ) async {
    final uid = currentUserId;
    if (uid == null) {
      throw const AppFailure('You must be logged in to start a chat.');
    }

    try {
      final convId = await _client.rpc(
        'get_or_create_direct_conversation',
        params: {'peer_user_id': peer.id},
      ) as String;

      final convRow = await _client
          .from('conversations')
          .select()
          .eq('id', convId)
          .single();

      final previews = await _cacheFor(uid).loadPreviews();
      final preview = previews[convId];

      return ConversationSummary(
        conversationId: convId,
        isGroup: (convRow['is_group'] as bool?) ?? false,
        title: peer.displayName,
        peerProfile: peer,
        createdAt: DateTime.parse(convRow['created_at'] as String).toLocal(),
        senderKeyEpoch: (convRow['sender_key_epoch'] as int?) ?? 1,
        memberCount: 2,
        lastMessagePreview: preview?.lastMessageText,
        lastMessageAt: preview?.lastMessageAt,
        lastMessageIsMine: preview?.isMine ?? false,
        unreadCount: preview?.unreadCount ?? 0,
      );
    } on PostgrestException catch (e) {
      throw AppFailure('Failed to open conversation: ${e.message}');
    } catch (e) {
      throw AppFailure('Failed to open conversation: $e');
    }
  }

  Future<ConversationSummary> createGroup({
    required String title,
    required List<UserProfile> members,
    Uint8List? avatarBytes,
    String? avatarFilename,
  }) async {
    final uid = currentUserId;
    if (uid == null) {
      throw const AppFailure('You must be logged in to create a group.');
    }
    final cleanTitle = title.trim();
    if (cleanTitle.isEmpty || cleanTitle.length > 80) {
      throw const AppFailure('Group name must be 1–80 characters.');
    }

    try {
      final memberIds = members
          .map((m) => m.id)
          .where((id) => id != uid)
          .toSet()
          .toList(growable: false);

      final convId = await _client.rpc(
        'create_group_conversation',
        params: {
          'p_title': cleanTitle,
          'p_member_ids': memberIds,
        },
      ) as String;

      String? avatarPath;
      if (avatarBytes != null && avatarFilename != null) {
        avatarPath = await uploadGroupAvatar(
          conversationId: convId,
          bytes: avatarBytes,
          filename: avatarFilename,
        );
      }

      return ConversationSummary(
        conversationId: convId,
        isGroup: true,
        title: cleanTitle,
        avatarUrl: avatarPath,
        senderKeyEpoch: 1,
        memberCount: memberIds.length + 1,
        myRole: 'admin',
        createdAt: DateTime.now(),
      );
    } on PostgrestException catch (e) {
      throw AppFailure('Failed to create group: ${e.message}');
    } catch (e) {
      if (e is AppFailure) rethrow;
      throw AppFailure('Failed to create group: $e');
    }
  }

  Future<ConversationSummary> fetchConversationSummary(
    String conversationId,
  ) async {
    final uid = currentUserId;
    if (uid == null) {
      throw const AppFailure('Authentication required.');
    }
    try {
      final conv = await _client
          .from('conversations')
          .select()
          .eq('id', conversationId)
          .single();
      final members = await listGroupMembers(conversationId);
      final myMember = members.where((m) => m.userId == uid).firstOrNull;
      final peers = members.where((m) => m.userId != uid).toList();
      final peer = peers.isNotEmpty ? peers.first.profile : null;
      final isGroup = (conv['is_group'] as bool?) ?? false;
      final previews = await _cacheFor(uid).loadPreviews();
      final preview = previews[conversationId];

      return ConversationSummary(
        conversationId: conversationId,
        isGroup: isGroup,
        title: isGroup
            ? ((conv['title'] as String?) ?? 'Group Chat')
            : (peer?.displayName ?? 'Direct Chat'),
        avatarUrl: conv['avatar_url'] as String?,
        senderKeyEpoch: (conv['sender_key_epoch'] as int?) ?? 1,
        memberCount: members.length,
        myRole: myMember?.role,
        peerProfile: peer,
        createdAt: DateTime.parse(conv['created_at'] as String).toLocal(),
        lastMessagePreview: preview?.lastMessageText,
        lastMessageAt: preview?.lastMessageAt,
        lastMessageIsMine: preview?.isMine ?? false,
        unreadCount: preview?.unreadCount ?? 0,
      );
    } on PostgrestException catch (e) {
      throw AppFailure('Failed to load conversation: ${e.message}');
    }
  }

  Future<List<GroupMember>> listGroupMembers(String conversationId) async {
    try {
      final rows = await _client
          .from('conversation_members')
          .select('conversation_id, user_id, role, joined_at, profiles(*)')
          .eq('conversation_id', conversationId)
          .order('joined_at', ascending: true);

      return (rows as List<dynamic>)
          .cast<Map<String, dynamic>>()
          .where((r) => r['profiles'] != null)
          .map(GroupMember.fromMap)
          .toList(growable: false);
    } on PostgrestException catch (e) {
      throw AppFailure('Failed to load group members: ${e.message}');
    }
  }

  Future<void> updateGroupTitle({
    required String conversationId,
    required String title,
  }) async {
    final clean = title.trim();
    if (clean.isEmpty || clean.length > 80) {
      throw const AppFailure('Group name must be 1–80 characters.');
    }
    try {
      await _client
          .from('conversations')
          .update({'title': clean})
          .eq('id', conversationId);
    } on PostgrestException catch (e) {
      throw AppFailure('Only group admins can rename the group: ${e.message}');
    }
  }

  Future<String> uploadGroupAvatar({
    required String conversationId,
    required Uint8List bytes,
    required String filename,
    String? previousAvatarPath,
  }) async {
    if (bytes.isEmpty) throw const AppFailure('Selected image is empty.');
    if (bytes.length > maxAvatarBytes) {
      throw const AppFailure('Group photo must be 2 MB or smaller.');
    }
    final ext = _extractExt(filename);
    if (ext == null) {
      throw const AppFailure('Unsupported image format. Use JPG, PNG, or WebP.');
    }
    final mimeType = switch (ext) {
      'png' => 'image/png',
      'webp' => 'image/webp',
      _ => 'image/jpeg',
    };
    final objectPath =
        '$conversationId/avatar_${DateTime.now().millisecondsSinceEpoch}.$ext';

    try {
      await _client.storage.from(groupAvatarBucket).uploadBinary(
            objectPath,
            bytes,
            fileOptions: FileOptions(contentType: mimeType, upsert: true),
          );

      await _client
          .from('conversations')
          .update({'avatar_url': objectPath})
          .eq('id', conversationId);

      if (previousAvatarPath != null &&
          previousAvatarPath.startsWith('$conversationId/') &&
          previousAvatarPath != objectPath) {
        _groupAvatarCache.remove(previousAvatarPath);
        try {
          await _client.storage
              .from(groupAvatarBucket)
              .remove([previousAvatarPath]);
        } catch (_) {}
      }
      return objectPath;
    } on StorageException catch (e) {
      throw AppFailure('Group photo upload failed: ${e.message}');
    } on PostgrestException catch (e) {
      throw AppFailure('Failed to update group photo: ${e.message}');
    }
  }

  static final RegExp _storageObjectPathRegex = RegExp(
    r'^[0-9a-fA-F-]{36}/[A-Za-z0-9._-]+$',
  );

  Future<String?> resolveGroupAvatarUrl(String? avatarPath) async {
    final path = avatarPath?.trim() ?? '';
    if (path.isEmpty) return null;
    if (!_storageObjectPathRegex.hasMatch(path) || path.contains('..')) {
      return null;
    }
    final cached = _groupAvatarCache[path];
    if (cached != null && DateTime.now().isBefore(cached.expiresAt)) {
      return cached.url;
    }
    try {
      final signed = await _client.storage
          .from(groupAvatarBucket)
          .createSignedUrl(path, 3600);
      _groupAvatarCache[path] = _CachedSignedUrl(
        url: signed,
        expiresAt: DateTime.now().add(const Duration(minutes: 50)),
      );
      return signed;
    } catch (_) {
      return null;
    }
  }

  Future<void> addGroupMember({
    required String conversationId,
    required String userId,
  }) async {
    try {
      await _client.from('conversation_members').insert({
        'conversation_id': conversationId,
        'user_id': userId,
        'role': 'member',
      });
    } on PostgrestException catch (e) {
      throw AppFailure('Failed to add member: ${e.message}');
    }
  }

  Future<void> setMemberRole({
    required String conversationId,
    required String userId,
    required String role,
  }) async {
    try {
      await _client
          .from('conversation_members')
          .update({'role': role})
          .eq('conversation_id', conversationId)
          .eq('user_id', userId);
    } on PostgrestException catch (e) {
      throw AppFailure('Failed to update member role: ${e.message}');
    }
  }

  Future<void> removeGroupMember({
    required String conversationId,
    required String userId,
  }) async {
    try {
      await _client
          .from('conversation_members')
          .delete()
          .eq('conversation_id', conversationId)
          .eq('user_id', userId);
    } on PostgrestException catch (e) {
      throw AppFailure('Failed to remove member: ${e.message}');
    }
  }

  Future<void> leaveGroup(String conversationId) async {
    final uid = currentUserId;
    if (uid == null) throw const AppFailure('Not authenticated.');
    try {
      await _client
          .from('conversation_members')
          .delete()
          .eq('conversation_id', conversationId)
          .eq('user_id', uid);
    } on PostgrestException catch (e) {
      throw AppFailure('Failed to leave group: ${e.message}');
    }
  }

  Future<List<ConversationSummary>> listConversations() async {
    final uid = currentUserId;
    if (uid == null) return const [];

    try {
      final myMemberships = await _client
          .from('conversation_members')
          .select(
            'conversation_id, role, conversations(id, is_group, title, avatar_url, sender_key_epoch, created_at)',
          )
          .eq('user_id', uid);

      final membershipList =
          (myMemberships as List<dynamic>).cast<Map<String, dynamic>>();
      if (membershipList.isEmpty) return const [];

      final convIds = <String>[];
      final convMeta = <String, Map<String, dynamic>>{};
      final myRoles = <String, String>{};
      for (final row in membershipList) {
        final conv = row['conversations'] as Map<String, dynamic>?;
        if (conv == null) continue;
        final cid = conv['id'] as String;
        convIds.add(cid);
        convMeta[cid] = conv;
        myRoles[cid] = (row['role'] as String?) ?? 'member';
      }

      if (convIds.isEmpty) return const [];

      final allMembers = await _client
          .from('conversation_members')
          .select('conversation_id, user_id, profiles(*)')
          .inFilter('conversation_id', convIds);

      final peersByConv = <String, List<UserProfile>>{};
      final memberCountByConv = <String, int>{};
      for (final row
          in (allMembers as List<dynamic>).cast<Map<String, dynamic>>()) {
        final cid = row['conversation_id'] as String;
        memberCountByConv[cid] = (memberCountByConv[cid] ?? 0) + 1;
        final memberUid = row['user_id'] as String;
        final profileMap = row['profiles'] as Map<String, dynamic>?;
        if (memberUid == uid || profileMap == null) continue;
        peersByConv
            .putIfAbsent(cid, () => [])
            .add(UserProfile.fromMap(profileMap));
      }

      final previews = await _cacheFor(uid).loadPreviews();

      final summaries = <ConversationSummary>[];
      for (final cid in convIds) {
        final meta = convMeta[cid]!;
        final isGroup = (meta['is_group'] as bool?) ?? false;
        final peers = peersByConv[cid] ?? const [];
        final peer = peers.isNotEmpty ? peers.first : null;
        final title = isGroup
            ? ((meta['title'] as String?)?.trim().isNotEmpty ?? false
                ? (meta['title'] as String).trim()
                : 'Group Chat')
            : (peer?.displayName ?? 'Direct Chat');
        final preview = previews[cid];

        summaries.add(
          ConversationSummary(
            conversationId: cid,
            isGroup: isGroup,
            title: title,
            avatarUrl: meta['avatar_url'] as String?,
            senderKeyEpoch: (meta['sender_key_epoch'] as int?) ?? 1,
            memberCount: memberCountByConv[cid] ?? 1,
            myRole: myRoles[cid],
            peerProfile: peer,
            createdAt: DateTime.parse(meta['created_at'] as String).toLocal(),
            lastMessagePreview: preview?.lastMessageText,
            lastMessageAt: preview?.lastMessageAt,
            lastMessageIsMine: preview?.isMine ?? false,
            unreadCount: preview?.unreadCount ?? 0,
          ),
        );
      }

      summaries.sort((a, b) => b.sortTimestamp.compareTo(a.sortTimestamp));
      return summaries;
    } on PostgrestException catch (e) {
      throw AppFailure('Failed to load conversations: ${e.message}');
    } catch (e) {
      throw AppFailure('Failed to load conversations: $e');
    }
  }

  static String? _extractExt(String filename) {
    final dot = filename.lastIndexOf('.');
    if (dot == -1 || dot == filename.length - 1) return null;
    final ext = filename.substring(dot + 1).toLowerCase();
    switch (ext) {
      case 'jpg':
      case 'jpeg':
        return 'jpg';
      case 'png':
        return 'png';
      case 'webp':
        return 'webp';
      default:
        return null;
    }
  }
}
