import 'dart:convert';
import 'dart:typed_data';

import 'package:libsignal_protocol_dart/libsignal_protocol_dart.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/errors/app_failure.dart';
import '../domain/signal_decrypted_payload.dart';
import 'storage/secure_signal_store.dart';

class RemoteDeviceTarget {
  const RemoteDeviceTarget({
    required this.deviceUuid,
    required this.userId,
    required this.signalDeviceId,
  });

  final String deviceUuid;
  final String userId;
  final int signalDeviceId;
}

class ClaimedPreKeyBundleData {
  const ClaimedPreKeyBundleData({
    required this.deviceUuid,
    required this.userId,
    required this.signalDeviceId,
    required this.registrationId,
    required this.identityKeyPubBase64,
    required this.signedPreKeyId,
    required this.signedPreKeyPubBase64,
    required this.signedPreKeySigBase64,
    this.oneTimePreKeyId,
    this.oneTimePreKeyPubBase64,
  });

  final String deviceUuid;
  final String userId;
  final int signalDeviceId;
  final int registrationId;
  final String identityKeyPubBase64;
  final int signedPreKeyId;
  final String signedPreKeyPubBase64;
  final String signedPreKeySigBase64;
  final int? oneTimePreKeyId;
  final String? oneTimePreKeyPubBase64;

  factory ClaimedPreKeyBundleData.fromMap(Map<String, dynamic> map) {
    return ClaimedPreKeyBundleData(
      deviceUuid: map['device_uuid'] as String,
      userId: map['user_id'] as String,
      signalDeviceId: map['signal_device_id'] as int,
      registrationId: map['registration_id'] as int,
      identityKeyPubBase64: map['identity_key_pub'] as String,
      signedPreKeyId: map['signed_prekey_id'] as int,
      signedPreKeyPubBase64: map['signed_prekey_pub'] as String,
      signedPreKeySigBase64: map['signed_prekey_sig'] as String,
      oneTimePreKeyId: map['one_time_prekey_id'] as int?,
      oneTimePreKeyPubBase64: map['one_time_prekey_pub'] as String?,
    );
  }

  PreKeyBundle toSignalBundle() {
    final oneTimePub = oneTimePreKeyPubBase64 != null
        ? Curve.decodePoint(base64Decode(oneTimePreKeyPubBase64!), 0)
        : null;

    return PreKeyBundle(
      registrationId,
      signalDeviceId,
      oneTimePreKeyId ?? 0,
      oneTimePub,
      signedPreKeyId,
      Curve.decodePoint(base64Decode(signedPreKeyPubBase64), 0),
      base64Decode(signedPreKeySigBase64),
      IdentityKey.fromBytes(base64Decode(identityKeyPubBase64), 0),
    );
  }
}

class EncryptedEnvelope {
  const EncryptedEnvelope({
    required this.recipientUserId,
    required this.recipientDeviceUuid,
    required this.protocolType,
    required this.ciphertextBase64,
  });

  final String recipientUserId;
  final String recipientDeviceUuid;
  final String protocolType;
  final String ciphertextBase64;

  Map<String, dynamic> toRpcJson() => {
        'recipient_user_id': recipientUserId,
        'recipient_device_uuid': recipientDeviceUuid,
        'protocol_type': protocolType,
        'ciphertext': ciphertextBase64,
      };
}

class GroupEncryptionBatch {
  const GroupEncryptionBatch({
    required this.groupEpochKey,
    required this.distributionEnvelopes,
    required this.groupEnvelopes,
    required this.newlyDistributedDeviceUuids,
  });

  final String groupEpochKey;
  final List<EncryptedEnvelope> distributionEnvelopes;
  final List<EncryptedEnvelope> groupEnvelopes;
  final List<String> newlyDistributedDeviceUuids;
}

typedef PreKeyBundleFetcher = Future<ClaimedPreKeyBundleData> Function(
  String targetDeviceUuid,
);

class SignalProtocolService {
  SignalProtocolService(
    this._client, {
    this.bundleFetcher,
  });

  final SupabaseClient _client;
  final PreKeyBundleFetcher? bundleFetcher;

  Future<ClaimedPreKeyBundleData> _claimBundle(String targetDeviceUuid) async {
    final fetcher = bundleFetcher;
    if (fetcher != null) {
      return fetcher(targetDeviceUuid);
    }
    try {
      final rows = await _client.rpc(
        'claim_prekey_bundle',
        params: {'target_device_uuid': targetDeviceUuid},
      );
      final list = (rows as List<dynamic>).cast<Map<String, dynamic>>();
      if (list.isEmpty) {
        throw const AppFailure('Target device key bundle not found.');
      }
      return ClaimedPreKeyBundleData.fromMap(list.first);
    } on PostgrestException catch (e) {
      throw AppFailure('Failed to claim recipient prekey bundle: ${e.message}');
    }
  }

  Future<List<EncryptedEnvelope>> encryptPayload({
    required SecureSignalStore store,
    required List<RemoteDeviceTarget> targets,
    required Map<String, dynamic> payload,
  }) async {
    final payloadBytes = Uint8List.fromList(utf8.encode(jsonEncode(payload)));

    final envelopes = <EncryptedEnvelope>[];
    for (final target in targets) {
      final address = SignalProtocolAddress(
        target.userId,
        target.signalDeviceId,
      );

      if (!await store.containsSession(address)) {
        final bundleData = await _claimBundle(target.deviceUuid);
        final builder = SessionBuilder.fromSignalStore(store, address);
        await builder.processPreKeyBundle(bundleData.toSignalBundle());
      }

      final cipher = SessionCipher.fromStore(store, address);
      final encrypted = await cipher.encrypt(payloadBytes);
      final protocolType =
          encrypted.getType() == CiphertextMessage.prekeyType
              ? 'prekey'
              : 'whisper';

      envelopes.add(
        EncryptedEnvelope(
          recipientUserId: target.userId,
          recipientDeviceUuid: target.deviceUuid,
          protocolType: protocolType,
          ciphertextBase64: base64Encode(encrypted.serialize()),
        ),
      );
    }

    return envelopes;
  }

  Future<List<EncryptedEnvelope>> encryptTextMessage({
    required SecureSignalStore store,
    required List<RemoteDeviceTarget> targets,
    required String text,
    required DateTime sentAt,
    String? replyToMessageId,
    String? replyToSnippet,
    String? replyToSenderId,
  }) {
    return encryptPayload(
      store: store,
      targets: targets,
      payload: {
        'v': 1,
        'type': 'text',
        'text': text,
        'sentAt': sentAt.toUtc().toIso8601String(),
        'replyToMessageId': ?replyToMessageId,
        'replyToSnippet': ?replyToSnippet,
        'replyToSenderId': ?replyToSenderId,
      },
    );
  }

  /// Distributes SenderKeyDistributionMessage over pairwise Double Ratchet
  /// sessions to any member devices that do not yet have this epoch's SenderKey,
  /// then encrypts [payload] once with [GroupCipher].
  Future<GroupEncryptionBatch> encryptGroupPayload({
    required SecureSignalStore store,
    required String conversationId,
    required int senderKeyEpoch,
    required String senderUserId,
    required int senderSignalDeviceId,
    required List<RemoteDeviceTarget> targets,
    required Map<String, dynamic> payload,
  }) async {
    final groupEpochKey = '$conversationId:$senderKeyEpoch';
    final myAddress = SignalProtocolAddress(senderUserId, senderSignalDeviceId);
    final senderKeyName = SenderKeyName(groupEpochKey, myAddress);

    final alreadyDistributed =
        await store.getDistributedTargets(groupEpochKey);
    final missingTargets = targets
        .where((t) => !alreadyDistributed.contains(t.deviceUuid))
        .toList(growable: false);

    final groupBuilder = GroupSessionBuilder(store);
    final distributionMsg = await groupBuilder.create(senderKeyName);

    var distEnvelopes = const <EncryptedEnvelope>[];
    if (missingTargets.isNotEmpty) {
      distEnvelopes = await encryptPayload(
        store: store,
        targets: missingTargets,
        payload: {
          'v': 1,
          'type': 'sk_dist',
          'groupId': groupEpochKey,
          'distributionBase64': base64Encode(distributionMsg.serialize()),
        },
      );
    }

    final payloadBytes = Uint8List.fromList(utf8.encode(jsonEncode(payload)));
    final groupCipher = GroupCipher(store, senderKeyName);
    final senderKeyBytes = await groupCipher.encrypt(payloadBytes);
    final wrappedCiphertext =
        'v1:$senderKeyEpoch:${base64Encode(senderKeyBytes)}';

    final groupEnvelopes = targets
        .map(
          (t) => EncryptedEnvelope(
            recipientUserId: t.userId,
            recipientDeviceUuid: t.deviceUuid,
            protocolType: 'sender_key',
            ciphertextBase64: wrappedCiphertext,
          ),
        )
        .toList(growable: false);

    return GroupEncryptionBatch(
      groupEpochKey: groupEpochKey,
      distributionEnvelopes: distEnvelopes,
      groupEnvelopes: groupEnvelopes,
      newlyDistributedDeviceUuids:
          missingTargets.map((t) => t.deviceUuid).toList(growable: false),
    );
  }

  Future<void> processSenderKeyDistribution({
    required SecureSignalStore store,
    required String groupId,
    required String senderUserId,
    required int senderSignalDeviceId,
    required String distributionBase64,
  }) async {
    final senderKeyName = SenderKeyName(
      groupId,
      SignalProtocolAddress(senderUserId, senderSignalDeviceId),
    );
    final wrapper = SenderKeyDistributionMessageWrapper.fromSerialized(
      base64Decode(distributionBase64),
    );
    await GroupSessionBuilder(store).process(senderKeyName, wrapper);
  }

  Future<SignalDecryptedPayload> decryptPayload({
    required SecureSignalStore store,
    required String conversationId,
    required String senderUserId,
    required int senderSignalDeviceId,
    required String protocolType,
    required String ciphertextBase64,
    int fallbackGroupEpoch = 1,
  }) async {
    final address = SignalProtocolAddress(senderUserId, senderSignalDeviceId);

    Uint8List plaintextBytes;
    if (protocolType == 'prekey') {
      final cipher = SessionCipher.fromStore(store, address);
      plaintextBytes =
          await cipher.decrypt(PreKeySignalMessage(base64Decode(ciphertextBase64)));
    } else if (protocolType == 'whisper') {
      final cipher = SessionCipher.fromStore(store, address);
      plaintextBytes = await cipher
          .decryptFromSignal(SignalMessage.fromSerialized(base64Decode(ciphertextBase64)));
    } else if (protocolType == 'sender_key') {
      final parsed = parseSenderKeyCiphertext(
        ciphertextBase64,
        fallbackEpoch: fallbackGroupEpoch,
      );
      final senderKeyName = SenderKeyName(
        '$conversationId:${parsed.epoch}',
        address,
      );
      final groupCipher = GroupCipher(store, senderKeyName);
      plaintextBytes = await groupCipher.decrypt(parsed.rawMessageBytes);
    } else {
      throw AppFailure('Unsupported Signal protocol type: $protocolType');
    }

    final decoded = utf8.decode(plaintextBytes);
    try {
      final json = jsonDecode(decoded);
      if (json is Map<String, dynamic>) {
        return SignalDecryptedPayload.fromMap(json);
      }
    } catch (_) {
      // Fallback if plain UTF-8 text was encrypted directly.
    }
    return SignalDecryptedPayload(
      type: SignalPayloadType.text,
      text: decoded,
    );
  }

  Future<String> decryptTextMessage({
    required SecureSignalStore store,
    required String senderUserId,
    required int senderSignalDeviceId,
    required String protocolType,
    required String ciphertextBase64,
    String conversationId = '',
  }) async {
    final payload = await decryptPayload(
      store: store,
      conversationId: conversationId,
      senderUserId: senderUserId,
      senderSignalDeviceId: senderSignalDeviceId,
      protocolType: protocolType,
      ciphertextBase64: ciphertextBase64,
    );
    return payload.text;
  }

  static ({int epoch, Uint8List rawMessageBytes}) parseSenderKeyCiphertext(
    String value, {
    int fallbackEpoch = 1,
  }) {
    if (value.startsWith('v1:')) {
      final firstColon = 2;
      final secondColon = value.indexOf(':', firstColon + 1);
      if (secondColon > firstColon) {
        final epoch =
            int.tryParse(value.substring(firstColon + 1, secondColon)) ??
                fallbackEpoch;
        final b64 = value.substring(secondColon + 1);
        return (epoch: epoch, rawMessageBytes: base64Decode(b64));
      }
    }
    return (epoch: fallbackEpoch, rawMessageBytes: base64Decode(value));
  }
}
