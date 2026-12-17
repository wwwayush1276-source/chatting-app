import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:libsignal_protocol_dart/libsignal_protocol_dart.dart';

import 'key_value_store.dart';

class DeviceMetadata {
  const DeviceMetadata({
    this.deviceUuid,
    required this.signalDeviceId,
    required this.registrationId,
    required this.nextPreKeyId,
    required this.nextSignedPreKeyId,
  });

  final String? deviceUuid;
  final int signalDeviceId;
  final int registrationId;
  final int nextPreKeyId;
  final int nextSignedPreKeyId;

  DeviceMetadata copyWith({
    String? deviceUuid,
    bool clearDeviceUuid = false,
    int? signalDeviceId,
    int? registrationId,
    int? nextPreKeyId,
    int? nextSignedPreKeyId,
  }) {
    return DeviceMetadata(
      deviceUuid: clearDeviceUuid ? null : (deviceUuid ?? this.deviceUuid),
      signalDeviceId: signalDeviceId ?? this.signalDeviceId,
      registrationId: registrationId ?? this.registrationId,
      nextPreKeyId: nextPreKeyId ?? this.nextPreKeyId,
      nextSignedPreKeyId: nextSignedPreKeyId ?? this.nextSignedPreKeyId,
    );
  }

  Map<String, dynamic> toJson() => {
        'deviceUuid': deviceUuid,
        'signalDeviceId': signalDeviceId,
        'registrationId': registrationId,
        'nextPreKeyId': nextPreKeyId,
        'nextSignedPreKeyId': nextSignedPreKeyId,
      };

  factory DeviceMetadata.fromJson(Map<String, dynamic> json) {
    return DeviceMetadata(
      deviceUuid: json['deviceUuid'] as String?,
      signalDeviceId: json['signalDeviceId'] as int,
      registrationId: json['registrationId'] as int,
      nextPreKeyId: json['nextPreKeyId'] as int,
      nextSignedPreKeyId: json['nextSignedPreKeyId'] as int,
    );
  }
}

/// Persistent SignalProtocolStore + SenderKeyStore backed by [SecureKeyValueStore]
/// (Android Keystore on Android; WebCrypto AES-GCM + localStorage on Web).
/// Private keys and sender keys never leave the device.
class SecureSignalStore implements SignalProtocolStore, SenderKeyStore {
  SecureSignalStore({
    required this.userId,
    required this.storage,
  });

  final String userId;
  final SecureKeyValueStore storage;

  bool _loaded = false;
  DeviceMetadata? _meta;
  IdentityKeyPair? _identityKeyPair;
  final Map<int, Uint8List> _preKeys = {};
  final Map<int, Uint8List> _signedPreKeys = {};
  final Map<String, Uint8List> _sessions = {};
  final Map<String, Uint8List> _trustedIdentities = {};
  final Map<String, Uint8List> _senderKeys = {};
  final Map<String, List<String>> _distributedSenderTargets = {};

  String get _prefix => 'sig_v1:$userId';
  String get _metaKey => '$_prefix:meta';
  String get _identityKey => '$_prefix:identity';
  String get _preKeysKey => '$_prefix:prekeys';
  String get _signedPreKeysKey => '$_prefix:signed_prekeys';
  String get _sessionsKey => '$_prefix:sessions';
  String get _trustedKey => '$_prefix:trusted';
  String get _senderKeysKey => '$_prefix:sender_keys';
  String get _senderDistKey => '$_prefix:sender_dist';

  bool get isInitialized => _meta != null && _identityKeyPair != null;

  DeviceMetadata? get metadata => _meta;

  Future<void> load() async {
    if (_loaded) return;

    final rawMeta = await storage.read(_metaKey);
    final rawIdentity = await storage.read(_identityKey);

    if (rawMeta != null && rawIdentity != null) {
      _meta = DeviceMetadata.fromJson(
        jsonDecode(rawMeta) as Map<String, dynamic>,
      );
      _identityKeyPair = IdentityKeyPair.fromSerialized(
        base64Decode(rawIdentity),
      );
      await _loadIntMap(_preKeysKey, _preKeys);
      await _loadIntMap(_signedPreKeysKey, _signedPreKeys);
      await _loadStringMap(_sessionsKey, _sessions);
      await _loadStringMap(_trustedKey, _trustedIdentities);
      await _loadStringMap(_senderKeysKey, _senderKeys);
      await _loadStringListMap(_senderDistKey, _distributedSenderTargets);
    }

    _loaded = true;
  }

  Future<void> initializeFresh({
    required IdentityKeyPair identityKeyPair,
    required int registrationId,
    required SignedPreKeyRecord initialSignedPreKey,
    required List<PreKeyRecord> initialPreKeys,
    int? signalDeviceId,
  }) async {
    final random = Random.secure();
    final assignedDeviceId = signalDeviceId ?? (random.nextInt(900000) + 100000);
    final maxPreKeyId = initialPreKeys.isEmpty
        ? 0
        : initialPreKeys.map((k) => k.id).reduce(max);

    _identityKeyPair = identityKeyPair;
    _meta = DeviceMetadata(
      signalDeviceId: assignedDeviceId,
      registrationId: registrationId,
      nextPreKeyId: maxPreKeyId + 1,
      nextSignedPreKeyId: initialSignedPreKey.id + 1,
    );

    _preKeys.clear();
    for (final preKey in initialPreKeys) {
      _preKeys[preKey.id] = preKey.serialize();
    }

    _signedPreKeys.clear();
    _signedPreKeys[initialSignedPreKey.id] = initialSignedPreKey.serialize();

    _sessions.clear();
    _trustedIdentities.clear();
    _senderKeys.clear();
    _distributedSenderTargets.clear();
    _loaded = true;

    await storage.write(_identityKey, base64Encode(identityKeyPair.serialize()));
    await _persistMeta();
    await _persistIntMap(_preKeysKey, _preKeys);
    await _persistIntMap(_signedPreKeysKey, _signedPreKeys);
    await _persistStringMap(_sessionsKey, _sessions);
    await _persistStringMap(_trustedKey, _trustedIdentities);
    await _persistStringMap(_senderKeysKey, _senderKeys);
    await _persistStringListMap(_senderDistKey, _distributedSenderTargets);
  }

  Future<void> setDeviceUuid(String deviceUuid) async {
    final current = _meta;
    if (current == null) {
      throw StateError('Signal store must be initialized before setting UUID.');
    }
    _meta = current.copyWith(deviceUuid: deviceUuid);
    await _persistMeta();
  }

  Future<void> clearDeviceUuid() async {
    final current = _meta;
    if (current == null) return;
    _meta = current.copyWith(clearDeviceUuid: true);
    await _persistMeta();
  }

  Future<void> advanceNextPreKeyId(int nextId) async {
    final current = _meta;
    if (current == null) return;
    _meta = current.copyWith(nextPreKeyId: nextId);
    await _persistMeta();
  }

  Future<void> clearAll() async {
    _meta = null;
    _identityKeyPair = null;
    _preKeys.clear();
    _signedPreKeys.clear();
    _sessions.clear();
    _trustedIdentities.clear();
    _senderKeys.clear();
    _distributedSenderTargets.clear();
    _loaded = false;

    await storage.delete(_metaKey);
    await storage.delete(_identityKey);
    await storage.delete(_preKeysKey);
    await storage.delete(_signedPreKeysKey);
    await storage.delete(_sessionsKey);
    await storage.delete(_trustedKey);
    await storage.delete(_senderKeysKey);
    await storage.delete(_senderDistKey);
  }

  // ---- IdentityKeyStore ----

  @override
  Future<IdentityKeyPair> getIdentityKeyPair() async {
    await load();
    final kp = _identityKeyPair;
    if (kp == null) {
      throw StateError('Local Signal IdentityKeyPair is not initialized.');
    }
    return kp;
  }

  @override
  Future<int> getLocalRegistrationId() async {
    await load();
    final meta = _meta;
    if (meta == null) {
      throw StateError('Local Signal registrationId is not initialized.');
    }
    return meta.registrationId;
  }

  @override
  Future<IdentityKey?> getIdentity(SignalProtocolAddress address) async {
    await load();
    final raw = _trustedIdentities[_addressKey(address)];
    if (raw == null) return null;
    return IdentityKey.fromBytes(raw, 0);
  }

  @override
  Future<bool> isTrustedIdentity(
    SignalProtocolAddress address,
    IdentityKey? identityKey,
    Direction direction,
  ) async {
    if (identityKey == null) return false;
    await load();
    final raw = _trustedIdentities[_addressKey(address)];
    if (raw == null) return true;
    return listEquals(raw, identityKey.serialize());
  }

  @override
  Future<bool> saveIdentity(
    SignalProtocolAddress address,
    IdentityKey? identityKey,
  ) async {
    if (identityKey == null) return false;
    await load();
    final key = _addressKey(address);
    final bytes = identityKey.serialize();
    final existing = _trustedIdentities[key];
    if (existing != null && listEquals(existing, bytes)) {
      return false;
    }
    _trustedIdentities[key] = bytes;
    await _persistStringMap(_trustedKey, _trustedIdentities);
    return true;
  }

  // ---- PreKeyStore ----

  @override
  Future<bool> containsPreKey(int preKeyId) async {
    await load();
    return _preKeys.containsKey(preKeyId);
  }

  @override
  Future<PreKeyRecord> loadPreKey(int preKeyId) async {
    await load();
    final bytes = _preKeys[preKeyId];
    if (bytes == null) {
      throw InvalidKeyIdException('No local prekey record for id $preKeyId');
    }
    return PreKeyRecord.fromBuffer(bytes);
  }

  @override
  Future<void> storePreKey(int preKeyId, PreKeyRecord record) async {
    await load();
    _preKeys[preKeyId] = record.serialize();
    await _persistIntMap(_preKeysKey, _preKeys);
  }

  Future<void> storePreKeysBatch(List<PreKeyRecord> records) async {
    if (records.isEmpty) return;
    await load();
    for (final record in records) {
      _preKeys[record.id] = record.serialize();
    }
    await _persistIntMap(_preKeysKey, _preKeys);
  }

  @override
  Future<void> removePreKey(int preKeyId) async {
    await load();
    if (_preKeys.remove(preKeyId) != null) {
      await _persistIntMap(_preKeysKey, _preKeys);
    }
  }

  // ---- SignedPreKeyStore ----

  @override
  Future<bool> containsSignedPreKey(int signedPreKeyId) async {
    await load();
    return _signedPreKeys.containsKey(signedPreKeyId);
  }

  @override
  Future<SignedPreKeyRecord> loadSignedPreKey(int signedPreKeyId) async {
    await load();
    final bytes = _signedPreKeys[signedPreKeyId];
    if (bytes == null) {
      throw InvalidKeyIdException(
        'No local signed prekey record for id $signedPreKeyId',
      );
    }
    return SignedPreKeyRecord.fromSerialized(bytes);
  }

  @override
  Future<List<SignedPreKeyRecord>> loadSignedPreKeys() async {
    await load();
    return _signedPreKeys.values
        .map(SignedPreKeyRecord.fromSerialized)
        .toList(growable: false);
  }

  @override
  Future<void> storeSignedPreKey(
    int signedPreKeyId,
    SignedPreKeyRecord record,
  ) async {
    await load();
    _signedPreKeys[signedPreKeyId] = record.serialize();
    await _persistIntMap(_signedPreKeysKey, _signedPreKeys);
  }

  @override
  Future<void> removeSignedPreKey(int signedPreKeyId) async {
    await load();
    if (_signedPreKeys.remove(signedPreKeyId) != null) {
      await _persistIntMap(_signedPreKeysKey, _signedPreKeys);
    }
  }

  // ---- SessionStore ----

  @override
  Future<bool> containsSession(SignalProtocolAddress address) async {
    await load();
    return _sessions.containsKey(_addressKey(address));
  }

  @override
  Future<SessionRecord> loadSession(SignalProtocolAddress address) async {
    await load();
    final bytes = _sessions[_addressKey(address)];
    if (bytes == null) {
      return SessionRecord();
    }
    return SessionRecord.fromSerialized(bytes);
  }

  @override
  Future<void> storeSession(
    SignalProtocolAddress address,
    SessionRecord record,
  ) async {
    await load();
    _sessions[_addressKey(address)] = record.serialize();
    await _persistStringMap(_sessionsKey, _sessions);
  }

  @override
  Future<List<int>> getSubDeviceSessions(String name) async {
    await load();
    final ids = <int>[];
    final prefix = '$name:';
    for (final key in _sessions.keys) {
      if (key.startsWith(prefix)) {
        final parsed = int.tryParse(key.substring(prefix.length));
        if (parsed != null && parsed != 1) {
          ids.add(parsed);
        }
      }
    }
    return ids;
  }

  @override
  Future<void> deleteSession(SignalProtocolAddress address) async {
    await load();
    if (_sessions.remove(_addressKey(address)) != null) {
      await _persistStringMap(_sessionsKey, _sessions);
    }
  }

  @override
  Future<void> deleteAllSessions(String name) async {
    await load();
    final prefix = '$name:';
    final before = _sessions.length;
    _sessions.removeWhere((key, _) => key.startsWith(prefix));
    if (_sessions.length != before) {
      await _persistStringMap(_sessionsKey, _sessions);
    }
  }

  // ---- SenderKeyStore ----

  @override
  Future<SenderKeyRecord> loadSenderKey(SenderKeyName senderKeyName) async {
    await load();
    final bytes = _senderKeys[senderKeyName.serialize()];
    if (bytes == null) {
      return SenderKeyRecord();
    }
    return SenderKeyRecord.fromSerialized(bytes);
  }

  @override
  Future<void> storeSenderKey(
    SenderKeyName senderKeyName,
    SenderKeyRecord record,
  ) async {
    await load();
    _senderKeys[senderKeyName.serialize()] = record.serialize();
    await _persistStringMap(_senderKeysKey, _senderKeys);
  }

  Future<Set<String>> getDistributedTargets(String groupEpochKey) async {
    await load();
    return (_distributedSenderTargets[groupEpochKey] ?? const []).toSet();
  }

  Future<void> markTargetsDistributed(
    String groupEpochKey,
    Iterable<String> deviceUuids,
  ) async {
    await load();
    final current =
        (_distributedSenderTargets[groupEpochKey] ?? const <String>[]).toSet();
    final before = current.length;
    current.addAll(deviceUuids);
    if (current.length == before) return;
    _distributedSenderTargets[groupEpochKey] = current.toList(growable: false);
    await _persistStringListMap(_senderDistKey, _distributedSenderTargets);
  }

  // ---- Helpers ----

  String _addressKey(SignalProtocolAddress address) =>
      '${address.getName()}:${address.getDeviceId()}';

  Future<void> _persistMeta() async {
    final meta = _meta;
    if (meta == null) return;
    await storage.write(_metaKey, jsonEncode(meta.toJson()));
  }

  Future<void> _loadIntMap(String key, Map<int, Uint8List> target) async {
    target.clear();
    final raw = await storage.read(key);
    if (raw == null || raw.isEmpty) return;
    final decoded = jsonDecode(raw) as Map<String, dynamic>;
    for (final entry in decoded.entries) {
      final id = int.tryParse(entry.key);
      if (id != null && entry.value is String) {
        target[id] = base64Decode(entry.value as String);
      }
    }
  }

  Future<void> _persistIntMap(String key, Map<int, Uint8List> source) async {
    final encoded = <String, String>{
      for (final entry in source.entries)
        entry.key.toString(): base64Encode(entry.value),
    };
    await storage.write(key, jsonEncode(encoded));
  }

  Future<void> _loadStringMap(String key, Map<String, Uint8List> target) async {
    target.clear();
    final raw = await storage.read(key);
    if (raw == null || raw.isEmpty) return;
    final decoded = jsonDecode(raw) as Map<String, dynamic>;
    for (final entry in decoded.entries) {
      if (entry.value is String) {
        target[entry.key] = base64Decode(entry.value as String);
      }
    }
  }

  Future<void> _persistStringMap(
    String key,
    Map<String, Uint8List> source,
  ) async {
    final encoded = <String, String>{
      for (final entry in source.entries) entry.key: base64Encode(entry.value),
    };
    await storage.write(key, jsonEncode(encoded));
  }

  Future<void> _loadStringListMap(
    String key,
    Map<String, List<String>> target,
  ) async {
    target.clear();
    final raw = await storage.read(key);
    if (raw == null || raw.isEmpty) return;
    final decoded = jsonDecode(raw) as Map<String, dynamic>;
    for (final entry in decoded.entries) {
      if (entry.value is List) {
        target[entry.key] =
            (entry.value as List).cast<String>().toList(growable: false);
      }
    }
  }

  Future<void> _persistStringListMap(
    String key,
    Map<String, List<String>> source,
  ) async {
    await storage.write(key, jsonEncode(source));
  }
}
