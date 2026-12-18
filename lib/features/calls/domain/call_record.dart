import '../../auth/domain/user_profile.dart';

enum CallType { audio, video }

enum CallStatus { ringing, accepted, declined, missed, ended, failed }

enum CallPhase {
  idle,
  outgoing,
  incoming,
  connecting,
  connected,
  reconnecting,
  ended,
}

class CallRecord {
  const CallRecord({
    required this.id,
    required this.conversationId,
    required this.callerId,
    required this.calleeId,
    required this.type,
    required this.status,
    required this.startedAt,
    this.answeredAt,
    this.endedAt,
  });

  final String id;
  final String conversationId;
  final String callerId;
  final String calleeId;
  final CallType type;
  final CallStatus status;
  final DateTime startedAt;
  final DateTime? answeredAt;
  final DateTime? endedAt;

  bool get isTerminal =>
      status == CallStatus.declined ||
      status == CallStatus.missed ||
      status == CallStatus.ended ||
      status == CallStatus.failed;

  Duration? get duration {
    final start = answeredAt;
    final end = endedAt;
    if (start == null || end == null || end.isBefore(start)) return null;
    return end.difference(start);
  }

  static String formatDuration(Duration d) {
    final totalSecs = d.inSeconds;
    final hours = totalSecs ~/ 3600;
    final mins = (totalSecs % 3600) ~/ 60;
    final secs = totalSecs % 60;
    final mm = mins.toString().padLeft(hours > 0 ? 2 : 1, '0');
    final ss = secs.toString().padLeft(2, '0');
    return hours > 0 ? '$hours:$mm:$ss' : '$mm:$ss';
  }

  /// Builds a concise, content-free system line for the chat timeline.
  String systemMessageText({required String myUserId}) {
    final isOutgoing = callerId == myUserId;
    final kindLabel = type == CallType.video ? 'Video call' : 'Audio call';
    final kindLower = type == CallType.video ? 'video call' : 'audio call';

    switch (status) {
      case CallStatus.ended:
        final dur = duration;
        if (dur != null && dur.inSeconds > 0) {
          return '$kindLabel, ${formatDuration(dur)}';
        }
        return isOutgoing ? 'Cancelled $kindLower' : '$kindLabel ended';
      case CallStatus.missed:
        return isOutgoing ? 'Unanswered $kindLower' : 'Missed $kindLower';
      case CallStatus.declined:
        return isOutgoing ? '$kindLabel declined' : 'Declined $kindLower';
      case CallStatus.failed:
        return '$kindLabel failed';
      case CallStatus.ringing:
        return isOutgoing ? 'Calling...' : 'Incoming $kindLower';
      case CallStatus.accepted:
        return '$kindLabel in progress';
    }
  }

  CallRecord copyWith({
    CallStatus? status,
    DateTime? answeredAt,
    DateTime? endedAt,
  }) {
    return CallRecord(
      id: id,
      conversationId: conversationId,
      callerId: callerId,
      calleeId: calleeId,
      type: type,
      status: status ?? this.status,
      startedAt: startedAt,
      answeredAt: answeredAt ?? this.answeredAt,
      endedAt: endedAt ?? this.endedAt,
    );
  }

  factory CallRecord.fromMap(Map<String, dynamic> map) {
    final rawType = (map['type'] as String?) ?? 'audio';
    final rawStatus = (map['status'] as String?) ?? 'ringing';
    return CallRecord(
      id: map['id'] as String,
      conversationId: map['conversation_id'] as String,
      callerId: map['caller_id'] as String,
      calleeId: map['callee_id'] as String,
      type: CallType.values.firstWhere(
        (t) => t.name == rawType,
        orElse: () => CallType.audio,
      ),
      status: CallStatus.values.firstWhere(
        (s) => s.name == rawStatus,
        orElse: () => CallStatus.ringing,
      ),
      startedAt: DateTime.parse(map['started_at'] as String).toLocal(),
      answeredAt: map['answered_at'] != null
          ? DateTime.parse(map['answered_at'] as String).toLocal()
          : null,
      endedAt: map['ended_at'] != null
          ? DateTime.parse(map['ended_at'] as String).toLocal()
          : null,
    );
  }
}

class CallHistoryItem {
  const CallHistoryItem({
    required this.call,
    required this.peer,
    required this.isOutgoing,
  });

  final CallRecord call;
  final UserProfile peer;
  final bool isOutgoing;
}
