import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_callkit_incoming/entities/entities.dart';
import 'package:flutter_callkit_incoming/flutter_callkit_incoming.dart';

enum CallKitActionKind { accept, decline, ended, timeout }

class CallKitActionEvent {
  const CallKitActionEvent({required this.callId, required this.kind});

  final String callId;
  final CallKitActionKind kind;
}

/// Safe Android CallKit wrapper. Completely a no-op on Web (where incoming calls
/// ring in-app while the browser tab is open).
class CallKitBridge {
  CallKitBridge._();

  static bool get isSupported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  static Stream<CallKitActionEvent> get events {
    if (!isSupported) return const Stream.empty();
    return FlutterCallkitIncoming.onEvent.map((event) {
      switch (event) {
        case CallEventActionCallAccept(:final callKitParams):
          return CallKitActionEvent(
            callId: callKitParams.id,
            kind: CallKitActionKind.accept,
          );
        case CallEventActionCallDecline(:final callKitParams):
          return CallKitActionEvent(
            callId: callKitParams.id,
            kind: CallKitActionKind.decline,
          );
        case CallEventActionCallEnded(:final callKitParams):
          return CallKitActionEvent(
            callId: callKitParams.id,
            kind: CallKitActionKind.ended,
          );
        case CallEventActionCallTimeout(:final id):
          return CallKitActionEvent(
            callId: id,
            kind: CallKitActionKind.timeout,
          );
        default:
          return const CallKitActionEvent(
            callId: '',
            kind: CallKitActionKind.timeout,
          );
      }
    }).where((e) => e.callId.isNotEmpty);
  }

  static Future<void> showIncoming({
    required String callId,
    required String callerName,
    required String callerHandle,
    required bool isVideo,
  }) async {
    if (!isSupported) return;
    try {
      await FlutterCallkitIncoming.showCallkitIncoming(
        CallKitParams(
          id: callId,
          nameCaller: callerName,
          appName: 'Secure Chat',
          handle: callerHandle,
          type: isVideo ? 1 : 0,
          duration: 45000,
          android: const AndroidParams(
            isCustomNotification: false,
            isShowLogo: false,
            ringtonePath: 'system_ringtone_default',
            isShowFullLockedScreen: true,
          ),
        ),
      );
    } catch (_) {}
  }

  static Future<void> markConnected(String callId) async {
    if (!isSupported) return;
    try {
      await FlutterCallkitIncoming.setCallConnected(callId);
    } catch (_) {}
  }

  static Future<void> endCall(String callId) async {
    if (!isSupported) return;
    try {
      await FlutterCallkitIncoming.endCall(callId);
    } catch (_) {}
  }
}
