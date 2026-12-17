class RegisteredDevice {
  const RegisteredDevice({
    required this.id,
    required this.userId,
    required this.signalDeviceId,
    required this.deviceName,
    required this.platform,
    required this.registrationId,
    required this.identityKeyPub,
    required this.signedPreKeyId,
    required this.signedPreKeyPub,
    required this.signedPreKeySig,
    required this.createdAt,
    this.revokedAt,
  });

  final String id;
  final String userId;
  final int signalDeviceId;
  final String deviceName;
  final String platform;
  final int registrationId;
  final String identityKeyPub;
  final int signedPreKeyId;
  final String signedPreKeyPub;
  final String signedPreKeySig;
  final DateTime createdAt;
  final DateTime? revokedAt;

  bool get isActive => revokedAt == null;

  factory RegisteredDevice.fromMap(Map<String, dynamic> map) {
    return RegisteredDevice(
      id: map['id'] as String,
      userId: map['user_id'] as String,
      signalDeviceId: map['signal_device_id'] as int,
      deviceName: map['device_name'] as String,
      platform: map['platform'] as String,
      registrationId: map['registration_id'] as int,
      identityKeyPub: map['identity_key_pub'] as String,
      signedPreKeyId: map['signed_prekey_id'] as int,
      signedPreKeyPub: map['signed_prekey_pub'] as String,
      signedPreKeySig: map['signed_prekey_sig'] as String,
      createdAt: DateTime.parse(map['created_at'] as String),
      revokedAt: map['revoked_at'] != null
          ? DateTime.parse(map['revoked_at'] as String)
          : null,
    );
  }
}
