import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:libsignal_protocol_dart/libsignal_protocol_dart.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:chat_app/core/errors/app_failure.dart';
import 'package:chat_app/features/auth/domain/user_profile.dart';
import 'package:chat_app/features/calls/data/call_signaling_repository.dart';
import 'package:chat_app/features/calls/data/turn_service.dart';
import 'package:chat_app/features/calls/data/webrtc_call_controller.dart';
import 'package:chat_app/features/calls/domain/call_record.dart';
import 'package:chat_app/features/calls/domain/call_signal_payload.dart';
import 'package:chat_app/features/crypto/data/key_verification_service.dart';
import 'package:chat_app/features/crypto/data/signal_protocol_service.dart';
import 'package:chat_app/features/crypto/data/storage/key_value_store.dart';
import 'package:chat_app/features/crypto/data/storage/secure_signal_store.dart';
import 'package:chat_app/features/crypto/domain/signal_decrypted_payload.dart';

class _MemoryKeyValueStore implements SecureKeyValueStore {
  final Map<String, String> entries = {};

  @override
  Future<void> delete(String key) async => entries.remove(key);

  @override
  Future<String?> read(String key) async => entries[key];

  @override
  Future<void> write(String key, String value) async => entries[key] = value;
}

class _FakeTurnService implements TurnService {
  @override
  Future<TurnCredentialsBundle> fetchIceServers({
    required String conversationId,
  }) async {
    return const TurnCredentialsBundle(
      iceServers: TurnCredentialsBundle.publicStunFallback,
      turnConfigured: true,
      ttlSeconds: 3600,
    );
  }
}

class _FakePeerBackend implements CallPeerBackend {
  bool failWithPermissionDenied = false;
  bool simulateMissingCamera = false;
  bool muted = false;
  bool cameraOff = false;
  bool speakerOn = false;
  bool wakelock = false;
  bool iceRestarted = false;
  bool disposed = false;

  @override
  RTCVideoRenderer? get localRenderer => null;

  @override
  RTCVideoRenderer? get remoteRenderer => null;

  @override
  void Function(IceCandidateData candidate)? onLocalIceCandidate;

  @override
  void Function(RTCIceConnectionState state)? onIceConnectionState;

  @override
  void Function(bool hasRemoteVideo)? onRemoteStreamChanged;

  @override
  Future<void> initialize() async {}

  @override
  Future<MediaAcquisitionResult> acquireLocalMedia(CallType type) async {
    if (failWithPermissionDenied) {
      throw const AppFailure('Microphone access was denied.');
    }
    if (type == CallType.video && simulateMissingCamera) {
      return const MediaAcquisitionResult(
        hasVideo: false,
        fallbackNotice: 'No camera detected — continuing with audio only.',
      );
    }
    return MediaAcquisitionResult(hasVideo: type == CallType.video);
  }

  @override
  Future<void> openPeerConnection(List<Map<String, dynamic>> iceServers) async {}

  @override
  Future<({String sdp, String type})> createOffer({bool iceRestart = false}) async =>
      (sdp: 'v=0\r\no=- 1 2 IN IP4 127.0.0.1\r\na=fingerprint:sha-256 AA:BB\r\n', type: 'offer');

  @override
  Future<({String sdp, String type})> createAnswer() async =>
      (sdp: 'v=0\r\no=- 2 2 IN IP4 127.0.0.1\r\na=fingerprint:sha-256 CC:DD\r\n', type: 'answer');

  @override
  Future<void> setRemoteDescription(String sdp, String type) async {}

  @override
  Future<void> addIceCandidate(IceCandidateData candidate) async {}

  @override
  Future<void> restartIce() async {
    iceRestarted = true;
  }

  @override
  Future<void> setMuted(bool m) async => muted = m;

  @override
  Future<void> setCameraOff(bool c) async => cameraOff = c;

  @override
  Future<void> switchCamera() async {}

  @override
  Future<void> setSpeakerphoneOn(bool s) async => speakerOn = s;

  @override
  Future<void> setWakelock(bool enabled) async => wakelock = enabled;

  @override
  Future<void> disposeSession() async {
    wakelock = false;
    disposed = true;
  }
}

class _FakeSignalingRepo implements CallSignalingRepository {
  _FakeSignalingRepo(this.myUid);

  final String myUid;
  final List<CallRecord> calls = [];
  final List<({String callId, CallStatus status})> statusUpdates = [];
  final List<({String callId, String toUserId, CallSignalPayload payload})>
      sentSignals = [];
  void Function(DecryptedCallSignal signal)? onSignalListener;

  @override
  String? get currentUserId => myUid;

  @override
  KeyVerificationService? get keyVerificationService => null;

  @override
  Future<CallRecord> createCall({
    required String conversationId,
    required String calleeId,
    required CallType type,
  }) async {
    final rec = CallRecord(
      id: 'call-${calls.length + 1}',
      conversationId: conversationId,
      callerId: myUid,
      calleeId: calleeId,
      type: type,
      status: CallStatus.ringing,
      startedAt: DateTime.now(),
    );
    calls.add(rec);
    return rec;
  }

  @override
  Future<CallRecord?> fetchCall(String callId) async =>
      calls.where((c) => c.id == callId).firstOrNull;

  @override
  Future<CallRecord?> updateCallStatus(String callId, CallStatus status) async {
    statusUpdates.add((callId: callId, status: status));
    return null;
  }

  @override
  Future<List<CallRecord>> listCallsForConversation(
    String conversationId, {
    int limit = 25,
  }) async =>
      calls.where((c) => c.conversationId == conversationId).toList();

  @override
  Future<List<CallHistoryItem>> listRecentCallHistory({int limit = 25}) async =>
      const [];

  @override
  Future<void> sendCallSignal({
    required String callId,
    required String conversationId,
    required String recipientUserId,
    String? targetDeviceUuid,
    required CallSignalPayload payload,
  }) async {
    sentSignals.add((
      callId: callId,
      toUserId: recipientUserId,
      payload: payload,
    ));
  }

  @override
  Future<List<DecryptedCallSignal>> fetchPendingSignals(String callId) async =>
      const [];

  @override
  Future<DecryptedCallSignal?> decryptAndAcknowledgeSignal(
    Map<String, dynamic> row,
  ) async =>
      null;

  @override
  RealtimeChannel subscribeToIncomingCalls({
    required void Function(CallRecord call) onCallEvent,
  }) =>
      SupabaseClient(
        'https://example.supabase.co',
        'anon',
        authOptions: const AuthClientOptions(autoRefreshToken: false),
      ).channel('noop-calls-in');

  @override
  RealtimeChannel subscribeToCallSession({
    required String callId,
    required void Function(CallRecord updated) onCallUpdated,
    required void Function(DecryptedCallSignal signal) onSignal,
  }) {
    onSignalListener = onSignal;
    return SupabaseClient(
      'https://example.supabase.co',
      'anon',
      authOptions: const AuthClientOptions(autoRefreshToken: false),
    ).channel('noop-call-session');
  }

  @override
  Future<void> unsubscribeChannel(RealtimeChannel? channel) async {}
}

void main() {
  final bob = UserProfile(
    id: '22222222-2222-2222-2222-222222222222',
    username: 'bob_sec',
    displayName: 'Bob',
    createdAt: DateTime(2026),
  );
  final alice = UserProfile(
    id: '11111111-1111-1111-1111-111111111111',
    username: 'alice_sec',
    displayName: 'Alice',
    createdAt: DateTime(2026),
  );

  group('Signal E2EE call_signal round-trip & zero-plaintext check', () {
    test('SDP offer, answer, and ICE candidates encrypt with Signal and never expose plaintext',
        () async {
      const aliceUid = '11111111-1111-1111-1111-111111111111';
      const bobUid = '22222222-2222-2222-2222-222222222222';
      const bobDevUuid = 'bbbbbbbb-bbbb-4bbb-bbbb-bbbbbbbbbbbb';
      const convId = 'cccccccc-cccc-4ccc-cccc-cccccccccccc';
      const callId = 'dddddddd-dddd-4ddd-dddd-dddddddddddd';

      final aliceStore = SecureSignalStore(
        userId: aliceUid,
        storage: _MemoryKeyValueStore(),
      );
      final bobStore = SecureSignalStore(
        userId: bobUid,
        storage: _MemoryKeyValueStore(),
      );

      final aliceId = generateIdentityKeyPair();
      final bobId = generateIdentityKeyPair();
      final bobSigned = generateSignedPreKey(bobId, 1);
      final bobOneTime = generatePreKeys(1, 5);

      await aliceStore.initializeFresh(
        identityKeyPair: aliceId,
        registrationId: generateRegistrationId(false),
        initialSignedPreKey: generateSignedPreKey(aliceId, 1),
        initialPreKeys: generatePreKeys(1, 5),
      );
      await bobStore.initializeFresh(
        identityKeyPair: bobId,
        registrationId: generateRegistrationId(false),
        initialSignedPreKey: bobSigned,
        initialPreKeys: bobOneTime,
      );

      final dummyClient = SupabaseClient('https://example.supabase.co', 'anon');
      final signalService = SignalProtocolService(
        dummyClient,
        bundleFetcher: (deviceUuid) async => ClaimedPreKeyBundleData(
          deviceUuid: deviceUuid,
          userId: bobUid,
          signalDeviceId: bobStore.metadata!.signalDeviceId,
          registrationId: bobStore.metadata!.registrationId,
          identityKeyPubBase64: base64Encode(bobId.getPublicKey().serialize()),
          signedPreKeyId: bobSigned.id,
          signedPreKeyPubBase64:
              base64Encode(bobSigned.getKeyPair().publicKey.serialize()),
          signedPreKeySigBase64: base64Encode(bobSigned.signature),
          oneTimePreKeyId: bobOneTime.first.id,
          oneTimePreKeyPubBase64:
              base64Encode(bobOneTime.first.getKeyPair().publicKey.serialize()),
        ),
      );

      const secretFingerprint = 'FA:KE:DT:LS:FIN:GER:PR:INT';
      const secretIp = '198.51.100.42';
      final offerSignal = CallSignalPayload(
        callId: callId,
        kind: CallSignalKind.offer,
        sdp: 'v=0\r\na=fingerprint:sha-256 $secretFingerprint\r\n',
        sdpType: 'offer',
      );
      final iceSignal = CallSignalPayload(
        callId: callId,
        kind: CallSignalKind.ice,
        candidates: [
          IceCandidateData(
            candidate: 'candidate:1 1 UDP 2122260223 $secretIp 54321 typ host',
            sdpMid: '0',
            sdpMLineIndex: 0,
          ),
        ],
      );

      final offerEnvelopes = await signalService.encryptPayload(
        store: aliceStore,
        targets: [
          RemoteDeviceTarget(
            deviceUuid: bobDevUuid,
            userId: bobUid,
            signalDeviceId: bobStore.metadata!.signalDeviceId,
          ),
        ],
        payload: offerSignal.toJson(),
      );
      final iceEnvelopes = await signalService.encryptPayload(
        store: aliceStore,
        targets: [
          RemoteDeviceTarget(
            deviceUuid: bobDevUuid,
            userId: bobUid,
            signalDeviceId: bobStore.metadata!.signalDeviceId,
          ),
        ],
        payload: iceSignal.toJson(),
      );

      // Zero plaintext assertion on server-bound envelopes.
      final offerCipher = offerEnvelopes.single.ciphertextBase64;
      final iceCipher = iceEnvelopes.single.ciphertextBase64;
      expect(offerCipher.contains(secretFingerprint), isFalse);
      expect(offerCipher.contains('fingerprint'), isFalse);
      expect(offerCipher.contains('call_signal'), isFalse);
      expect(iceCipher.contains(secretIp), isFalse);
      expect(iceCipher.contains('candidate:'), isFalse);

      // Bob decrypts both using his Signal session.
      final decOffer = await signalService.decryptPayload(
        store: bobStore,
        conversationId: convId,
        senderUserId: aliceUid,
        senderSignalDeviceId: aliceStore.metadata!.signalDeviceId,
        protocolType: offerEnvelopes.single.protocolType,
        ciphertextBase64: offerCipher,
      );
      expect(decOffer.type, SignalPayloadType.callSignal);
      final parsedOffer = CallSignalPayload.fromJson(decOffer.callSignal!);
      expect(parsedOffer.kind, CallSignalKind.offer);
      expect(parsedOffer.sdp, contains(secretFingerprint));

      final decIce = await signalService.decryptPayload(
        store: bobStore,
        conversationId: convId,
        senderUserId: aliceUid,
        senderSignalDeviceId: aliceStore.metadata!.signalDeviceId,
        protocolType: iceEnvelopes.single.protocolType,
        ciphertextBase64: iceCipher,
      );
      expect(decIce.type, SignalPayloadType.callSignal);
      final parsedIce = CallSignalPayload.fromJson(decIce.callSignal!);
      expect(parsedIce.kind, CallSignalKind.ice);
      expect(parsedIce.candidates.single.candidate, contains(secretIp));
    });
  });

  group('WebRtcCallController state machine', () {
    test('outgoing -> connected -> ICE restart -> end call transitions cleanly',
        () async {
      final repo = _FakeSignalingRepo(alice.id);
      final backend = _FakePeerBackend();
      final ctrl = WebRtcCallController(
        signalingRepository: repo,
        turnService: _FakeTurnService(),
        peerBackend: backend,
      );

      await ctrl.startOutgoingCall(
        conversationId: 'conv-1',
        peer: bob,
        type: CallType.video,
      );

      expect(ctrl.phase, CallPhase.outgoing);
      expect(ctrl.hasLocalVideo, isTrue);
      expect(backend.wakelock, isTrue);
      expect(repo.sentSignals.single.payload.kind, CallSignalKind.offer);

      // Remote answers
      repo.onSignalListener?.call(
        DecryptedCallSignal(
          signalRowId: 'sig-1',
          callId: ctrl.activeCall!.id,
          conversationId: 'conv-1',
          senderId: bob.id,
          senderDeviceUuid: 'bob-dev',
          payload: CallSignalPayload(
            callId: ctrl.activeCall!.id,
            kind: CallSignalKind.answer,
            sdp: 'v=0 answer',
            sdpType: 'answer',
          ),
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(ctrl.phase, CallPhase.connecting);

      backend.onIceConnectionState?.call(
        RTCIceConnectionState.RTCIceConnectionStateConnected,
      );
      expect(ctrl.phase, CallPhase.connected);

      await ctrl.toggleMute();
      expect(ctrl.isMuted, isTrue);
      expect(backend.muted, isTrue);

      await ctrl.toggleCamera();
      expect(ctrl.isCameraOff, isTrue);
      expect(backend.cameraOff, isTrue);

      // Network drop triggers ICE restart & Reconnecting state
      backend.onIceConnectionState?.call(
        RTCIceConnectionState.RTCIceConnectionStateDisconnected,
      );
      expect(ctrl.phase, CallPhase.reconnecting);
      expect(ctrl.statusNote, 'Reconnecting...');
      expect(backend.iceRestarted, isTrue);

      // Reconnect recovers
      backend.onIceConnectionState?.call(
        RTCIceConnectionState.RTCIceConnectionStateConnected,
      );
      expect(ctrl.phase, CallPhase.connected);

      await ctrl.endCall();
      expect(ctrl.phase, CallPhase.ended);
      expect(backend.wakelock, isFalse);
      expect(backend.disposed, isTrue);
      expect(
        repo.sentSignals.any((s) => s.payload.kind == CallSignalKind.hangup),
        isTrue,
      );
      ctrl.dispose();
    });

    test('45s ring timeout marks unanswered call missed', () async {
      final repo = _FakeSignalingRepo(alice.id);
      final backend = _FakePeerBackend();
      final ctrl = WebRtcCallController(
        signalingRepository: repo,
        turnService: _FakeTurnService(),
        peerBackend: backend,
        ringTimeout: const Duration(milliseconds: 60),
      );

      await ctrl.startOutgoingCall(
        conversationId: 'conv-1',
        peer: bob,
        type: CallType.audio,
      );
      expect(ctrl.phase, CallPhase.outgoing);

      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(ctrl.phase, CallPhase.ended);
      expect(ctrl.activeCall?.status, CallStatus.missed);
      expect(
        repo.statusUpdates.any((u) => u.status == CallStatus.missed),
        isTrue,
      );
      ctrl.dispose();
    });

    test('busy replies with CallSignalKind.busy and glare resolves deterministically',
        () async {
      // Bob has larger UUID than Alice -> Bob yields on glare.
      expect(
        WebRtcCallController.shouldYieldOnGlare(
          myUserId: bob.id,
          peerUserId: alice.id,
        ),
        isTrue,
      );
      expect(
        WebRtcCallController.shouldYieldOnGlare(
          myUserId: alice.id,
          peerUserId: bob.id,
        ),
        isFalse,
      );

      final repo = _FakeSignalingRepo(alice.id);
      final backend = _FakePeerBackend();
      final ctrl = WebRtcCallController(
        signalingRepository: repo,
        turnService: _FakeTurnService(),
        peerBackend: backend,
      );

      await ctrl.startOutgoingCall(
        conversationId: 'conv-1',
        peer: bob,
        type: CallType.audio,
      );

      final thirdUser = UserProfile(
        id: '33333333-3333-3333-3333-333333333333',
        username: 'carol',
        displayName: 'Carol',
        createdAt: DateTime(2026),
      );
      await ctrl.handleIncomingCallRecord(
        call: CallRecord(
          id: 'call-busy',
          conversationId: 'conv-2',
          callerId: thirdUser.id,
          calleeId: alice.id,
          type: CallType.audio,
          status: CallStatus.ringing,
          startedAt: DateTime.now(),
        ),
        caller: thirdUser,
      );

      expect(
        repo.sentSignals.any(
          (s) => s.callId == 'call-busy' && s.payload.kind == CallSignalKind.busy,
        ),
        isTrue,
      );
      // Original call with Bob stayed active.
      expect(ctrl.phase, CallPhase.outgoing);
      expect(ctrl.peerProfile?.id, bob.id);
      ctrl.dispose();
    });

    test('handles camera missing audio fallback and permission denied cleanly',
        () async {
      final repo = _FakeSignalingRepo(alice.id);
      final backend = _FakePeerBackend()..simulateMissingCamera = true;
      final ctrl = WebRtcCallController(
        signalingRepository: repo,
        turnService: _FakeTurnService(),
        peerBackend: backend,
      );

      await ctrl.startOutgoingCall(
        conversationId: 'conv-1',
        peer: bob,
        type: CallType.video,
      );
      expect(ctrl.phase, CallPhase.outgoing);
      expect(ctrl.hasLocalVideo, isFalse);
      expect(ctrl.activeCall?.type, CallType.audio);
      await ctrl.endCall();
      ctrl.clearEndedState();

      backend.failWithPermissionDenied = true;
      await ctrl.startOutgoingCall(
        conversationId: 'conv-1',
        peer: bob,
        type: CallType.audio,
      );
      expect(ctrl.phase, CallPhase.ended);
      expect(ctrl.errorMessage, contains('denied'));
      ctrl.dispose();
    });

    test('CallRecord.systemMessageText formats chat call summary lines', () {
      final endedVideo = CallRecord(
        id: '1',
        conversationId: 'c1',
        callerId: alice.id,
        calleeId: bob.id,
        type: CallType.video,
        status: CallStatus.ended,
        startedAt: DateTime(2026, 1, 1, 12, 0),
        answeredAt: DateTime(2026, 1, 1, 12, 0, 10),
        endedAt: DateTime(2026, 1, 1, 12, 4, 42),
      );
      expect(
        endedVideo.systemMessageText(myUserId: alice.id),
        'Video call, 4:32',
      );

      final missedAudio = CallRecord(
        id: '2',
        conversationId: 'c1',
        callerId: alice.id,
        calleeId: bob.id,
        type: CallType.audio,
        status: CallStatus.missed,
        startedAt: DateTime(2026, 1, 1, 12, 0),
      );
      expect(
        missedAudio.systemMessageText(myUserId: bob.id),
        'Missed audio call',
      );
    });
  });
}
