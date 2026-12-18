import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/config/env.dart';
import '../../chat/data/message_repository.dart';

@pragma('vm:entry-point')
Future<void> firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  // Zero-plaintext wake-up payload only: `{ conversation_id, message_id }`.
  // Full decryption happens when the app syncs over RLS on wake/resume.
}

enum PushRegistrationStatus {
  active,
  permissionDenied,
  notConfigured,
  unavailable,
}

class PushWakeupEvent {
  const PushWakeupEvent({
    required this.conversationId,
    required this.messageId,
    this.eventType = 'new_encrypted_message',
    this.callId,
    this.callType,
    this.decryptedPreview,
  });

  final String conversationId;
  final String messageId;
  final String eventType;
  final String? callId;
  final String? callType;
  final String? decryptedPreview;
}

class FcmService {
  FcmService(
    this._client, {
    this.messageRepository,
  });

  final SupabaseClient _client;
  final MessageRepository? messageRepository;

  final _wakeupController = StreamController<PushWakeupEvent>.broadcast();
  StreamSubscription<String>? _tokenRefreshSub;
  StreamSubscription<RemoteMessage>? _foregroundSub;
  String? _currentToken;
  PushRegistrationStatus _status = PushRegistrationStatus.notConfigured;

  Stream<PushWakeupEvent> get wakeupStream => _wakeupController.stream;
  PushRegistrationStatus get status => _status;
  String? get currentToken => _currentToken;

  Future<PushRegistrationStatus> initializeForDevice(String deviceUuid) async {
    final uid = _client.auth.currentUser?.id;
    if (uid == null) {
      _status = PushRegistrationStatus.unavailable;
      return _status;
    }

    if (!AppEnv.isFirebaseConfigured) {
      _status = PushRegistrationStatus.notConfigured;
      return _status;
    }

    try {
      if (Firebase.apps.isEmpty) {
        await Firebase.initializeApp(
          options: FirebaseOptions(
            apiKey: AppEnv.firebaseApiKey,
            appId: AppEnv.firebaseAppId,
            messagingSenderId: AppEnv.firebaseMessagingSenderId,
            projectId: AppEnv.firebaseProjectId,
          ),
        );
      }

      FirebaseMessaging.onBackgroundMessage(firebaseMessagingBackgroundHandler);

      final messaging = FirebaseMessaging.instance;
      final settings = await messaging.requestPermission(
        alert: true,
        badge: true,
        sound: true,
      );

      if (settings.authorizationStatus == AuthorizationStatus.denied) {
        _status = PushRegistrationStatus.permissionDenied;
        return _status;
      }

      await _tokenRefreshSub?.cancel();
      _tokenRefreshSub = messaging.onRegistered.listen((newToken) async {
        if (newToken.isEmpty) return;
        _currentToken = newToken;
        await _saveToken(deviceUuid: deviceUuid, userId: uid, token: newToken);
      });

      await messaging.register(
        vapidKey: kIsWeb && AppEnv.firebaseVapidKey.isNotEmpty
            ? AppEnv.firebaseVapidKey
            : null,
      );

      await _foregroundSub?.cancel();
      _foregroundSub = FirebaseMessaging.onMessage.listen((msg) async {
        final type = (msg.data['type'] as String?) ?? 'new_encrypted_message';
        final convId = msg.data['conversation_id'] as String?;
        final msgId = msg.data['message_id'] as String?;
        final callId = msg.data['call_id'] as String?;
        final callType = msg.data['call_type'] as String?;
        if (convId == null || convId.isEmpty) return;

        if (type == 'incoming_call') {
          if (!_wakeupController.isClosed) {
            _wakeupController.add(
              PushWakeupEvent(
                conversationId: convId,
                messageId: msgId ?? '',
                eventType: type,
                callId: callId,
                callType: callType,
              ),
            );
          }
          return;
        }

        String? preview;
        final repo = messageRepository;
        if (repo != null) {
          try {
            final synced = await repo.syncConversationMessages(convId);
            final match = synced.where((m) => m.messageId == msgId).firstOrNull;
            preview = match?.previewText;
          } catch (_) {}
        }

        if (!_wakeupController.isClosed) {
          _wakeupController.add(
            PushWakeupEvent(
              conversationId: convId,
              messageId: msgId ?? '',
              eventType: type,
              decryptedPreview: preview,
            ),
          );
        }
      });

      _status = PushRegistrationStatus.active;
      return _status;
    } catch (_) {
      _status = PushRegistrationStatus.unavailable;
      return _status;
    }
  }

  Future<void> _saveToken({
    required String deviceUuid,
    required String userId,
    required String token,
  }) async {
    try {
      await _client.from('device_push_tokens').upsert({
        'device_uuid': deviceUuid,
        'user_id': userId,
        'fcm_token': token,
      });
    } catch (_) {
      // Best-effort token registration.
    }
  }

  Future<void> unregisterDeviceToken(String deviceUuid) async {
    final uid = _client.auth.currentUser?.id;
    if (uid == null) return;
    try {
      await _client
          .from('device_push_tokens')
          .delete()
          .eq('device_uuid', deviceUuid)
          .eq('user_id', uid);
    } catch (_) {}
  }

  /// Pure builder for zero-plaintext push data payloads (never includes text/body).
  static Map<String, String> buildZeroPlaintextWakeupPayload({
    required String conversationId,
    required String messageId,
  }) {
    return {
      'type': 'new_encrypted_message',
      'conversation_id': conversationId,
      'message_id': messageId,
    };
  }

  Future<void> dispose() async {
    await _tokenRefreshSub?.cancel();
    await _foregroundSub?.cancel();
    await _wakeupController.close();
  }
}
