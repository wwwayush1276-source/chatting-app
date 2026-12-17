import 'dart:io' show Platform;

class DevicePlatformInfo {
  DevicePlatformInfo._();

  static String get platformName => Platform.isAndroid ? 'android' : 'android';

  static String get defaultDeviceName {
    if (Platform.isAndroid) {
      return 'Android Device';
    }
    return 'Native Device';
  }

  static bool get isWeb => false;
}
