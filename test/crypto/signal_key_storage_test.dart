import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:libsignal_protocol_dart/libsignal_protocol_dart.dart';

import 'package:chat_app/features/crypto/data/device_key_service.dart';
import 'package:chat_app/features/crypto/data/storage/key_value_store.dart';
import 'package:chat_app/features/crypto/data/storage/secure_signal_store.dart';

class _InMemoryKeyValueStore implements SecureKeyValueStore {
  final Map<String, String> data = {};

  @override
  Future<void> delete(String key) async => data.remove(key);

  @override
  Future<String?> read(String key) async => data[key];

  @override
  Future<void> write(String key, String value) async => data[key] = value;
}

void main() {
  test('SecureSignalStore persists Signal keys across store reloads', () async {
    final backing = _InMemoryKeyValueStore();
    final store1 = SecureSignalStore(userId: 'user-a', storage: backing);

    final identity = generateIdentityKeyPair();
    final regId = generateRegistrationId(false);
    final signedPreKey = generateSignedPreKey(identity, 1);
    final preKeys = generatePreKeys(1, 5);

    await store1.initializeFresh(
      identityKeyPair: identity,
      registrationId: regId,
      initialSignedPreKey: signedPreKey,
      initialPreKeys: preKeys,
      signalDeviceId: 4242,
    );
    await store1.setDeviceUuid('device-uuid-1');

    // Simulate reload with a brand-new SecureSignalStore reading the same storage.
    final store2 = SecureSignalStore(userId: 'user-a', storage: backing);
    await store2.load();

    expect(store2.isInitialized, isTrue);
    expect(store2.metadata?.deviceUuid, 'device-uuid-1');
    expect(store2.metadata?.signalDeviceId, 4242);
    expect(await store2.getLocalRegistrationId(), regId);

    final loadedIdentity = await store2.getIdentityKeyPair();
    expect(
      loadedIdentity.getPublicKey().serialize(),
      identity.getPublicKey().serialize(),
    );
    expect(
      loadedIdentity.getPrivateKey().serialize(),
      identity.getPrivateKey().serialize(),
    );

    final loadedSigned = await store2.loadSignedPreKey(1);
    expect(
      loadedSigned.getKeyPair().publicKey.serialize(),
      signedPreKey.getKeyPair().publicKey.serialize(),
    );

    final loadedPreKey = await store2.loadPreKey(3);
    expect(
      loadedPreKey.getKeyPair().publicKey.serialize(),
      preKeys[2].getKeyPair().publicKey.serialize(),
    );
  });

  test('Public upload payloads never include private key bytes', () {
    final identity = generateIdentityKeyPair();
    final regId = generateRegistrationId(false);
    final signedPreKey = generateSignedPreKey(identity, 1);
    final preKeys = generatePreKeys(1, 3);

    final devicePayload = DeviceKeyService.buildPublicDevicePayload(
      userId: 'user-a',
      signalDeviceId: 1001,
      deviceName: 'Web (localhost)',
      platform: 'web',
      registrationId: regId,
      identityKeyPair: identity,
      signedPreKey: signedPreKey,
    );

    final preKeyRows = DeviceKeyService.buildPublicPreKeyRows(
      userId: 'user-a',
      deviceUuid: 'device-uuid-1',
      preKeys: preKeys,
    );

    final serialized = jsonEncode({
      'device': devicePayload,
      'prekeys': preKeyRows,
    });

    expect(
      serialized.contains(base64Encode(identity.getPrivateKey().serialize())),
      isFalse,
    );
    expect(
      serialized.contains(
        base64Encode(signedPreKey.getKeyPair().privateKey.serialize()),
      ),
      isFalse,
    );
    for (final pk in preKeys) {
      expect(
        serialized.contains(base64Encode(pk.getKeyPair().privateKey.serialize())),
        isFalse,
      );
    }
  });

  test('X3DH + Double Ratchet round-trip works with SecureSignalStore', () async {
    final aliceBacking = _InMemoryKeyValueStore();
    final bobBacking = _InMemoryKeyValueStore();

    final aliceStore = SecureSignalStore(userId: 'alice', storage: aliceBacking);
    final bobStore = SecureSignalStore(userId: 'bob', storage: bobBacking);

    final aliceId = generateIdentityKeyPair();
    final bobId = generateIdentityKeyPair();
    final aliceReg = generateRegistrationId(false);
    final bobReg = generateRegistrationId(false);
    final aliceSigned = generateSignedPreKey(aliceId, 1);
    final bobSigned = generateSignedPreKey(bobId, 1);
    final alicePreKeys = generatePreKeys(1, 3);
    final bobPreKeys = generatePreKeys(1, 3);

    await aliceStore.initializeFresh(
      identityKeyPair: aliceId,
      registrationId: aliceReg,
      initialSignedPreKey: aliceSigned,
      initialPreKeys: alicePreKeys,
      signalDeviceId: 1,
    );
    await bobStore.initializeFresh(
      identityKeyPair: bobId,
      registrationId: bobReg,
      initialSignedPreKey: bobSigned,
      initialPreKeys: bobPreKeys,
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
    final bobPreKeyRow = DeviceKeyService.buildPublicPreKeyRows(
      userId: 'bob',
      deviceUuid: 'bob-dev',
      preKeys: [bobPreKeys.first],
    ).first;

    final bobAddress = SignalProtocolAddress('bob', 2);
    final aliceAddress = SignalProtocolAddress('alice', 1);

    final bobBundle = PreKeyBundle(
      bobPayload['registration_id'] as int,
      bobPayload['signal_device_id'] as int,
      bobPreKeyRow['key_id'] as int,
      Curve.decodePoint(
        base64Decode(bobPreKeyRow['public_key'] as String),
        0,
      ),
      bobPayload['signed_prekey_id'] as int,
      Curve.decodePoint(
        base64Decode(bobPayload['signed_prekey_pub'] as String),
        0,
      ),
      base64Decode(bobPayload['signed_prekey_sig'] as String),
      IdentityKey.fromBytes(
        base64Decode(bobPayload['identity_key_pub'] as String),
        0,
      ),
    );

    final aliceBuilder = SessionBuilder.fromSignalStore(aliceStore, bobAddress);
    await aliceBuilder.processPreKeyBundle(bobBundle);

    final aliceCipher = SessionCipher.fromStore(aliceStore, bobAddress);
    final ciphertext = await aliceCipher.encrypt(
      Uint8List.fromList(utf8.encode('hello from alice')),
    );
    expect(ciphertext.getType(), CiphertextMessage.prekeyType);

    final bobCipher = SessionCipher.fromStore(bobStore, aliceAddress);
    final plaintext = await bobCipher.decrypt(
      PreKeySignalMessage(ciphertext.serialize()),
    );
    expect(utf8.decode(plaintext), 'hello from alice');
  });
}
