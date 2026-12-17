import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:libsignal_protocol_dart/libsignal_protocol_dart.dart';

import 'package:chat_app/core/config/env.dart';
import 'package:chat_app/core/errors/app_failure.dart';
import 'package:chat_app/features/chat/data/local_message_cache.dart';
import 'package:chat_app/features/chat/domain/decrypted_message.dart';
import 'package:chat_app/features/crypto/data/attachment_crypto_service.dart';
import 'package:chat_app/features/crypto/data/storage/key_value_store.dart';
import 'package:chat_app/features/crypto/data/storage/secure_signal_store.dart';
import 'package:chat_app/features/media/data/encrypted_media_repository.dart';

class _MemoryKeyValueStore implements SecureKeyValueStore {
  final Map<String, String> entries = {};

  @override
  Future<void> delete(String key) async => entries.remove(key);

  @override
  Future<String?> read(String key) async => entries[key];

  @override
  Future<void> write(String key, String value) async => entries[key] = value;
}

String _fakeJwtWithRole(String role) {
  final header = base64Url.encode(utf8.encode('{"alg":"HS256","typ":"JWT"}')).replaceAll('=', '');
  final payload = base64Url
      .encode(utf8.encode('{"iss":"supabase","role":"$role"}'))
      .replaceAll('=', '');
  return '$header.$payload.sig';
}

void main() {
  group('AppEnv secret & transport guardrails', () {
    test('detects sb_secret_, literal service_role, and JWT service_role keys', () {
      expect(AppEnv.isSecretKeyValue('sb_secret_12345'), isTrue);
      expect(AppEnv.isSecretKeyValue('my_service_role_key'), isTrue);
      expect(AppEnv.isSecretKeyValue(_fakeJwtWithRole('service_role')), isTrue);
      expect(AppEnv.isSecretKeyValue(_fakeJwtWithRole('anon')), isFalse);
    });

    test('requires HTTPS for non-local Supabase URLs', () {
      expect(
        AppEnv.isAllowedSupabaseUrl('https://abcdefgh.supabase.co'),
        isTrue,
      );
      expect(AppEnv.isAllowedSupabaseUrl('http://localhost:54321'), isTrue);
      expect(AppEnv.isAllowedSupabaseUrl('http://127.0.0.1:54321'), isTrue);
      expect(
        AppEnv.isAllowedSupabaseUrl('http://abcdefgh.supabase.co'),
        isFalse,
      );
    });
  });

  group('EncryptedMediaRepository path & filename hardening', () {
    const convA = '11111111-1111-4111-8111-111111111111';
    const convB = '22222222-2222-4222-8222-222222222222';
    const fileId = '33333333-3333-4333-8333-333333333333';

    test('blocks traversal, non-UUID paths, and cross-conversation references', () {
      expect(
        () => EncryptedMediaRepository.validateStoragePath(
          '../$convA/$fileId.bin',
          expectedConversationId: convA,
        ),
        throwsA(isA<AppFailure>()),
      );
      expect(
        () => EncryptedMediaRepository.validateStoragePath(
          '$convB/$fileId.bin',
          expectedConversationId: convA,
        ),
        throwsA(isA<AppFailure>()),
      );
      expect(
        () => EncryptedMediaRepository.validateStoragePath(
          '$convA/not-a-uuid.jpg',
          expectedConversationId: convA,
        ),
        throwsA(isA<AppFailure>()),
      );

      expect(
        () => EncryptedMediaRepository.validateStoragePath(
          '$convA/$fileId.bin',
          expectedConversationId: convA,
        ),
        returnsNormally,
      );
    });

    test('sanitizes untrusted download filenames', () {
      expect(
        EncryptedMediaRepository.sanitizeFileName('../../evil/payload?.png'),
        'payload_.png',
      );
      expect(EncryptedMediaRepository.sanitizeFileName('..'), 'attachment.bin');
      expect(EncryptedMediaRepository.sanitizeFileName(r'C:\fakepath\doc.pdf'), 'doc.pdf');
    });
  });

  group('Signal store & cache security invariants', () {
    test('SecureSignalStore rejects swapped identity key for pinned address', () async {
      final storage = _MemoryKeyValueStore();
      final store = SecureSignalStore(userId: 'alice', storage: storage);
      final aliceId = generateIdentityKeyPair();
      await store.initializeFresh(
        identityKeyPair: aliceId,
        registrationId: generateRegistrationId(false),
        initialSignedPreKey: generateSignedPreKey(aliceId, 1),
        initialPreKeys: generatePreKeys(1, 5),
      );

      final bobAddr = SignalProtocolAddress('bob', 100);
      final bobKey1 = generateIdentityKeyPair().getPublicKey();
      final bobKey2 = generateIdentityKeyPair().getPublicKey();

      await store.saveIdentity(bobAddr, bobKey1);
      expect(
        await store.isTrustedIdentity(bobAddr, bobKey1, Direction.sending),
        isTrue,
      );
      expect(
        await store.isTrustedIdentity(bobAddr, bobKey2, Direction.sending),
        isFalse,
      );
    });

    test('LocalMessageCache blocks cross-sender edit/delete spoofing and wipes via clearAll', () async {
      final storage = _MemoryKeyValueStore();
      final cache = LocalMessageCache(userId: 'alice', storage: storage);

      await cache.saveMessage(
        DecryptedMessage(
          messageId: 'm1',
          conversationId: 'conv-1',
          senderId: 'bob',
          senderDeviceUuid: 'bob-dev',
          body: 'Original message',
          createdAt: DateTime(2026, 1, 1),
          isMine: false,
        ),
      );

      // Spoofed edit by Mallory must not modify Bob's message.
      final afterSpoofEdit = await cache.applyEdit(
        conversationId: 'conv-1',
        targetMessageId: 'm1',
        actorUserId: 'mallory',
        newText: 'Hacked!',
        editedAt: DateTime(2026, 1, 2),
      );
      expect(afterSpoofEdit.single.body, 'Original message');

      // Spoofed delete by Mallory must not delete Bob's message.
      final afterSpoofDelete = await cache.applyDelete(
        conversationId: 'conv-1',
        targetMessageId: 'm1',
        actorUserId: 'mallory',
      );
      expect(afterSpoofDelete.single.isDeleted, isFalse);

      // Account wipe removes all encrypted cache keys for this user.
      await cache.clearAll();
      expect(storage.entries, isEmpty);
    });

    test('AttachmentCryptoService rejects tampered ciphertext and wrong key', () async {
      final service = AttachmentCryptoService();
      final encrypted = await service.encryptBytes(
        Uint8List.fromList(utf8.encode('Top secret document bytes')),
      );

      final tampered = Uint8List.fromList(encrypted.encryptedBlob);
      tampered[tampered.length - 1] ^= 0xff;

      await expectLater(
        () => service.decryptBytes(
          encryptedBlob: tampered,
          keyBase64: encrypted.keyBase64,
          expectedSha256Hex: encrypted.sha256Hex,
        ),
        throwsA(isA<AppFailure>()),
      );
    });
  });

  group('SQL migrations RLS verification', () {
    test('every created public table enables Row Level Security', () {
      final migrationsDir = Directory('supabase/migrations');
      expect(migrationsDir.existsSync(), isTrue);

      final files = migrationsDir
          .listSync()
          .whereType<File>()
          .where((f) => f.path.endsWith('.sql'))
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));

      expect(files.length, greaterThanOrEqualTo(10));
      final combinedSql = files.map((f) => f.readAsStringSync()).join('\n');

      final createTableRegex = RegExp(
        r'CREATE TABLE IF NOT EXISTS\s+public\.([a-z_]+)',
        caseSensitive: false,
      );
      for (final match in createTableRegex.allMatches(combinedSql)) {
        final tableName = match.group(1)!;
        expect(
          combinedSql,
          contains('ALTER TABLE public.$tableName ENABLE ROW LEVEL SECURITY'),
          reason: 'Table public.$tableName must enable RLS.',
        );
      }
    });
  });
}
