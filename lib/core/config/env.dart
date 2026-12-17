import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';

class AppEnv {
  AppEnv._();

  static const String _placeholderUrl = 'https://your-project-ref.supabase.co';
  static const String _placeholderKey = 'your-supabase-anon-key';

  static const String _defineUrl = String.fromEnvironment('SUPABASE_URL');
  static const String _defineAnonKey =
      String.fromEnvironment('SUPABASE_ANON_KEY');
  static const String _defineRedirectUrl =
      String.fromEnvironment('AUTH_REDIRECT_URL');

  static const String _defineFbApiKey =
      String.fromEnvironment('FIREBASE_API_KEY');
  static const String _defineFbAppId = String.fromEnvironment('FIREBASE_APP_ID');
  static const String _defineFbSenderId =
      String.fromEnvironment('FIREBASE_MESSAGING_SENDER_ID');
  static const String _defineFbProjectId =
      String.fromEnvironment('FIREBASE_PROJECT_ID');
  static const String _defineFbVapidKey =
      String.fromEnvironment('FIREBASE_VAPID_KEY');

  static Future<void> load() async {
    try {
      await dotenv.load(fileName: '.env');
    } catch (_) {
      // Allow running with --dart-define even when .env is absent.
    }
  }

  static String _readDotEnv(String key) {
    if (!dotenv.isInitialized) return '';
    return (dotenv.maybeGet(key) ?? '').trim();
  }

  static String _read(String defineValue, String envKey) {
    if (defineValue.isNotEmpty) return defineValue.trim();
    return _readDotEnv(envKey);
  }

  static String get supabaseUrl => _read(_defineUrl, 'SUPABASE_URL');

  static String get supabaseAnonKey => _read(_defineAnonKey, 'SUPABASE_ANON_KEY');

  static String get authRedirectUrl {
    if (kIsWeb) {
      return Uri.base.origin;
    }
    final fromEnv = _read(_defineRedirectUrl, 'AUTH_REDIRECT_URL');
    return fromEnv.isNotEmpty ? fromEnv : 'com.securechat.app://login-callback';
  }

  static String get firebaseApiKey => _read(_defineFbApiKey, 'FIREBASE_API_KEY');
  static String get firebaseAppId => _read(_defineFbAppId, 'FIREBASE_APP_ID');
  static String get firebaseMessagingSenderId =>
      _read(_defineFbSenderId, 'FIREBASE_MESSAGING_SENDER_ID');
  static String get firebaseProjectId =>
      _read(_defineFbProjectId, 'FIREBASE_PROJECT_ID');
  static String get firebaseVapidKey =>
      _read(_defineFbVapidKey, 'FIREBASE_VAPID_KEY');

  static bool get isFirebaseConfigured =>
      firebaseApiKey.isNotEmpty &&
      firebaseAppId.isNotEmpty &&
      firebaseMessagingSenderId.isNotEmpty &&
      firebaseProjectId.isNotEmpty;

  static bool isSecretKeyValue(String rawKey) {
    final key = rawKey.trim();
    if (key.isEmpty) return false;
    if (key.startsWith('sb_secret_') || key.contains('service_role')) {
      return true;
    }
    // Check legacy Supabase service_role JWTs (`role: service_role` in payload).
    final parts = key.split('.');
    if (parts.length == 3) {
      try {
        final normalized = base64Url.normalize(parts[1]);
        final payload = utf8.decode(base64Url.decode(normalized));
        final decoded = jsonDecode(payload);
        if (decoded is Map<String, dynamic> &&
            decoded['role'] == 'service_role') {
          return true;
        }
      } catch (_) {}
    }
    return false;
  }

  static bool isAllowedSupabaseUrl(String rawUrl) {
    final uri = Uri.tryParse(rawUrl.trim());
    if (uri == null || uri.host.isEmpty) return false;
    if (uri.scheme == 'https') return true;
    if (uri.scheme == 'http') {
      final host = uri.host.toLowerCase();
      return host == 'localhost' ||
          host == '127.0.0.1' ||
          host == '::1' ||
          host == '10.0.2.2';
    }
    return false;
  }

  static bool get hasSecretKeyLeak =>
      isSecretKeyValue(supabaseAnonKey) ||
      _readDotEnv('SUPABASE_SERVICE_ROLE_KEY').isNotEmpty ||
      _readDotEnv('FCM_PRIVATE_KEY').isNotEmpty;

  static bool get isConfigured {
    if (supabaseUrl.isEmpty || supabaseAnonKey.isEmpty) return false;
    if (supabaseUrl == _placeholderUrl || supabaseAnonKey == _placeholderKey) {
      return false;
    }
    if (hasSecretKeyLeak) return false;
    return isAllowedSupabaseUrl(supabaseUrl);
  }
}
