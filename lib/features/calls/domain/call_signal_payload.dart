enum CallSignalKind { offer, answer, ice, hangup, busy, decline }

class IceCandidateData {
  const IceCandidateData({
    required this.candidate,
    this.sdpMid,
    this.sdpMLineIndex,
  });

  final String candidate;
  final String? sdpMid;
  final int? sdpMLineIndex;

  Map<String, dynamic> toJson() => {
        'candidate': candidate,
        if (sdpMid != null) 'sdpMid': sdpMid,
        if (sdpMLineIndex != null) 'sdpMLineIndex': sdpMLineIndex,
      };

  factory IceCandidateData.fromJson(Map<String, dynamic> json) {
    return IceCandidateData(
      candidate: json['candidate'] as String,
      sdpMid: json['sdpMid'] as String?,
      sdpMLineIndex: (json['sdpMLineIndex'] as num?)?.toInt(),
    );
  }
}

/// Encrypted Signal payload carried inside `public.call_signals`.
/// Encrypted end-to-end with the pairwise Signal Double Ratchet session so
/// the server never sees SDP, DTLS fingerprints, or ICE candidates.
class CallSignalPayload {
  const CallSignalPayload({
    required this.callId,
    required this.kind,
    this.sdp,
    this.sdpType,
    this.candidates = const [],
    this.answeredDeviceUuid,
    this.reason,
  });

  final String callId;
  final CallSignalKind kind;
  final String? sdp;
  final String? sdpType;
  final List<IceCandidateData> candidates;
  final String? answeredDeviceUuid;
  final String? reason;

  Map<String, dynamic> toJson() => {
        'v': 1,
        'type': 'call_signal',
        'callId': callId,
        'signalKind': kind.name,
        if (sdp != null) 'sdp': sdp,
        if (sdpType != null) 'sdpType': sdpType,
        if (candidates.isNotEmpty)
          'candidates': candidates.map((c) => c.toJson()).toList(),
        if (answeredDeviceUuid != null)
          'answeredDeviceUuid': answeredDeviceUuid,
        if (reason != null) 'reason': reason,
      };

  factory CallSignalPayload.fromJson(Map<String, dynamic> json) {
    final rawKind = (json['signalKind'] as String?) ?? 'hangup';
    final kind = CallSignalKind.values.firstWhere(
      (k) => k.name == rawKind,
      orElse: () => CallSignalKind.hangup,
    );
    final rawCandidates = json['candidates'];
    final candidates = rawCandidates is List
        ? rawCandidates
            .whereType<Map<String, dynamic>>()
            .map(IceCandidateData.fromJson)
            .toList(growable: false)
        : const <IceCandidateData>[];

    return CallSignalPayload(
      callId: (json['callId'] as String?) ?? '',
      kind: kind,
      sdp: json['sdp'] as String?,
      sdpType: json['sdpType'] as String?,
      candidates: candidates,
      answeredDeviceUuid: json['answeredDeviceUuid'] as String?,
      reason: json['reason'] as String?,
    );
  }
}
