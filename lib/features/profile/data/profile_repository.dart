import 'dart:typed_data';

import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/errors/app_failure.dart';
import '../../auth/domain/user_profile.dart';

class _CachedSignedUrl {
  const _CachedSignedUrl({required this.url, required this.expiresAt});

  final String url;
  final DateTime expiresAt;
}

class ProfileRepository {
  ProfileRepository(this._client);

  final SupabaseClient _client;

  static const String avatarBucket = 'avatars';
  static const int maxAvatarBytes = 2 * 1024 * 1024;
  static final RegExp usernameRegex = RegExp(r'^[a-z0-9_]{3,32}$');

  final Map<String, _CachedSignedUrl> _signedUrlCache = {};

  String? get currentUserId => _client.auth.currentUser?.id;

  static String normalizeUsername(String input) {
    var cleaned = input.trim().toLowerCase();
    if (cleaned.startsWith('@')) {
      cleaned = cleaned.substring(1);
    }
    return cleaned;
  }

  Future<UserProfile?> fetchOwnProfile() async {
    final uid = currentUserId;
    if (uid == null) return null;
    try {
      final row = await _client
          .from('profiles')
          .select()
          .eq('id', uid)
          .maybeSingle();
      return row == null ? null : UserProfile.fromMap(row);
    } on PostgrestException catch (e) {
      throw AppFailure('Failed to load profile: ${e.message}');
    }
  }

  Future<bool> isUsernameAvailable(String rawUsername) async {
    final username = normalizeUsername(rawUsername);
    if (!usernameRegex.hasMatch(username)) return false;
    final uid = currentUserId;
    try {
      var query =
          _client.from('profiles').select('id').eq('username', username);
      if (uid != null) {
        query = query.neq('id', uid);
      }
      final existing = await query.maybeSingle();
      return existing == null;
    } on PostgrestException catch (e) {
      throw AppFailure('Failed to check username: ${e.message}');
    }
  }

  Future<UserProfile> updateProfile({
    required String username,
    required String displayName,
    required String bio,
  }) async {
    final uid = currentUserId;
    if (uid == null) {
      throw const AppFailure('You must be logged in to update your profile.');
    }

    final cleanUsername = normalizeUsername(username);
    if (!usernameRegex.hasMatch(cleanUsername)) {
      throw const AppFailure(
        'Username must be 3–32 characters (lowercase letters, numbers, or _).',
      );
    }

    final cleanDisplay = displayName.trim();
    if (cleanDisplay.isEmpty || cleanDisplay.length > 80) {
      throw const AppFailure('Display name must be 1–80 characters.');
    }

    final cleanBio = bio.trim();
    if (cleanBio.length > 280) {
      throw const AppFailure('Bio must be 280 characters or fewer.');
    }

    try {
      final row = await _client
          .from('profiles')
          .update({
            'username': cleanUsername,
            'display_name': cleanDisplay,
            'bio': cleanBio,
          })
          .eq('id', uid)
          .select()
          .single();

      return UserProfile.fromMap(row);
    } on PostgrestException catch (e) {
      if (e.code == '23505') {
        throw const AppFailure('That username is already taken.');
      }
      throw AppFailure('Failed to save profile: ${e.message}');
    } catch (e) {
      throw AppFailure('Failed to save profile: $e');
    }
  }

  Future<UserProfile> uploadAvatar({
    required Uint8List bytes,
    required String filename,
    String? previousAvatarPath,
  }) async {
    final uid = currentUserId;
    if (uid == null) {
      throw const AppFailure('You must be logged in to upload a photo.');
    }
    if (bytes.isEmpty) {
      throw const AppFailure('Selected image is empty.');
    }
    if (bytes.length > maxAvatarBytes) {
      throw const AppFailure('Profile photo must be 2 MB or smaller.');
    }

    final ext = _extractSupportedExtension(filename);
    if (ext == null) {
      throw const AppFailure('Unsupported image format. Use JPG, PNG, or WebP.');
    }

    final mimeType = switch (ext) {
      'png' => 'image/png',
      'webp' => 'image/webp',
      _ => 'image/jpeg',
    };

    final objectPath =
        '$uid/avatar_${DateTime.now().millisecondsSinceEpoch}.$ext';

    try {
      await _client.storage.from(avatarBucket).uploadBinary(
            objectPath,
            bytes,
            fileOptions: FileOptions(
              contentType: mimeType,
              upsert: true,
            ),
          );

      final row = await _client
          .from('profiles')
          .update({'avatar_url': objectPath})
          .eq('id', uid)
          .select()
          .single();

      if (previousAvatarPath != null &&
          previousAvatarPath.startsWith('$uid/') &&
          previousAvatarPath != objectPath) {
        _signedUrlCache.remove(previousAvatarPath);
        try {
          await _client.storage.from(avatarBucket).remove([previousAvatarPath]);
        } catch (_) {
          // Best-effort cleanup of old avatar object.
        }
      }

      return UserProfile.fromMap(row);
    } on StorageException catch (e) {
      throw AppFailure('Photo upload failed: ${e.message}');
    } on PostgrestException catch (e) {
      throw AppFailure('Failed to update avatar record: ${e.message}');
    } catch (e) {
      throw AppFailure('Photo upload failed: $e');
    }
  }

  Future<UserProfile> removeAvatar({String? currentAvatarPath}) async {
    final uid = currentUserId;
    if (uid == null) {
      throw const AppFailure('You must be logged in to remove your photo.');
    }

    try {
      final row = await _client
          .from('profiles')
          .update({'avatar_url': null})
          .eq('id', uid)
          .select()
          .single();

      if (currentAvatarPath != null && currentAvatarPath.startsWith('$uid/')) {
        _signedUrlCache.remove(currentAvatarPath);
        try {
          await _client.storage.from(avatarBucket).remove([currentAvatarPath]);
        } catch (_) {
          // Best-effort cleanup.
        }
      }

      return UserProfile.fromMap(row);
    } on PostgrestException catch (e) {
      throw AppFailure('Failed to remove photo: ${e.message}');
    }
  }

  static final RegExp _storageObjectPathRegex = RegExp(
    r'^[0-9a-fA-F-]{36}/[A-Za-z0-9._-]+$',
  );

  Future<String?> resolveAvatarUrl(String? avatarPath) async {
    final path = avatarPath?.trim() ?? '';
    if (path.isEmpty) return null;
    if (!_storageObjectPathRegex.hasMatch(path) || path.contains('..')) {
      return null;
    }

    final cached = _signedUrlCache[path];
    if (cached != null && DateTime.now().isBefore(cached.expiresAt)) {
      return cached.url;
    }

    try {
      final signed = await _client.storage
          .from(avatarBucket)
          .createSignedUrl(path, 3600);
      _signedUrlCache[path] = _CachedSignedUrl(
        url: signed,
        expiresAt: DateTime.now().add(const Duration(minutes: 50)),
      );
      return signed;
    } catch (_) {
      return null;
    }
  }

  Future<List<UserProfile>> searchByUsername(
    String rawQuery, {
    int limit = 25,
  }) async {
    final cleaned = normalizeUsername(rawQuery);
    if (cleaned.isEmpty) return const [];

    try {
      final response = await _client.rpc(
        'search_profiles_by_username',
        params: {
          'search_query': cleaned,
          'result_limit': limit.clamp(1, 25),
        },
      );

      final rows = (response as List<dynamic>)
          .cast<Map<String, dynamic>>();
      return rows.map(UserProfile.fromMap).toList(growable: false);
    } on PostgrestException catch (e) {
      throw AppFailure('User search failed: ${e.message}');
    } catch (e) {
      throw AppFailure('User search failed: $e');
    }
  }

  static String? _extractSupportedExtension(String filename) {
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
