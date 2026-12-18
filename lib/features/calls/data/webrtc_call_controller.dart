import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../../../core/errors/app_failure.dart';
import '../../auth/domain/user_profile.dart';
import '../domain/call_record.dart';
import '../domain/call_signal_payload.dart';
import 'call_signaling_repository.dart';
import 'callkit_bridge.dart';
import 'turn_service.dart';

class MediaAcquisitionResult {
  const MediaAcquisitionResult({
    required this.hasVideo,
    this.fallbackNotice,
  });

  final bool hasVideo;
  final String? fallbackNotice;
}

/// Abstract WebRTC/device media interface so call state machine tests can run
/// in headless Dart VM tests while production uses `flutter_webrtc`.
abstract class CallPeerBackend {
  RTCVideoRenderer? get localRenderer;
  RTCVideoRenderer? get remoteRenderer;

  void Function(IceCandidateData candidate)? onLocalIceCandidate;
  void Function(RTCIceConnectionState state)? onIceConnectionState;
  void Function(bool hasRemoteVideo)? onRemoteStreamChanged;

  Future<void> initialize();
  Future<MediaAcquisitionResult> acquireLocalMedia(CallType type);
  Future<void> openPeerConnection(List<Map<String, dynamic>> iceServers);
  Future<({String sdp, String type})> createOffer({bool iceRestart = false});
  Future<({String sdp, String type})> createAnswer();
  Future<void> setRemoteDescription(String sdp, String type);
  Future<void> addIceCandidate(IceCandidateData candidate);
  Future<void> restartIce();
  Future<void> setMuted(bool muted);
  Future<void> setCameraOff(bool cameraOff);
  Future<void> switchCamera();
  Future<void> setSpeakerphoneOn(bool speakerOn);
  Future<void> setWakelock(bool enabled);
  Future<void> disposeSession();
}

class FlutterWebRtcBackend implements CallPeerBackend {
  final RTCVideoRenderer _localRenderer = RTCVideoRenderer();
  final RTCVideoRenderer _remoteRenderer = RTCVideoRenderer();

  bool _renderersInitialized = false;
  MediaStream? _localStream;
  RTCPeerConnection? _peerConnection;
  int _webCameraIndex = 0;

  @override
  RTCVideoRenderer? get localRenderer =>
      _renderersInitialized ? _localRenderer : null;

  @override
  RTCVideoRenderer? get remoteRenderer =>
      _renderersInitialized ? _remoteRenderer : null;

  @override
  void Function(IceCandidateData candidate)? onLocalIceCandidate;

  @override
  void Function(RTCIceConnectionState state)? onIceConnectionState;

  @override
  void Function(bool hasRemoteVideo)? onRemoteStreamChanged;

  @override
  Future<void> initialize() async {
    if (_renderersInitialized) return;
    await _localRenderer.initialize();
    await _remoteRenderer.initialize();
    _renderersInitialized = true;
  }

  Future<void> _ensureMobilePermissions(CallType type) async {
    if (kIsWeb) return;
    final micStatus = await Permission.microphone.request();
    if (!micStatus.isGranted) {
      throw const AppFailure(
        'Microphone permission is required for voice and video calls. Enable it in Settings.',
      );
    }
    if (type == CallType.video) {
      final camStatus = await Permission.camera.request();
      if (!camStatus.isGranted) {
        throw const AppFailure(
          'Camera permission is required for video calls. Enable it in Settings or place an audio call.',
        );
      }
    }
  }

  @override
  Future<MediaAcquisitionResult> acquireLocalMedia(CallType type) async {
    await _ensureMobilePermissions(type);

    if (type == CallType.video) {
      try {
        final stream = await navigator.mediaDevices.getUserMedia({
          'audio': true,
          'video': {
            'facingMode': 'user',
            'width': {'ideal': 1280},
            'height': {'ideal': 720},
          },
        });
        _localStream = stream;
        _localRenderer.srcObject = stream;
        return MediaAcquisitionResult(
          hasVideo: stream.getVideoTracks().isNotEmpty,
        );
      } catch (e) {
        final msg = e.toString().toLowerCase();
        if (msg.contains('notallowed') || msg.contains('permission')) {
          throw const AppFailure(
            'Camera or microphone access was denied. Please allow access in browser/device settings.',
          );
        }
        // Camera unavailable / busy -> fall back gracefully to audio-only.
        try {
          final audioStream = await navigator.mediaDevices.getUserMedia({
            'audio': true,
            'video': false,
          });
          _localStream = audioStream;
          _localRenderer.srcObject = audioStream;
          return const MediaAcquisitionResult(
            hasVideo: false,
            fallbackNotice: 'No camera detected — continuing with audio only.',
          );
        } catch (audioErr) {
          final audioMsg = audioErr.toString().toLowerCase();
          if (audioMsg.contains('notallowed') ||
              audioMsg.contains('permission')) {
            throw const AppFailure(
              'Microphone permission was denied. Allow microphone access to place a call.',
            );
          }
          throw const AppFailure(
            'Could not access microphone. Check your audio device and permissions.',
          );
        }
      }
    }

    try {
      final audioStream = await navigator.mediaDevices.getUserMedia({
        'audio': true,
        'video': false,
      });
      _localStream = audioStream;
      _localRenderer.srcObject = audioStream;
      return const MediaAcquisitionResult(hasVideo: false);
    } catch (e) {
      final msg = e.toString().toLowerCase();
      if (msg.contains('notallowed') || msg.contains('permission')) {
        throw const AppFailure(
          'Microphone access was denied. Please allow microphone permissions.',
        );
      }
      throw const AppFailure(
        'Could not start microphone capture. Check your device.',
      );
    }
  }

  @override
  Future<void> openPeerConnection(List<Map<String, dynamic>> iceServers) async {
    final config = <String, dynamic>{
      'iceServers': iceServers,
      'sdpSemantics': 'unified-plan',
    };
    final pc = await createPeerConnection(config);
    _peerConnection = pc;

    final local = _localStream;
    if (local != null) {
      for (final track in local.getTracks()) {
        await pc.addTrack(track, local);
      }
    }

    pc.onIceCandidate = (RTCIceCandidate candidate) {
      final candStr = candidate.candidate;
      if (candStr == null || candStr.isEmpty) return;
      onLocalIceCandidate?.call(
        IceCandidateData(
          candidate: candStr,
          sdpMid: candidate.sdpMid,
          sdpMLineIndex: candidate.sdpMLineIndex,
        ),
      );
    };

    pc.onTrack = (RTCTrackEvent event) {
      if (event.streams.isNotEmpty) {
        final remote = event.streams.first;
        _remoteRenderer.srcObject = remote;
        onRemoteStreamChanged?.call(remote.getVideoTracks().isNotEmpty);
      }
    };

    pc.onIceConnectionState = (RTCIceConnectionState state) {
      onIceConnectionState?.call(state);
    };
  }

  @override
  Future<({String sdp, String type})> createOffer({bool iceRestart = false}) async {
    final pc = _peerConnection!;
    final offer = await pc.createOffer({
      if (iceRestart) 'iceRestart': true,
    });
    await pc.setLocalDescription(offer);
    return (sdp: offer.sdp ?? '', type: offer.type ?? 'offer');
  }

  @override
  Future<({String sdp, String type})> createAnswer() async {
    final pc = _peerConnection!;
    final answer = await pc.createAnswer();
    await pc.setLocalDescription(answer);
    return (sdp: answer.sdp ?? '', type: answer.type ?? 'answer');
  }

  @override
  Future<void> setRemoteDescription(String sdp, String type) async {
    final pc = _peerConnection;
    if (pc == null) return;
    await pc.setRemoteDescription(RTCSessionDescription(sdp, type));
  }

  @override
  Future<void> addIceCandidate(IceCandidateData candidate) async {
    final pc = _peerConnection;
    if (pc == null) return;
    await pc.addCandidate(
      RTCIceCandidate(
        candidate.candidate,
        candidate.sdpMid,
        candidate.sdpMLineIndex,
      ),
    );
  }

  @override
  Future<void> restartIce() async {
    await _peerConnection?.restartIce();
  }

  @override
  Future<void> setMuted(bool muted) async {
    final local = _localStream;
    if (local == null) return;
    for (final track in local.getAudioTracks()) {
      track.enabled = !muted;
    }
  }

  @override
  Future<void> setCameraOff(bool cameraOff) async {
    final local = _localStream;
    if (local == null) return;
    for (final track in local.getVideoTracks()) {
      track.enabled = !cameraOff;
    }
  }

  @override
  Future<void> switchCamera() async {
    final local = _localStream;
    if (local == null) return;
    final videoTracks = local.getVideoTracks();
    if (videoTracks.isEmpty) return;

    final track = videoTracks.first;
    if (!kIsWeb) {
      await Helper.switchCamera(track);
      return;
    }

    final cameras = await Helper.cameras;
    if (cameras.length < 2) return;
    _webCameraIndex = (_webCameraIndex + 1) % cameras.length;
    await Helper.switchCamera(track, cameras[_webCameraIndex].deviceId, local);

    final pc = _peerConnection;
    if (pc != null && local.getVideoTracks().isNotEmpty) {
      final nextTrack = local.getVideoTracks().first;
      final senders = await pc.getSenders();
      for (final sender in senders) {
        if (sender.track?.kind == 'video') {
          await sender.replaceTrack(nextTrack);
        }
      }
    }
  }

  @override
  Future<void> setSpeakerphoneOn(bool speakerOn) async {
    if (kIsWeb) return;
    try {
      await Helper.setSpeakerphoneOn(speakerOn);
    } catch (_) {}
  }

  @override
  Future<void> setWakelock(bool enabled) async {
    try {
      if (enabled) {
        await WakelockPlus.enable();
      } else {
        await WakelockPlus.disable();
      }
    } catch (_) {}
  }

  @override
  Future<void> disposeSession() async {
    await setWakelock(false);
    final local = _localStream;
    _localStream = null;
    if (local != null) {
      for (final track in local.getTracks()) {
        await track.stop();
      }
      await local.dispose();
    }
    if (_renderersInitialized) {
      _localRenderer.srcObject = null;
      _remoteRenderer.srcObject = null;
    }
    final pc = _peerConnection;
    _peerConnection = null;
    if (pc != null) {
      await pc.close();
      await pc.dispose();
    }
  }
}

/// Manages 1-to-1 E2EE WebRTC calls, ring timeouts, glare resolution,
/// ICE batching over Signal Protocol, reconnection, and CallKit integration.
class WebRtcCallController extends ChangeNotifier {
  WebRtcCallController({
    required CallSignalingRepository signalingRepository,
    required this.turnService,
    CallPeerBackend? peerBackend,
    this.ringTimeout = const Duration(seconds: 45),
    this.reconnectGracePeriod = const Duration(seconds: 15),
  })  : _signaling = signalingRepository,
        _backend = peerBackend ?? FlutterWebRtcBackend() {
    _backend.onLocalIceCandidate = _queueLocalIceCandidate;
    _backend.onIceConnectionState = _handleIceConnectionState;
    _backend.onRemoteStreamChanged = (hasVideo) {
      _hasRemoteVideo = hasVideo;
      notifyListeners();
    };
  }

  final CallSignalingRepository _signaling;
  final TurnService turnService;
  final CallPeerBackend _backend;
  final Duration ringTimeout;
  final Duration reconnectGracePeriod;

  CallPhase _phase = CallPhase.idle;
  CallRecord? _activeCall;
  UserProfile? _peerProfile;
  bool _isOutgoing = false;
  bool _isMuted = false;
  bool _isCameraOff = false;
  bool _isSpeakerOn = true;
  bool _hasLocalVideo = false;
  bool _hasRemoteVideo = false;
  bool _turnConfigured = false;
  String? _peerDeviceUuid;
  String? _statusNote;
  String? _errorMessage;
  Duration _elapsed = Duration.zero;

  final List<IceCandidateData> _pendingRemoteCandidates = [];
  final List<IceCandidateData> _outgoingIceBuffer = [];
  bool _remoteDescriptionSet = false;
  String? _pendingRemoteOfferSdp;
  String? _pendingRemoteOfferType;

  RealtimeChannel? _sessionChannel;
  Timer? _ringTimer;
  Timer? _callClockTimer;
  Timer? _iceBatchTimer;
  Timer? _reconnectTimer;
  bool _disposingSession = false;

  CallPhase get phase => _phase;
  CallRecord? get activeCall => _activeCall;
  UserProfile? get peerProfile => _peerProfile;
  bool get isOutgoing => _isOutgoing;
  bool get isMuted => _isMuted;
  bool get isCameraOff => _isCameraOff;
  bool get isSpeakerOn => _isSpeakerOn;
  bool get hasLocalVideo => _hasLocalVideo;
  bool get hasRemoteVideo => _hasRemoteVideo;
  bool get turnConfigured => _turnConfigured;
  String? get statusNote => _statusNote;
  String? get errorMessage => _errorMessage;
  Duration get elapsed => _elapsed;
  bool get isBusy => _phase != CallPhase.idle && _phase != CallPhase.ended;

  RTCVideoRenderer? get localRenderer => _backend.localRenderer;
  RTCVideoRenderer? get remoteRenderer => _backend.remoteRenderer;

  /// Deterministic glare tie-breaker: when both users place a call to each
  /// other at the same time, the lexicographically larger userId yields and
  /// answers the peer's call while the smaller userId stays caller.
  static bool shouldYieldOnGlare({
    required String myUserId,
    required String peerUserId,
  }) =>
      myUserId.compareTo(peerUserId) > 0;

  Future<void> startOutgoingCall({
    required String conversationId,
    required UserProfile peer,
    required CallType type,
  }) async {
    if (isBusy) {
      throw const AppFailure('You are already in another call.');
    }

    _resetCallState();
    _isOutgoing = true;
    _peerProfile = peer;
    _isSpeakerOn = type == CallType.video;
    _phase = CallPhase.outgoing;
    _statusNote = 'Starting encrypted call...';
    notifyListeners();

    try {
      await _backend.initialize();
      final media = await _backend.acquireLocalMedia(type);
      _hasLocalVideo = media.hasVideo;
      if (media.fallbackNotice != null) {
        _statusNote = media.fallbackNotice;
      }

      final call = await _signaling.createCall(
        conversationId: conversationId,
        calleeId: peer.id,
        type: media.hasVideo ? type : CallType.audio,
      );
      _activeCall = call;

      final turn = await turnService.fetchIceServers(
        conversationId: conversationId,
      );
      _turnConfigured = turn.turnConfigured;

      await _backend.setWakelock(true);
      await _backend.setSpeakerphoneOn(_isSpeakerOn);
      await _backend.openPeerConnection(turn.iceServers);

      _subscribeToActiveSession(call.id);
      _startRingTimer(call.id);

      final offer = await _backend.createOffer();
      await _signaling.sendCallSignal(
        callId: call.id,
        conversationId: conversationId,
        recipientUserId: peer.id,
        payload: CallSignalPayload(
          callId: call.id,
          kind: CallSignalKind.offer,
          sdp: offer.sdp,
          sdpType: offer.type,
        ),
      );

      _statusNote = 'Calling...';
      notifyListeners();
    } catch (e) {
      final msg = e is AppFailure ? e.message : 'Unable to start call.';
      await _terminateLocalSession(
        terminalStatus: CallStatus.failed,
        note: msg,
        isError: true,
      );
    }
  }

  Future<void> handleIncomingCallRecord({
    required CallRecord call,
    required UserProfile caller,
  }) async {
    final myUid = _signaling.currentUserId;
    if (myUid == null || call.calleeId != myUid) return;
    if (call.status != CallStatus.ringing) {
      if (_activeCall?.id == call.id && call.isTerminal) {
        await _terminateLocalSession(
          terminalStatus: call.status,
          note: call.systemMessageText(myUserId: myUid),
          remoteEnded: true,
        );
      }
      return;
    }

    if (_activeCall?.id == call.id) return;

    // Resolve simultaneous outgoing/incoming glare deterministically.
    if (_phase == CallPhase.outgoing &&
        _activeCall != null &&
        _activeCall!.status == CallStatus.ringing &&
        _peerProfile?.id == call.callerId) {
      if (shouldYieldOnGlare(myUserId: myUid, peerUserId: call.callerId)) {
        final losingCall = _activeCall!;
        await _signaling.sendCallSignal(
          callId: losingCall.id,
          conversationId: losingCall.conversationId,
          recipientUserId: losingCall.calleeId,
          payload: CallSignalPayload(
            callId: losingCall.id,
            kind: CallSignalKind.hangup,
            reason: 'glare_yield',
          ),
        );
        await _signaling.updateCallStatus(losingCall.id, CallStatus.ended);
        await _disposeMediaOnly();
        _adoptIncomingCall(call, caller);
        await acceptIncomingCall();
      }
      return;
    }

    // Already busy in another call -> notify caller with encrypted busy signal.
    if (isBusy) {
      try {
        await _signaling.sendCallSignal(
          callId: call.id,
          conversationId: call.conversationId,
          recipientUserId: call.callerId,
          payload: CallSignalPayload(
            callId: call.id,
            kind: CallSignalKind.busy,
          ),
        );
      } catch (_) {}
      return;
    }

    _adoptIncomingCall(call, caller);
  }

  void _adoptIncomingCall(CallRecord call, UserProfile caller) {
    _resetCallState();
    _activeCall = call;
    _peerProfile = caller;
    _isOutgoing = false;
    _isSpeakerOn = call.type == CallType.video;
    _phase = CallPhase.incoming;
    _statusNote = call.type == CallType.video
        ? 'Incoming encrypted video call'
        : 'Incoming encrypted audio call';

    _subscribeToActiveSession(call.id);
    _startRingTimer(call.id);
    unawaited(_drainPendingSignals(call.id));
    unawaited(
      CallKitBridge.showIncoming(
        callId: call.id,
        callerName: caller.displayName,
        callerHandle: '@${caller.username}',
        isVideo: call.type == CallType.video,
      ),
    );
    notifyListeners();
  }

  Future<void> _drainPendingSignals(String callId) async {
    try {
      final pending = await _signaling.fetchPendingSignals(callId);
      for (final signal in pending) {
        await _handleDecryptedSignal(signal);
      }
    } catch (_) {}
  }

  Future<void> acceptIncomingCall() async {
    final call = _activeCall;
    final peer = _peerProfile;
    if (call == null || peer == null || _phase != CallPhase.incoming) return;

    _ringTimer?.cancel();
    _phase = CallPhase.connecting;
    _statusNote = 'Connecting encrypted media...';
    notifyListeners();

    try {
      await _backend.initialize();
      final media = await _backend.acquireLocalMedia(call.type);
      _hasLocalVideo = media.hasVideo;
      if (media.fallbackNotice != null) {
        _statusNote = media.fallbackNotice;
      }

      final turn = await turnService.fetchIceServers(
        conversationId: call.conversationId,
      );
      _turnConfigured = turn.turnConfigured;

      await _backend.setWakelock(true);
      await _backend.setSpeakerphoneOn(_isSpeakerOn);
      await _backend.openPeerConnection(turn.iceServers);

      await _signaling.updateCallStatus(call.id, CallStatus.accepted);
      _activeCall = call.copyWith(
        status: CallStatus.accepted,
        answeredAt: DateTime.now(),
      );
      unawaited(CallKitBridge.markConnected(call.id));

      // Pull any buffered offer/ICE that arrived before user tapped Accept.
      if (_pendingRemoteOfferSdp == null) {
        await _drainPendingSignals(call.id);
      }

      if (_pendingRemoteOfferSdp != null && _pendingRemoteOfferType != null) {
        await _applyOfferAndReply(
          sdp: _pendingRemoteOfferSdp!,
          type: _pendingRemoteOfferType!,
        );
        _pendingRemoteOfferSdp = null;
        _pendingRemoteOfferType = null;
      }

      notifyListeners();
    } catch (e) {
      final msg = e is AppFailure ? e.message : 'Could not accept call.';
      await _terminateLocalSession(
        terminalStatus: CallStatus.failed,
        note: msg,
        isError: true,
      );
    }
  }

  Future<void> declineIncomingCall() async {
    final call = _activeCall;
    final peer = _peerProfile;
    if (call == null || peer == null) return;

    try {
      await _signaling.sendCallSignal(
        callId: call.id,
        conversationId: call.conversationId,
        recipientUserId: peer.id,
        targetDeviceUuid: _peerDeviceUuid,
        payload: CallSignalPayload(
          callId: call.id,
          kind: CallSignalKind.decline,
        ),
      );
    } catch (_) {}

    await _terminateLocalSession(
      terminalStatus: CallStatus.declined,
      note: 'Declined',
    );
  }

  Future<void> endCall() async {
    final call = _activeCall;
    final peer = _peerProfile;
    if (call == null) return;

    final wasUnansweredOutgoing =
        _isOutgoing && _phase == CallPhase.outgoing;

    if (peer != null) {
      try {
        await _signaling.sendCallSignal(
          callId: call.id,
          conversationId: call.conversationId,
          recipientUserId: peer.id,
          targetDeviceUuid: _peerDeviceUuid,
          payload: CallSignalPayload(
            callId: call.id,
            kind: CallSignalKind.hangup,
          ),
        );
      } catch (_) {}
    }

    await _terminateLocalSession(
      terminalStatus: wasUnansweredOutgoing ? CallStatus.ended : CallStatus.ended,
      note: wasUnansweredOutgoing ? 'Cancelled' : 'Call ended',
    );
  }

  Future<void> toggleMute() async {
    _isMuted = !_isMuted;
    await _backend.setMuted(_isMuted);
    notifyListeners();
  }

  Future<void> toggleCamera() async {
    if (!_hasLocalVideo) return;
    _isCameraOff = !_isCameraOff;
    await _backend.setCameraOff(_isCameraOff);
    notifyListeners();
  }

  Future<void> switchCamera() async {
    if (!_hasLocalVideo) return;
    await _backend.switchCamera();
  }

  Future<void> toggleSpeaker() async {
    _isSpeakerOn = !_isSpeakerOn;
    await _backend.setSpeakerphoneOn(_isSpeakerOn);
    notifyListeners();
  }

  void clearEndedState() {
    if (_phase == CallPhase.ended) {
      _resetCallState();
      notifyListeners();
    }
  }

  void _startRingTimer(String callId) {
    _ringTimer?.cancel();
    _ringTimer = Timer(ringTimeout, () async {
      if (_activeCall?.id != callId) return;
      if (_phase != CallPhase.outgoing && _phase != CallPhase.incoming) return;

      final peer = _peerProfile;
      final call = _activeCall!;
      if (peer != null) {
        try {
          await _signaling.sendCallSignal(
            callId: call.id,
            conversationId: call.conversationId,
            recipientUserId: peer.id,
            payload: CallSignalPayload(
              callId: call.id,
              kind: CallSignalKind.hangup,
              reason: 'timeout',
            ),
          );
        } catch (_) {}
      }

      await _terminateLocalSession(
        terminalStatus: CallStatus.missed,
        note: 'No answer',
      );
    });
  }

  void _subscribeToActiveSession(String callId) {
    final prev = _sessionChannel;
    if (prev != null) {
      unawaited(_signaling.unsubscribeChannel(prev));
    }

    _sessionChannel = _signaling.subscribeToCallSession(
      callId: callId,
      onCallUpdated: (updated) async {
        if (_activeCall?.id != updated.id) return;
        _activeCall = updated;
        if (updated.isTerminal) {
          final myUid = _signaling.currentUserId ?? '';
          await _terminateLocalSession(
            terminalStatus: updated.status,
            note: updated.systemMessageText(myUserId: myUid),
            remoteEnded: true,
          );
        }
      },
      onSignal: _handleDecryptedSignal,
    );
  }

  Future<void> _handleDecryptedSignal(DecryptedCallSignal dec) async {
    final call = _activeCall;
    if (call == null || dec.callId != call.id) return;

    _peerDeviceUuid ??= dec.senderDeviceUuid;
    final payload = dec.payload;

    switch (payload.kind) {
      case CallSignalKind.offer:
        final sdp = payload.sdp;
        final type = payload.sdpType ?? 'offer';
        if (sdp == null) return;
        _peerDeviceUuid = dec.senderDeviceUuid;

        if (_phase == CallPhase.incoming) {
          _pendingRemoteOfferSdp = sdp;
          _pendingRemoteOfferType = type;
          return;
        }
        await _applyOfferAndReply(sdp: sdp, type: type);

      case CallSignalKind.answer:
        final sdp = payload.sdp;
        final type = payload.sdpType ?? 'answer';
        if (sdp == null) return;
        _peerDeviceUuid = dec.senderDeviceUuid;
        _ringTimer?.cancel();
        if (_phase == CallPhase.outgoing) {
          _phase = CallPhase.connecting;
          _statusNote = 'Connecting...';
        }
        await _backend.setRemoteDescription(sdp, type);
        _remoteDescriptionSet = true;
        await _flushPendingRemoteCandidates();
        notifyListeners();

      case CallSignalKind.ice:
        for (final cand in payload.candidates) {
          if (_remoteDescriptionSet) {
            await _backend.addIceCandidate(cand);
          } else {
            _pendingRemoteCandidates.add(cand);
          }
        }

      case CallSignalKind.decline:
        await _terminateLocalSession(
          terminalStatus: CallStatus.declined,
          note: 'Call declined',
          remoteEnded: true,
        );

      case CallSignalKind.busy:
        await _terminateLocalSession(
          terminalStatus: CallStatus.declined,
          note: '${_peerProfile?.displayName ?? 'User'} is busy on another call.',
          remoteEnded: true,
        );

      case CallSignalKind.hangup:
        final wasRinging = _phase == CallPhase.incoming || _phase == CallPhase.outgoing;
        await _terminateLocalSession(
          terminalStatus:
              (wasRinging && payload.reason == 'timeout')
                  ? CallStatus.missed
                  : CallStatus.ended,
          note: payload.reason == 'timeout' ? 'Missed call' : 'Call ended',
          remoteEnded: true,
        );
    }
  }

  Future<void> _applyOfferAndReply({
    required String sdp,
    required String type,
  }) async {
    final call = _activeCall;
    final peer = _peerProfile;
    if (call == null || peer == null) return;

    await _backend.setRemoteDescription(sdp, type);
    _remoteDescriptionSet = true;
    await _flushPendingRemoteCandidates();

    final answer = await _backend.createAnswer();
    await _signaling.sendCallSignal(
      callId: call.id,
      conversationId: call.conversationId,
      recipientUserId: peer.id,
      targetDeviceUuid: _peerDeviceUuid,
      payload: CallSignalPayload(
        callId: call.id,
        kind: CallSignalKind.answer,
        sdp: answer.sdp,
        sdpType: answer.type,
      ),
    );
  }

  Future<void> _flushPendingRemoteCandidates() async {
    if (_pendingRemoteCandidates.isEmpty) return;
    final copy = List<IceCandidateData>.from(_pendingRemoteCandidates);
    _pendingRemoteCandidates.clear();
    for (final c in copy) {
      await _backend.addIceCandidate(c);
    }
  }

  void _queueLocalIceCandidate(IceCandidateData cand) {
    final call = _activeCall;
    final peer = _peerProfile;
    if (call == null || peer == null || !isBusy) return;

    _outgoingIceBuffer.add(cand);
    _iceBatchTimer ??= Timer(const Duration(milliseconds: 120), () {
      _iceBatchTimer = null;
      unawaited(_flushOutgoingIce());
    });
  }

  Future<void> _flushOutgoingIce() async {
    final call = _activeCall;
    final peer = _peerProfile;
    if (call == null || peer == null || _outgoingIceBuffer.isEmpty) return;

    final batch = List<IceCandidateData>.from(_outgoingIceBuffer);
    _outgoingIceBuffer.clear();
    try {
      await _signaling.sendCallSignal(
        callId: call.id,
        conversationId: call.conversationId,
        recipientUserId: peer.id,
        targetDeviceUuid: _peerDeviceUuid,
        payload: CallSignalPayload(
          callId: call.id,
          kind: CallSignalKind.ice,
          candidates: batch,
        ),
      );
    } catch (_) {}
  }

  void _handleIceConnectionState(RTCIceConnectionState state) {
    if (!isBusy) return;

    switch (state) {
      case RTCIceConnectionState.RTCIceConnectionStateConnected:
      case RTCIceConnectionState.RTCIceConnectionStateCompleted:
        _ringTimer?.cancel();
        _reconnectTimer?.cancel();
        _reconnectTimer = null;
        _phase = CallPhase.connected;
        _statusNote = null;
        _callClockTimer ??= Timer.periodic(
          const Duration(seconds: 1),
          (_) {
            _elapsed += const Duration(seconds: 1);
            notifyListeners();
          },
        );
        notifyListeners();

      case RTCIceConnectionState.RTCIceConnectionStateDisconnected:
      case RTCIceConnectionState.RTCIceConnectionStateFailed:
        if (_phase == CallPhase.connected || _phase == CallPhase.connecting) {
          _phase = CallPhase.reconnecting;
          _statusNote = 'Reconnecting...';
          notifyListeners();
          unawaited(_attemptIceRestart());
        }

      case RTCIceConnectionState.RTCIceConnectionStateClosed:
        if (isBusy && !_disposingSession) {
          unawaited(
            _terminateLocalSession(
              terminalStatus: CallStatus.ended,
              note: 'Call ended',
              remoteEnded: true,
            ),
          );
        }

      default:
        break;
    }
  }

  Future<void> _attemptIceRestart() async {
    final call = _activeCall;
    final peer = _peerProfile;
    if (call == null || peer == null) return;

    _reconnectTimer ??= Timer(reconnectGracePeriod, () {
      if (_phase == CallPhase.reconnecting) {
        unawaited(
          _terminateLocalSession(
            terminalStatus: CallStatus.failed,
            note: 'Call lost connection. Check your network and try again.',
            isError: true,
          ),
        );
      }
    });

    try {
      await _backend.restartIce();
      if (_isOutgoing) {
        final offer = await _backend.createOffer(iceRestart: true);
        await _signaling.sendCallSignal(
          callId: call.id,
          conversationId: call.conversationId,
          recipientUserId: peer.id,
          targetDeviceUuid: _peerDeviceUuid,
          payload: CallSignalPayload(
            callId: call.id,
            kind: CallSignalKind.offer,
            sdp: offer.sdp,
            sdpType: offer.type,
          ),
        );
      }
    } catch (_) {}
  }

  Future<void> _terminateLocalSession({
    required CallStatus terminalStatus,
    String? note,
    bool isError = false,
    bool remoteEnded = false,
  }) async {
    if (_disposingSession) return;
    _disposingSession = true;

    final call = _activeCall;
    if (call != null) {
      unawaited(CallKitBridge.endCall(call.id));
      if (!remoteEnded && !call.isTerminal) {
        await _signaling.updateCallStatus(call.id, terminalStatus);
      }
      _activeCall = call.copyWith(
        status: terminalStatus,
        endedAt: DateTime.now(),
      );
    }

    await _disposeMediaOnly();
    _phase = CallPhase.ended;
    _statusNote = note;
    _errorMessage = isError ? note : null;
    _disposingSession = false;
    notifyListeners();
  }

  Future<void> _disposeMediaOnly() async {
    _ringTimer?.cancel();
    _ringTimer = null;
    _callClockTimer?.cancel();
    _callClockTimer = null;
    _iceBatchTimer?.cancel();
    _iceBatchTimer = null;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;

    final ch = _sessionChannel;
    _sessionChannel = null;
    if (ch != null) {
      await _signaling.unsubscribeChannel(ch);
    }

    _pendingRemoteCandidates.clear();
    _outgoingIceBuffer.clear();
    _remoteDescriptionSet = false;
    _pendingRemoteOfferSdp = null;
    _pendingRemoteOfferType = null;

    await _backend.disposeSession();
  }

  void _resetCallState() {
    _activeCall = null;
    _peerProfile = null;
    _peerDeviceUuid = null;
    _isOutgoing = false;
    _isMuted = false;
    _isCameraOff = false;
    _hasLocalVideo = false;
    _hasRemoteVideo = false;
    _statusNote = null;
    _errorMessage = null;
    _elapsed = Duration.zero;
    _pendingRemoteCandidates.clear();
    _outgoingIceBuffer.clear();
    _remoteDescriptionSet = false;
    _pendingRemoteOfferSdp = null;
    _pendingRemoteOfferType = null;
    _phase = CallPhase.idle;
  }

  @override
  void dispose() {
    unawaited(_disposeMediaOnly());
    super.dispose();
  }
}
