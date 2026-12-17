class DeviceKeyStatus {
  const DeviceKeyStatus({
    required this.deviceUuid,
    required this.signalDeviceId,
    required this.registrationId,
    required this.platform,
    required this.deviceName,
    required this.identityKeyPubBase64,
    required this.identityFingerprint,
    required this.signedPreKeyId,
    required this.unconsumedPreKeyCount,
    required this.newlyGenerated,
    required this.isWeb,
  });

  final String deviceUuid;
  final int signalDeviceId;
  final int registrationId;
  final String platform;
  final String deviceName;
  final String identityKeyPubBase64;
  final String identityFingerprint;
  final int signedPreKeyId;
  final int unconsumedPreKeyCount;
  final bool newlyGenerated;
  final bool isWeb;
}
