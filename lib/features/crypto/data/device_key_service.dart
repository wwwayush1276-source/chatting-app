import 'dart:convert';

import 'package:libsignal_protocol_dart/libsignal_protocol_dart.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/errors/app_failure.dart';
import '../../devices/domain/registered_device.dart';
import '../domain/device_key_status.dart';
import 'storage/device_platform.dart';
import 'storage/key_value_store.dart';
import 'storage/secure_signal_store.dart';

class DeviceKeyService {
  DeviceKeyService(
    this._client, {
    SecureKeyValueStore? keyValueStore,
  }) : _keyValueStore = keyValueStore ?? FlutterSecureStorageAdapter();

  final SupabaseClient _client;
  final SecureKeyValueStore _keyValueStore;

  static const int initialPreKeyBatchSize = 25;
  static const int minPreKeyThreshold = 10;

  SecureSignalStore storeForUser(String userId) =>
      SecureSignalStore(userId: userId, storage: _keyValueStore);

  /// Generates Signal Protocol identity, signed prekey, and one-time prekeys
  /// locally on first login on this device, persists private keys in secure
  /// storage, and uploads ONLY public keys and prekeys to Supabase.
  Future<DeviceKeyStatus> ensureDeviceKeysRegistered() async {
    final user = _client.auth.currentUser;
    if (user == null) {
      throw const AppFailure('Sign in before registering device keys.');
    }

    final store = storeForUser(user.id);
    try {
      await store.load();
    } catch (e) {
      throw AppFailure(
        DevicePlatformInfo.isWeb
            ? 'Could not access browser secure storage (requires HTTPS or localhost, and storage enabled): $e'
            : 'Could not access device secure storage: $e',
      );
    }

    var newlyGenerated = false;
    var pendingInitialPreKeys = <PreKeyRecord>[];

    if (!store.isInitialized) {
      newlyGenerated = true;
      final identityKeyPair = generateIdentityKeyPair();
      final registrationId = generateRegistrationId(false);
      final signedPreKey = generateSignedPreKey(identityKeyPair, 1);
      pendingInitialPreKeys = generatePreKeys(1, initialPreKeyBatchSize);

      await store.initializeFresh(
        identityKeyPair: identityKeyPair,
        registrationId: registrationId,
        initialSignedPreKey: signedPreKey,
        initialPreKeys: pendingInitialPreKeys,
      );
    }

    var meta = store.metadata!;

    // Verify existing device registration if we have a cached deviceUuid.
    String? activeDeviceUuid = meta.deviceUuid;
    var serverDeviceName = DevicePlatformInfo.defaultDeviceName;
    var serverPlatform = DevicePlatformInfo.platformName;

    if (activeDeviceUuid != null) {
      try {
        final existing = await _client
            .from('devices')
            .select()
            .eq('id', activeDeviceUuid)
            .eq('user_id', user.id)
            .maybeSingle();

        if (existing == null || existing['revoked_at'] != null) {
          // Device was deleted or revoked from another device; rotate local keys.
          await store.clearAll();
          newlyGenerated = true;
          final freshIdentity = generateIdentityKeyPair();
          final freshRegId = generateRegistrationId(false);
          final freshSigned = generateSignedPreKey(freshIdentity, 1);
          pendingInitialPreKeys = generatePreKeys(1, initialPreKeyBatchSize);

          await store.initializeFresh(
            identityKeyPair: freshIdentity,
            registrationId: freshRegId,
            initialSignedPreKey: freshSigned,
            initialPreKeys: pendingInitialPreKeys,
          );
          activeDeviceUuid = null;
          meta = store.metadata!;
        } else {
          serverDeviceName = existing['device_name'] as String;
          serverPlatform = existing['platform'] as String;
        }
      } on PostgrestException catch (e) {
        throw AppFailure('Failed to verify device registration: ${e.message}');
      }
    }

    final currentIdentity = await store.getIdentityKeyPair();
    final currentSigned = (await store.loadSignedPreKeys()).last;

    if (activeDeviceUuid == null) {
      final payload = buildPublicDevicePayload(
        userId: user.id,
        signalDeviceId: meta.signalDeviceId,
        deviceName: DevicePlatformInfo.defaultDeviceName,
        platform: DevicePlatformInfo.platformName,
        registrationId: meta.registrationId,
        identityKeyPair: currentIdentity,
        signedPreKey: currentSigned,
      );

      try {
        final inserted = await _client
            .from('devices')
            .insert(payload)
            .select()
            .single();

        activeDeviceUuid = inserted['id'] as String;
        serverDeviceName = inserted['device_name'] as String;
        serverPlatform = inserted['platform'] as String;
        await store.setDeviceUuid(activeDeviceUuid);
      } on PostgrestException catch (e) {
        throw AppFailure('Failed to register public device keys: ${e.message}');
      }
    }

    // Check unconsumed one-time prekeys on server and replenish if low.
    final unconsumedCount = await _replenishPreKeysIfNeeded(
      userId: user.id,
      deviceUuid: activeDeviceUuid,
      store: store,
      initialBatch: pendingInitialPreKeys,
    );

    final pubBytes = currentIdentity.getPublicKey().serialize();
    return DeviceKeyStatus(
      deviceUuid: activeDeviceUuid,
      signalDeviceId: meta.signalDeviceId,
      registrationId: meta.registrationId,
      platform: serverPlatform,
      deviceName: serverDeviceName,
      identityKeyPubBase64: base64Encode(pubBytes),
      identityFingerprint: formatFingerprint(
        currentIdentity.getPublicKey().getFingerprint(),
      ),
      signedPreKeyId: currentSigned.id,
      unconsumedPreKeyCount: unconsumedCount,
      newlyGenerated: newlyGenerated,
      isWeb: DevicePlatformInfo.isWeb,
    );
  }

  Future<int> _replenishPreKeysIfNeeded({
    required String userId,
    required String deviceUuid,
    required SecureSignalStore store,
    required List<PreKeyRecord> initialBatch,
  }) async {
    try {
      final existingRows = await _client
          .from('one_time_prekeys')
          .select('key_id')
          .eq('device_uuid', deviceUuid)
          .eq('user_id', userId)
          .isFilter('consumed_at', null);

      var currentCount = (existingRows as List<dynamic>).length;
      if (currentCount >= minPreKeyThreshold) {
        return currentCount;
      }

      List<PreKeyRecord> toUpload;
      if (currentCount == 0 && initialBatch.isNotEmpty) {
        toUpload = initialBatch;
      } else {
        final needed = initialPreKeyBatchSize - currentCount;
        final startId = store.metadata!.nextPreKeyId;
        toUpload = generatePreKeys(startId, needed);
        await store.storePreKeysBatch(toUpload);
        await store.advanceNextPreKeyId(startId + needed);
      }

      final rows = buildPublicPreKeyRows(
        userId: userId,
        deviceUuid: deviceUuid,
        preKeys: toUpload,
      );

      if (rows.isNotEmpty) {
        await _client.from('one_time_prekeys').insert(rows);
        currentCount += rows.length;
      }
      return currentCount;
    } on PostgrestException catch (e) {
      throw AppFailure('Failed to sync one-time prekeys: ${e.message}');
    }
  }

  Future<List<RegisteredDevice>> listOwnDevices() async {
    final user = _client.auth.currentUser;
    if (user == null) return const [];
    try {
      final rows = await _client
          .from('devices')
          .select()
          .eq('user_id', user.id)
          .order('created_at', ascending: false);

      return (rows as List<dynamic>)
          .cast<Map<String, dynamic>>()
          .map(RegisteredDevice.fromMap)
          .toList(growable: false);
    } on PostgrestException catch (e) {
      throw AppFailure('Failed to load devices: ${e.message}');
    }
  }

  Future<void> revokeDevice(String deviceUuid) async {
    final user = _client.auth.currentUser;
    if (user == null) {
      throw const AppFailure('Not authenticated.');
    }
    try {
      await _client
          .from('devices')
          .update({'revoked_at': DateTime.now().toUtc().toIso8601String()})
          .eq('id', deviceUuid)
          .eq('user_id', user.id);

      final store = storeForUser(user.id);
      await store.load();
      if (store.metadata?.deviceUuid == deviceUuid) {
        await store.clearAll();
      }
    } on PostgrestException catch (e) {
      throw AppFailure('Failed to revoke device: ${e.message}');
    }
  }

  /// Pure payload builder containing ONLY public identity & signed prekey material.
  static Map<String, dynamic> buildPublicDevicePayload({
    required String userId,
    required int signalDeviceId,
    required String deviceName,
    required String platform,
    required int registrationId,
    required IdentityKeyPair identityKeyPair,
    required SignedPreKeyRecord signedPreKey,
  }) {
    return {
      'user_id': userId,
      'signal_device_id': signalDeviceId,
      'device_name': deviceName,
      'platform': platform,
      'registration_id': registrationId,
      'identity_key_pub': base64Encode(identityKeyPair.getPublicKey().serialize()),
      'signed_prekey_id': signedPreKey.id,
      'signed_prekey_pub':
          base64Encode(signedPreKey.getKeyPair().publicKey.serialize()),
      'signed_prekey_sig': base64Encode(signedPreKey.signature),
    };
  }

  /// Pure payload builder containing ONLY public one-time prekeys.
  static List<Map<String, dynamic>> buildPublicPreKeyRows({
    required String userId,
    required String deviceUuid,
    required List<PreKeyRecord> preKeys,
  }) {
    return preKeys
        .map(
          (record) => {
            'device_uuid': deviceUuid,
            'user_id': userId,
            'key_id': record.id,
            'public_key': base64Encode(record.getKeyPair().publicKey.serialize()),
          },
        )
        .toList(growable: false);
  }

  static String formatFingerprint(String hexString) {
    final upper = hexString.toUpperCase();
    final buffer = StringBuffer();
    for (var i = 0; i < upper.length; i += 4) {
      if (i > 0) buffer.write(' ');
      final end = (i + 4 < upper.length) ? i + 4 : upper.length;
      buffer.write(upper.substring(i, end));
    }
    return buffer.toString();
  }
}
