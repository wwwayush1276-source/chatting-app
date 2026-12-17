import 'dart:async';

import 'package:supabase_flutter/supabase_flutter.dart';

class PresenceRepository {
  PresenceRepository(this._client);

  final SupabaseClient _client;

  final _onlineController = StreamController<Set<String>>.broadcast();
  Set<String> _onlineUserIds = const {};
  RealtimeChannel? _channel;
  Timer? _heartbeatTimer;

  bool _started = false;
  bool _showOnline = true;
  bool _showLastSeen = true;

  String? get currentUserId => _client.auth.currentUser?.id;

  Set<String> get onlineUserIds => _onlineUserIds;

  Stream<Set<String>> get onlineUserIdsStream => _onlineController.stream;

  bool isOnline(String userId) => _onlineUserIds.contains(userId);

  Future<void> setShowOnlineStatus(bool show) async {
    _showOnline = show;
    if (!show) {
      final ch = _channel;
      if (ch != null) {
        try {
          await ch.untrack();
        } catch (_) {}
      }
    } else {
      final ch = _channel;
      final uid = currentUserId;
      if (ch != null && uid != null) {
        try {
          await ch.track({
            'user_id': uid,
            'online_at': DateTime.now().toUtc().toIso8601String(),
          });
        } catch (_) {}
      }
    }
  }

  Future<void> setShowLastSeen(bool show) async {
    _showLastSeen = show;
    if (show) {
      await touchLastSeen();
    }
  }

  Future<void> start({
    bool showOnlineStatus = true,
    bool showLastSeen = true,
  }) async {
    _showOnline = showOnlineStatus;
    _showLastSeen = showLastSeen;
    final uid = currentUserId;
    if (uid == null || _started) return;
    _started = true;

    try {
      final row = await _client
          .from('profiles')
          .select('show_online_status, show_last_seen')
          .eq('id', uid)
          .maybeSingle();
      if (row != null && row['show_online_status'] is bool) {
        _showOnline = row['show_online_status'] as bool;
      }
      if (row != null && row['show_last_seen'] is bool) {
        _showLastSeen = row['show_last_seen'] as bool;
      }
    } catch (_) {}

    await touchLastSeen();
    _heartbeatTimer = Timer.periodic(
      const Duration(seconds: 45),
      (_) => touchLastSeen(),
    );

    final channel = _client.channel(
      'presence:online',
      opts: RealtimeChannelConfig(key: uid),
    );

    void syncPresence() {
      final state = channel.presenceState();
      final next = <String>{};
      for (final singleState in state) {
        if (singleState.key.isNotEmpty) {
          next.add(singleState.key);
        }
        for (final presence in singleState.presences) {
          final pUid = presence.payload['user_id'];
          // Only accept payload user_id when it matches the tracked presence key.
          if (pUid is String &&
              pUid.isNotEmpty &&
              (singleState.key.isEmpty || pUid == singleState.key)) {
            next.add(pUid);
          }
        }
      }
      _onlineUserIds = next;
      if (!_onlineController.isClosed) {
        _onlineController.add(next);
      }
    }

    channel
        .onPresenceSync((_) => syncPresence())
        .onPresenceJoin((_) => syncPresence())
        .onPresenceLeave((_) => syncPresence())
        .subscribe((status, _) async {
      if (status == RealtimeSubscribeStatus.subscribed && _showOnline) {
        await channel.track({
          'user_id': uid,
          'online_at': DateTime.now().toUtc().toIso8601String(),
        });
      }
    });

    _channel = channel;
  }

  Future<void> touchLastSeen() async {
    final uid = currentUserId;
    if (uid == null || !_showLastSeen) return;
    try {
      await _client
          .from('profiles')
          .update({'last_seen_at': DateTime.now().toUtc().toIso8601String()})
          .eq('id', uid);
    } catch (_) {
      // Best-effort heartbeat.
    }
  }

  Future<DateTime?> fetchLastSeen(String userId) async {
    try {
      final row = await _client
          .from('profiles')
          .select('last_seen_at, show_last_seen')
          .eq('id', userId)
          .maybeSingle();
      if (row == null) return null;
      if (row['show_last_seen'] == false) return null;
      if (row['last_seen_at'] == null) return null;
      return DateTime.parse(row['last_seen_at'] as String).toLocal();
    } catch (_) {
      return null;
    }
  }

  Future<void> stop() async {
    _started = false;
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
    await touchLastSeen();
    final channel = _channel;
    _channel = null;
    if (channel != null) {
      await _client.removeChannel(channel);
    }
    _onlineUserIds = const {};
  }

  void dispose() {
    _heartbeatTimer?.cancel();
    _onlineController.close();
  }
}
