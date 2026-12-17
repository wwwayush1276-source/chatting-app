class DevicePlatformInfo {
  DevicePlatformInfo._();

  static String get platformName => 'web';

  static String get defaultDeviceName {
    final host = Uri.base.host;
    final port = Uri.base.hasPort ? ':${Uri.base.port}' : '';
    return host.isNotEmpty ? 'Web ($host$port)' : 'Web Browser';
  }

  static bool get isWeb => true;
}
