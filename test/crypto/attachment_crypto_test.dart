import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:libsignal_protocol_dart/libsignal_protocol_dart.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:chat_app/core/errors/app_failure.dart';
import 'package:chat_app/features/chat/domain/decrypted_message.dart';
import 'package:chat_app/features/crypto/data/attachment_crypto_service.dart';
import 'package:chat_app/features/crypto/data/device_key_service.dart';
import 'package:chat_app/features/crypto/data/signal_protocol_service.dart';
import 'package:chat_app/features/crypto/data/storage/key_value_store.dart';
import 'package:chat_app/features/crypto/data/storage/secure_signal_store.dart';
import 'package:chat_app/features/media/data/encrypted_media_repository.dart';

class _MemKv implements SecureKeyValueStore {
  final Map<String, String> map = {};

  @override
  Future<void> delete(String key) async => map.remove(key);

  @override
  Future<String?> read(String key) async => map[key];

  @override
  Future<void> write(String key, String value) async => map[key] = value;
}

void main() {
  test('AttachmentCryptoService encrypts with AES-256-GCM and detects tampering or wrong key',
      () async {
    final service = AttachmentCryptoService();
    final plaintext = Uint8List.fromList(
      utf8.encode('Confidential PDF document contents for Alice & Bob'),
    );

    final encrypted = await service.encryptBytes(plaintext);

    expect(encrypted.encryptedBlob.length, greaterThan(plaintext.length));
    expect(
      utf8.decode(encrypted.encryptedBlob, allowMalformed: true).contains('Confidential'),
      isFalse,
    );

    final decrypted = await service.decryptBytes(
      encryptedBlob: encrypted.encryptedBlob,
      keyBase64: encrypted.keyBase64,
      expectedSha256Hex: encrypted.sha256Hex,
    );
    expect(decrypted, plaintext);

    // Tamper 1 byte -> SHA-256 verification fails.
    final tampered = Uint8List.fromList(encrypted.encryptedBlob);
    tampered[tampered.length - 1] ^= 0xff;
    expect(
      () => service.decryptBytes(
        encryptedBlob: tampered,
        keyBase64: encrypted.keyBase64,
        expectedSha256Hex: encrypted.sha256Hex,
      ),
      throwsA(isA<AppFailure>()),
    );

    // Wrong key -> GCM tag verification fails.
    final otherEncrypted = await service.encryptBytes(plaintext);
    expect(
      () => service.decryptBytes(
        encryptedBlob: encrypted.encryptedBlob,
        keyBase64: otherEncrypted.keyBase64,
        expectedSha256Hex: encrypted.sha256Hex,
      ),
      throwsA(isA<AppFailure>()),
    );
  });

  test('EncryptedMediaRepository.validateAttachment enforces size limits and file types',
      () {
    // Valid small image, video, document.
    EncryptedMediaRepository.validateAttachment(
      kind: AttachmentKind.image,
      fileName: 'photo.png',
      bytes: Uint8List(1024),
    );
    EncryptedMediaRepository.validateAttachment(
      kind: AttachmentKind.video,
      fileName: 'clip.mp4',
      bytes: Uint8List(1024),
    );
    EncryptedMediaRepository.validateAttachment(
      kind: AttachmentKind.document,
      fileName: 'report.pdf',
      bytes: Uint8List(1024),
    );

    // Oversized image (> 10 MB).
    expect(
      () => EncryptedMediaRepository.validateAttachment(
        kind: AttachmentKind.image,
        fileName: 'huge.png',
        bytes: Uint8List(EncryptedMediaRepository.maxImageBytes + 1),
      ),
      throwsA(isA<AppFailure>()),
    );

    // Oversized document (> 15 MB).
    expect(
      () => EncryptedMediaRepository.validateAttachment(
        kind: AttachmentKind.document,
        fileName: 'huge.pdf',
        bytes: Uint8List(EncryptedMediaRepository.maxDocumentBytes + 1),
      ),
      throwsA(isA<AppFailure>()),
    );

    // Unsupported extension.
    expect(
      () => EncryptedMediaRepository.validateAttachment(
        kind: AttachmentKind.document,
        fileName: 'malware.exe',
        bytes: Uint8List(128),
      ),
      throwsA(isA<AppFailure>()),
    );
  });

  test('File key travels inside Signal E2EE envelope so recipient decrypts stored blob',
      () async {
    final crypto = AttachmentCryptoService();
    final rawFile = Uint8List.fromList([1, 2, 3, 4, 5, 99, 100, 101]);
    final encrypted = await crypto.encryptBytes(rawFile);

    final aliceStore = SecureSignalStore(userId: 'alice', storage: _MemKv());
    final bobStore = SecureSignalStore(userId: 'bob', storage: _MemKv());

    final aliceId = generateIdentityKeyPair();
    final bobId = generateIdentityKeyPair();
    final aliceReg = generateRegistrationId(false);
    final bobReg = generateRegistrationId(false);
    final aliceSigned = generateSignedPreKey(aliceId, 1);
    final bobSigned = generateSignedPreKey(bobId, 1);
    final alicePks = generatePreKeys(1, 2);
    final bobPks = generatePreKeys(1, 2);

    await aliceStore.initializeFresh(
      identityKeyPair: aliceId,
      registrationId: aliceReg,
      initialSignedPreKey: aliceSigned,
      initialPreKeys: alicePks,
      signalDeviceId: 1,
    );
    await bobStore.initializeFresh(
      identityKeyPair: bobId,
      registrationId: bobReg,
      initialSignedPreKey: bobSigned,
      initialPreKeys: bobPks,
      signalDeviceId: 2,
    );

    final bobPayload = DeviceKeyService.buildPublicDevicePayload(
      userId: 'bob',
      signalDeviceId: 2,
      deviceName: 'Web',
      platform: 'web',
      registrationId: bobReg,
      identityKeyPair: bobId,
      signedPreKey: bobSigned,
    );
    final bobPreKey = DeviceKeyService.buildPublicPreKeyRows(
      userId: 'bob',
      deviceUuid: 'bob-dev',
      preKeys: bobPks,
    ).first;

    final fakeSupabase = SupabaseClient(
      'https://example.supabase.co',
      'anon',
      authOptions: const AuthClientOptions(autoRefreshToken: false),
    );
    addTearDown(fakeSupabase.dispose);

    final aliceSig = SignalProtocolService(
      fakeSupabase,
      bundleFetcher: (_) async => ClaimedPreKeyBundleData(
        deviceUuid: 'bob-dev',
        userId: 'bob',
        signalDeviceId: 2,
        registrationId: bobPayload['registration_id'] as int,
        identityKeyPubBase64: bobPayload['identity_key_pub'] as String,
        signedPreKeyId: bobPayload['signed_prekey_id'] as int,
        signedPreKeyPubBase64: bobPayload['signed_prekey_pub'] as String,
        signedPreKeySigBase64: bobPayload['signed_prekey_sig'] as String,
        oneTimePreKeyId: bobPreKey['key_id'] as int,
        oneTimePreKeyPubBase64: bobPreKey['public_key'] as String,
      ),
    );
    final bobSig = SignalProtocolService(fakeSupabase);

    final att = ChatAttachment(
      kind: AttachmentKind.document,
      storagePath: 'conv-1/file-1.bin',
      fileName: 'secret.txt',
      mimeType: 'text/plain',
      sizeBytes: rawFile.length,
      keyBase64: encrypted.keyBase64,
      sha256Hex: encrypted.sha256Hex,
    );

    final envelopes = await aliceSig.encryptPayload(
      store: aliceStore,
      targets: const [
        RemoteDeviceTarget(
          deviceUuid: 'bob-dev',
          userId: 'bob',
          signalDeviceId: 2,
        ),
      ],
      payload: {
        'v': 1,
        'type': 'text',
        'text': 'Check this doc',
        'attachment': att.toJson(),
      },
    );

    final decryptedPayload = await bobSig.decryptPayload(
      store: bobStore,
      conversationId: 'conv-1',
      senderUserId: 'alice',
      senderSignalDeviceId: 1,
      protocolType: envelopes.first.protocolType,
      ciphertextBase64: envelopes.first.ciphertextBase64,
    );

    expect(decryptedPayload.attachment, isNotNull);
    final recoveredBytes = await crypto.decryptBytes(
      encryptedBlob: encrypted.encryptedBlob,
      keyBase64: decryptedPayload.attachment!.keyBase64,
      expectedSha256Hex: decryptedPayload.attachment!.sha256Hex,
    );
    expect(recoveredBytes, rawFile);
  });
}
