import 'dart:collection';
import 'dart:typed_data';

import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/errors/app_failure.dart';
import '../../../core/utils/uuid_v4.dart';
import '../../chat/domain/decrypted_message.dart';
import '../../crypto/data/attachment_crypto_service.dart';

class EncryptedMediaRepository {
  EncryptedMediaRepository(
    this._client, {
    AttachmentCryptoService? cryptoService,
  }) : _crypto = cryptoService ?? AttachmentCryptoService();

  final SupabaseClient _client;
  final AttachmentCryptoService _crypto;

  static const String mediaBucket = 'chat-media';
  static const int maxImageBytes = 10 * 1024 * 1024; // 10 MB
  static const int maxVideoBytes = 25 * 1024 * 1024; // 25 MB
  static const int maxDocumentBytes = 15 * 1024 * 1024; // 15 MB

  static final RegExp _storagePathRegex = RegExp(
    r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}/'
    r'[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\.bin$',
  );

  static String sanitizeFileName(String raw) {
    final trimmed = raw.trim();
    final base = trimmed.split(RegExp(r'[/\\]')).last;
    final cleaned = base
        .replaceAll(RegExp(r'[\x00-\x1F\x7F<>:"|?*]'), '_')
        .replaceAll(RegExp(r'\.{2,}'), '.')
        .trim();
    if (cleaned.isEmpty || cleaned == '.' || cleaned == '..') {
      return 'attachment.bin';
    }
    return cleaned.length > 120 ? cleaned.substring(0, 120) : cleaned;
  }

  static void validateStoragePath(
    String storagePath, {
    String? expectedConversationId,
  }) {
    if (storagePath.contains('..') || !_storagePathRegex.hasMatch(storagePath)) {
      throw const AppFailure('Blocked invalid encrypted attachment path.');
    }
    if (expectedConversationId != null &&
        !storagePath.startsWith('$expectedConversationId/')) {
      throw const AppFailure(
        'Blocked attachment reference from a different conversation.',
      );
    }
  }

  static const Set<String> imageExtensions = {'jpg', 'jpeg', 'png', 'webp', 'gif'};
  static const Set<String> videoExtensions = {'mp4', 'webm', 'mov'};
  static const Set<String> documentExtensions = {
    'pdf',
    'txt',
    'md',
    'csv',
    'json',
    'doc',
    'docx',
    'xls',
    'xlsx',
    'ppt',
    'pptx',
    'zip',
  };

  static const int _maxCachedBlobs = 12;
  final LinkedHashMap<String, Uint8List> _decryptedMemoryCache =
      LinkedHashMap<String, Uint8List>();

  static int maxBytesForKind(AttachmentKind kind) => switch (kind) {
        AttachmentKind.image => maxImageBytes,
        AttachmentKind.video => maxVideoBytes,
        AttachmentKind.document => maxDocumentBytes,
      };

  static String formatSize(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(1)} KB';
    }
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  static void validateAttachment({
    required AttachmentKind kind,
    required String fileName,
    required Uint8List bytes,
  }) {
    if (bytes.isEmpty) {
      throw const AppFailure('Selected file is empty.');
    }

    final limit = maxBytesForKind(kind);
    if (bytes.length > limit) {
      throw AppFailure(
        'File is too large (${formatSize(bytes.length)}). Max allowed for ${kind.name} is ${formatSize(limit)}.',
      );
    }

    final ext = _extractExtension(fileName);
    final allowed = switch (kind) {
      AttachmentKind.image => imageExtensions,
      AttachmentKind.video => videoExtensions,
      AttachmentKind.document => documentExtensions,
    };

    if (ext == null || !allowed.contains(ext)) {
      throw AppFailure(
        'Unsupported ${kind.name} file type. Allowed: ${allowed.join(', ')}.',
      );
    }
  }

  Future<ChatAttachment> encryptAndUpload({
    required String conversationId,
    required AttachmentKind kind,
    required String fileName,
    required Uint8List plaintextBytes,
  }) async {
    final uid = _client.auth.currentUser?.id;
    if (uid == null) {
      throw const AppFailure('Sign in before uploading files.');
    }

    final safeName = sanitizeFileName(fileName);
    validateAttachment(kind: kind, fileName: safeName, bytes: plaintextBytes);

    final encrypted = await _crypto.encryptBytes(plaintextBytes);
    final objectId = generateUuidV4();
    final storagePath = '$conversationId/$objectId.bin';
    final mimeType = _guessMimeType(safeName);

    var uploadedToStorage = false;
    try {
      await _client.storage.from(mediaBucket).uploadBinary(
            storagePath,
            encrypted.encryptedBlob,
            fileOptions: const FileOptions(
              contentType: 'application/octet-stream',
              upsert: false,
            ),
          );
      uploadedToStorage = true;

      await _client.from('encrypted_attachments').insert({
        'conversation_id': conversationId,
        'uploader_id': uid,
        'storage_path': storagePath,
        'size_bytes': encrypted.encryptedBlob.length,
        'ciphertext_sha256': encrypted.sha256Hex,
      });

      _putMemoryCache(storagePath, plaintextBytes);

      return ChatAttachment(
        kind: kind,
        storagePath: storagePath,
        fileName: safeName,
        mimeType: mimeType,
        sizeBytes: plaintextBytes.length,
        keyBase64: encrypted.keyBase64,
        sha256Hex: encrypted.sha256Hex,
      );
    } on StorageException catch (e) {
      throw AppFailure('Encrypted file upload failed: ${e.message}');
    } on PostgrestException catch (e) {
      if (uploadedToStorage) {
        try {
          await _client.storage.from(mediaBucket).remove([storagePath]);
        } catch (_) {}
      }
      throw AppFailure('Failed to record encrypted attachment: ${e.message}');
    }
  }

  Future<Uint8List> downloadAndDecrypt(
    ChatAttachment attachment, {
    String? expectedConversationId,
  }) async {
    validateStoragePath(
      attachment.storagePath,
      expectedConversationId: expectedConversationId,
    );

    final cached = _decryptedMemoryCache[attachment.storagePath];
    if (cached != null) return cached;

    try {
      final encryptedBlob = await _client.storage
          .from(mediaBucket)
          .download(attachment.storagePath);

      final plaintext = await _crypto.decryptBytes(
        encryptedBlob: encryptedBlob,
        keyBase64: attachment.keyBase64,
        expectedSha256Hex: attachment.sha256Hex,
      );

      _putMemoryCache(attachment.storagePath, plaintext);
      return plaintext;
    } on StorageException catch (e) {
      throw AppFailure('Failed to download encrypted file: ${e.message}');
    }
  }

  void _putMemoryCache(String key, Uint8List bytes) {
    _decryptedMemoryCache.remove(key);
    _decryptedMemoryCache[key] = bytes;
    while (_decryptedMemoryCache.length > _maxCachedBlobs) {
      _decryptedMemoryCache.remove(_decryptedMemoryCache.keys.first);
    }
  }

  static String? _extractExtension(String fileName) {
    final dot = fileName.lastIndexOf('.');
    if (dot == -1 || dot == fileName.length - 1) return null;
    return fileName.substring(dot + 1).toLowerCase();
  }

  static String _guessMimeType(String fileName) {
    final ext = _extractExtension(fileName);
    return switch (ext) {
      'jpg' || 'jpeg' => 'image/jpeg',
      'png' => 'image/png',
      'webp' => 'image/webp',
      'gif' => 'image/gif',
      'mp4' => 'video/mp4',
      'webm' => 'video/webm',
      'mov' => 'video/quicktime',
      'pdf' => 'application/pdf',
      'txt' || 'md' || 'csv' => 'text/plain',
      'json' => 'application/json',
      'zip' => 'application/zip',
      _ => 'application/octet-stream',
    };
  }
}
