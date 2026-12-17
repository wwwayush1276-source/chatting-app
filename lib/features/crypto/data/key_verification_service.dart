import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:libsignal_protocol_dart/libsignal_protocol_dart.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/errors/app_failure.dart';
import 'storage/key_value_store.dart';
import 'storage/secure_signal_store.dart';

enum KeyTrustStatus { noPeerKeys, unverified, verified, changed }

class PeerDeviceKeyInfo {
  const PeerDeviceKeyInfo({
    required this.signalDeviceId,
    required this.identityKeyPubBase64,
  });

  final int signalDeviceId;
  final String identityKeyPubBase64;
}

class PeerSafetyState {
  const PeerSafetyState({
    required this.peerUserId,
    required this.safetyNumberDigits,
    required this.formattedSafetyNumber,
    required this.trustStatus,
    required this.wasPreviouslyVerified,
    required this.peerDevices,
    this.verifiedAt,
  });

  final String peerUserId;
  final String safetyNumberDigits;
  final String formattedSafetyNumber;
  final KeyTrustStatus trustStatus;
  final bool wasPreviouslyVerified;
  final List<PeerDeviceKeyInfo> peerDevices;
  final DateTime? verifiedAt;

  List<String> get sortedIdentityKeys =>
      peerDevices.map((d) => d.identityKeyPubBase64).toList()..sort();
}

class KeyVerificationService {
  KeyVerificationService(
    this._client, {
    SecureKeyValueStore? keyValueStore,
  }) : _storage = keyValueStore ?? FlutterSecureStorageAdapter();

  final SupabaseClient _client;
  final SecureKeyValueStore _storage;

  static const int safetyNumberIterations = 5200;

  String _storageKey(String myUserId, String peerUserId) =>
      'safety_v1:$myUserId:$peerUserId';

  /// Blocks outbound encryption when a previously seen contact's identity key
  /// has changed and has not yet been reviewed/verified by the user.
  Future<void> assertTrustedBeforeSend(String peerUserId) async {
    final state = await inspectPeerSafety(peerUserId);
    if (state.trustStatus == KeyTrustStatus.changed) {
      throw const AppFailure(
        'Security warning: this contact\'s safety number changed. Open "Verify safety number" to confirm their new key before sending.',
      );
    }
  }

  Future<PeerSafetyState> inspectPeerSafety(String peerUserId) async {
    final myUid = _client.auth.currentUser?.id;
    if (myUid == null) {
      throw const AppFailure('Sign in before checking safety numbers.');
    }

    final store = SecureSignalStore(userId: myUid, storage: _storage);
    await store.load();
    if (!store.isInitialized) {
      throw const AppFailure('Local Signal keys are not initialized yet.');
    }
    final myIdentity = (await store.getIdentityKeyPair()).getPublicKey();

    try {
      final rows = await _client
          .from('devices')
          .select('signal_device_id, identity_key_pub')
          .eq('user_id', peerUserId)
          .isFilter('revoked_at', null);

      final peerDevices = (rows as List<dynamic>)
          .cast<Map<String, dynamic>>()
          .map(
            (r) => PeerDeviceKeyInfo(
              signalDeviceId: r['signal_device_id'] as int,
              identityKeyPubBase64: r['identity_key_pub'] as String,
            ),
          )
          .toList(growable: false);

      return await evaluatePeerDevices(
        myUserId: myUid,
        myIdentityKey: myIdentity,
        peerUserId: peerUserId,
        peerDevices: peerDevices,
      );
    } on PostgrestException catch (e) {
      throw AppFailure('Failed to fetch peer security keys: ${e.message}');
    }
  }

  /// Evaluates peer keys against previously stored keys in secure storage
  /// and detects key changes.
  Future<PeerSafetyState> evaluatePeerDevices({
    required String myUserId,
    required IdentityKey myIdentityKey,
    required String peerUserId,
    required List<PeerDeviceKeyInfo> peerDevices,
  }) async {
    if (peerDevices.isEmpty) {
      return PeerSafetyState(
        peerUserId: peerUserId,
        safetyNumberDigits: '',
        formattedSafetyNumber: '',
        trustStatus: KeyTrustStatus.noPeerKeys,
        wasPreviouslyVerified: false,
        peerDevices: const [],
      );
    }

    final remoteIdentityKeys = peerDevices
        .map((d) => IdentityKey.fromBytes(base64Decode(d.identityKeyPubBase64), 0))
        .toList(growable: false);

    final digits = computeSafetyNumber(
      localUserId: myUserId,
      localIdentityKey: myIdentityKey,
      remoteUserId: peerUserId,
      remoteIdentityKeys: remoteIdentityKeys,
    );

    final currentSorted =
        peerDevices.map((d) => d.identityKeyPubBase64).toList()..sort();

    final rawSaved = await _storage.read(_storageKey(myUserId, peerUserId));
    if (rawSaved == null || rawSaved.isEmpty) {
      await _storage.write(
        _storageKey(myUserId, peerUserId),
        jsonEncode({
          'keys': currentSorted,
          'verified': false,
        }),
      );
      return PeerSafetyState(
        peerUserId: peerUserId,
        safetyNumberDigits: digits,
        formattedSafetyNumber: formatSafetyNumber(digits),
        trustStatus: KeyTrustStatus.unverified,
        wasPreviouslyVerified: false,
        peerDevices: peerDevices,
      );
    }

    final decoded = jsonDecode(rawSaved) as Map<String, dynamic>;
    final savedKeys = (decoded['keys'] as List<dynamic>).cast<String>();
    final wasVerified = (decoded['verified'] as bool?) ?? false;
    final verifiedAt = decoded['verifiedAt'] != null
        ? DateTime.parse(decoded['verifiedAt'] as String).toLocal()
        : null;

    if (!listEquals(savedKeys, currentSorted)) {
      return PeerSafetyState(
        peerUserId: peerUserId,
        safetyNumberDigits: digits,
        formattedSafetyNumber: formatSafetyNumber(digits),
        trustStatus: KeyTrustStatus.changed,
        wasPreviouslyVerified: wasVerified,
        peerDevices: peerDevices,
        verifiedAt: verifiedAt,
      );
    }

    return PeerSafetyState(
      peerUserId: peerUserId,
      safetyNumberDigits: digits,
      formattedSafetyNumber: formatSafetyNumber(digits),
      trustStatus:
          wasVerified ? KeyTrustStatus.verified : KeyTrustStatus.unverified,
      wasPreviouslyVerified: wasVerified,
      peerDevices: peerDevices,
      verifiedAt: verifiedAt,
    );
  }

  Future<PeerSafetyState> saveTrustDecision(
    PeerSafetyState state, {
    required bool verified,
    bool resetSessionsIfChanged = true,
    String? myUserId,
  }) async {
    final myUid = myUserId ?? _client.auth.currentUser?.id;
    if (myUid == null) {
      throw const AppFailure('Not authenticated.');
    }

    final now = DateTime.now().toUtc();
    await _storage.write(
      _storageKey(myUid, state.peerUserId),
      jsonEncode({
        'keys': state.sortedIdentityKeys,
        'verified': verified,
        if (verified) 'verifiedAt': now.toIso8601String(),
      }),
    );

    if (resetSessionsIfChanged && state.trustStatus == KeyTrustStatus.changed) {
      final store = SecureSignalStore(userId: myUid, storage: _storage);
      await store.load();
      await store.deleteAllSessions(state.peerUserId);
      for (final device in state.peerDevices) {
        final addr = SignalProtocolAddress(
          state.peerUserId,
          device.signalDeviceId,
        );
        final idKey = IdentityKey.fromBytes(
          base64Decode(device.identityKeyPubBase64),
          0,
        );
        await store.saveIdentity(addr, idKey);
      }
    }

    return PeerSafetyState(
      peerUserId: state.peerUserId,
      safetyNumberDigits: state.safetyNumberDigits,
      formattedSafetyNumber: state.formattedSafetyNumber,
      trustStatus:
          verified ? KeyTrustStatus.verified : KeyTrustStatus.unverified,
      wasPreviouslyVerified: verified,
      peerDevices: state.peerDevices,
      verifiedAt: verified ? now.toLocal() : null,
    );
  }

  static String computeSafetyNumber({
    required String localUserId,
    required IdentityKey localIdentityKey,
    required String remoteUserId,
    required List<IdentityKey> remoteIdentityKeys,
  }) {
    final generator = NumericFingerprintGenerator(safetyNumberIterations);
    final fp = generator.createListFor(
      NumericFingerprintGenerator.fingerprintVersion,
      Uint8List.fromList(utf8.encode(localUserId)),
      [localIdentityKey],
      Uint8List.fromList(utf8.encode(remoteUserId)),
      remoteIdentityKeys,
    );
    return fp.displayableFingerprint.getDisplayText();
  }

  static String formatSafetyNumber(String digits) {
    final sb = StringBuffer();
    for (var i = 0; i < digits.length; i += 5) {
      if (i > 0) {
        sb.write((i % 20 == 0) ? '\n' : ' ');
      }
      final end = (i + 5 < digits.length) ? i + 5 : digits.length;
      sb.write(digits.substring(i, end));
    }
    return sb.toString();
  }
}
