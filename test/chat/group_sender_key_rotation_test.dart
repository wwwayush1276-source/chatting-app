import 'package:flutter_test/flutter_test.dart';
import 'package:libsignal_protocol_dart/libsignal_protocol_dart.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:chat_app/features/crypto/data/device_key_service.dart';
import 'package:chat_app/features/crypto/data/signal_protocol_service.dart';
import 'package:chat_app/features/crypto/data/storage/key_value_store.dart';
import 'package:chat_app/features/crypto/data/storage/secure_signal_store.dart';
import 'package:chat_app/features/crypto/domain/signal_decrypted_payload.dart';

class _MemStore implements SecureKeyValueStore {
  final Map<String, String> map = {};

  @override
  Future<void> delete(String key) async => map.remove(key);

  @override
  Future<String?> read(String key) async => map[key];

  @override
  Future<void> write(String key, String value) async => map[key] = value;
}

void main() {
  test('3-user Sender Keys group rotates keys on member removal so removed user cannot decrypt',
      () async {
    const convId = 'group-1111';
    const aliceUid = 'alice-u';
    const bobUid = 'bob-u';
    const charlieUid = 'charlie-u';
    const aliceDev = 'alice-d';
    const bobDev = 'bob-d';
    const charlieDev = 'charlie-d';

    final aliceKv = _MemStore();
    final bobKv = _MemStore();
    final charlieKv = _MemStore();

    final aliceStore = SecureSignalStore(userId: aliceUid, storage: aliceKv);
    final bobStore = SecureSignalStore(userId: bobUid, storage: bobKv);
    final charlieStore =
        SecureSignalStore(userId: charlieUid, storage: charlieKv);

    Future<({Map<String, dynamic> dev, List<Map<String, dynamic>> preKeys})>
        initUser(
      SecureSignalStore store,
      String uid,
      String devUuid,
      int signalDevId,
    ) async {
      final idKp = generateIdentityKeyPair();
      final regId = generateRegistrationId(false);
      final signed = generateSignedPreKey(idKp, 1);
      final pks = generatePreKeys(1, 5);
      await store.initializeFresh(
        identityKeyPair: idKp,
        registrationId: regId,
        initialSignedPreKey: signed,
        initialPreKeys: pks,
        signalDeviceId: signalDevId,
      );
      await store.setDeviceUuid(devUuid);
      return (
        dev: DeviceKeyService.buildPublicDevicePayload(
          userId: uid,
          signalDeviceId: signalDevId,
          deviceName: 'Web',
          platform: 'web',
          registrationId: regId,
          identityKeyPair: idKp,
          signedPreKey: signed,
        ),
        preKeys: DeviceKeyService.buildPublicPreKeyRows(
          userId: uid,
          deviceUuid: devUuid,
          preKeys: pks,
        ).toList(),
      );
    }

    final bobDir = await initUser(bobStore, bobUid, bobDev, 202);
    final charlieDir = await initUser(charlieStore, charlieUid, charlieDev, 303);
    await initUser(aliceStore, aliceUid, aliceDev, 101);

    final fakeSupabase = SupabaseClient(
      'https://example.supabase.co',
      'anon',
      authOptions: const AuthClientOptions(autoRefreshToken: false),
    );
    addTearDown(fakeSupabase.dispose);

    final aliceSignal = SignalProtocolService(
      fakeSupabase,
      bundleFetcher: (targetDev) async {
        final dir = targetDev == bobDev ? bobDir : charlieDir;
        final popped = dir.preKeys.removeAt(0);
        return ClaimedPreKeyBundleData(
          deviceUuid: targetDev,
          userId: dir.dev['user_id'] as String,
          signalDeviceId: dir.dev['signal_device_id'] as int,
          registrationId: dir.dev['registration_id'] as int,
          identityKeyPubBase64: dir.dev['identity_key_pub'] as String,
          signedPreKeyId: dir.dev['signed_prekey_id'] as int,
          signedPreKeyPubBase64: dir.dev['signed_prekey_pub'] as String,
          signedPreKeySigBase64: dir.dev['signed_prekey_sig'] as String,
          oneTimePreKeyId: popped['key_id'] as int,
          oneTimePreKeyPubBase64: popped['public_key'] as String,
        );
      },
    );
    final bobSignal = SignalProtocolService(fakeSupabase);
    final charlieSignal = SignalProtocolService(fakeSupabase);

    // Epoch 1: Alice sends to Bob + Charlie.
    final epoch1Batch = await aliceSignal.encryptGroupPayload(
      store: aliceStore,
      conversationId: convId,
      senderKeyEpoch: 1,
      senderUserId: aliceUid,
      senderSignalDeviceId: 101,
      targets: const [
        RemoteDeviceTarget(
          deviceUuid: bobDev,
          userId: bobUid,
          signalDeviceId: 202,
        ),
        RemoteDeviceTarget(
          deviceUuid: charlieDev,
          userId: charlieUid,
          signalDeviceId: 303,
        ),
      ],
      payload: {'v': 1, 'type': 'text', 'text': 'Epoch 1 secret'},
    );

    expect(epoch1Batch.distributionEnvelopes.length, 2);
    expect(epoch1Batch.groupEnvelopes.length, 2);
    expect(
      epoch1Batch.groupEnvelopes.first.ciphertextBase64.contains('secret'),
      isFalse,
    );
    await aliceStore.markTargetsDistributed(
      epoch1Batch.groupEpochKey,
      epoch1Batch.newlyDistributedDeviceUuids,
    );

    // Bob & Charlie receive SenderKeyDistributionMessage over pairwise Double Ratchet.
    for (final env in epoch1Batch.distributionEnvelopes) {
      final targetStore =
          env.recipientUserId == bobUid ? bobStore : charlieStore;
      final targetSig =
          env.recipientUserId == bobUid ? bobSignal : charlieSignal;
      final dec = await targetSig.decryptPayload(
        store: targetStore,
        conversationId: convId,
        senderUserId: aliceUid,
        senderSignalDeviceId: 101,
        protocolType: env.protocolType,
        ciphertextBase64: env.ciphertextBase64,
      );
      expect(dec.type, SignalPayloadType.senderKeyDistribution);
      await targetSig.processSenderKeyDistribution(
        store: targetStore,
        groupId: dec.groupId!,
        senderUserId: aliceUid,
        senderSignalDeviceId: 101,
        distributionBase64: dec.distributionBase64!,
      );
    }

    // Both Bob and Charlie decrypt Epoch 1 group message.
    final bobEpoch1 = await bobSignal.decryptPayload(
      store: bobStore,
      conversationId: convId,
      senderUserId: aliceUid,
      senderSignalDeviceId: 101,
      protocolType: 'sender_key',
      ciphertextBase64: epoch1Batch.groupEnvelopes[0].ciphertextBase64,
    );
    final charlieEpoch1 = await charlieSignal.decryptPayload(
      store: charlieStore,
      conversationId: convId,
      senderUserId: aliceUid,
      senderSignalDeviceId: 101,
      protocolType: 'sender_key',
      ciphertextBase64: epoch1Batch.groupEnvelopes[1].ciphertextBase64,
    );
    expect(bobEpoch1.text, 'Epoch 1 secret');
    expect(charlieEpoch1.text, 'Epoch 1 secret');

    // Second message in Epoch 1 does NOT re-send distribution envelopes.
    final epoch1Second = await aliceSignal.encryptGroupPayload(
      store: aliceStore,
      conversationId: convId,
      senderKeyEpoch: 1,
      senderUserId: aliceUid,
      senderSignalDeviceId: 101,
      targets: const [
        RemoteDeviceTarget(
          deviceUuid: bobDev,
          userId: bobUid,
          signalDeviceId: 202,
        ),
        RemoteDeviceTarget(
          deviceUuid: charlieDev,
          userId: charlieUid,
          signalDeviceId: 303,
        ),
      ],
      payload: {'v': 1, 'type': 'text', 'text': 'Epoch 1 second'},
    );
    expect(epoch1Second.distributionEnvelopes, isEmpty);

    // Charlie is removed -> DB bumps sender_key_epoch to 2.
    // Alice rotates and distributes Epoch 2 key ONLY to Bob.
    final epoch2Batch = await aliceSignal.encryptGroupPayload(
      store: aliceStore,
      conversationId: convId,
      senderKeyEpoch: 2,
      senderUserId: aliceUid,
      senderSignalDeviceId: 101,
      targets: const [
        RemoteDeviceTarget(
          deviceUuid: bobDev,
          userId: bobUid,
          signalDeviceId: 202,
        ),
      ],
      payload: {'v': 1, 'type': 'text', 'text': 'After Charlie left'},
    );

    expect(epoch2Batch.distributionEnvelopes.length, 1);
    expect(epoch2Batch.distributionEnvelopes.first.recipientUserId, bobUid);

    final bobDist2 = await bobSignal.decryptPayload(
      store: bobStore,
      conversationId: convId,
      senderUserId: aliceUid,
      senderSignalDeviceId: 101,
      protocolType: epoch2Batch.distributionEnvelopes.first.protocolType,
      ciphertextBase64:
          epoch2Batch.distributionEnvelopes.first.ciphertextBase64,
    );
    await bobSignal.processSenderKeyDistribution(
      store: bobStore,
      groupId: bobDist2.groupId!,
      senderUserId: aliceUid,
      senderSignalDeviceId: 101,
      distributionBase64: bobDist2.distributionBase64!,
    );

    // Bob decrypts Epoch 2 message cleanly.
    final bobEpoch2 = await bobSignal.decryptPayload(
      store: bobStore,
      conversationId: convId,
      senderUserId: aliceUid,
      senderSignalDeviceId: 101,
      protocolType: 'sender_key',
      ciphertextBase64: epoch2Batch.groupEnvelopes.first.ciphertextBase64,
    );
    expect(bobEpoch2.text, 'After Charlie left');

    // Charlie CANNOT decrypt Epoch 2 ciphertext even if intercepted!
    expect(
      () => charlieSignal.decryptPayload(
        store: charlieStore,
        conversationId: convId,
        senderUserId: aliceUid,
        senderSignalDeviceId: 101,
        protocolType: 'sender_key',
        ciphertextBase64: epoch2Batch.groupEnvelopes.first.ciphertextBase64,
      ),
      throwsA(isA<NoSessionException>()),
    );

    // Verify SenderKeyStore persistence across reloads.
    final reloadedBobStore = SecureSignalStore(userId: bobUid, storage: bobKv);
    await reloadedBobStore.load();
    final loadedRecord = await reloadedBobStore.loadSenderKey(
      SenderKeyName('$convId:2', SignalProtocolAddress(aliceUid, 101)),
    );
    expect(loadedRecord.isEmpty, isFalse);
  });
}
