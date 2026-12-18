import 'dart:async';

import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/errors/app_failure.dart';
import '../../auth/domain/user_profile.dart';
import '../../crypto/data/device_key_service.dart';
import '../../crypto/data/key_verification_service.dart';
import '../../crypto/data/signal_protocol_service.dart';
import '../../crypto/domain/signal_decrypted_payload.dart';
import '../domain/call_record.dart';
import '../domain/call_signal_payload.dart';

class DecryptedCallSignal {
  const DecryptedCallSignal({
    required this.signalRowId,
    required this.callId,
    required this.conversationId,
    required this.senderId,
    required this.senderDeviceUuid,
    required this.payload,
  });

  final String signalRowId;
  final String callId;
  final String conversationId;
  final String senderId;
  final String senderDeviceUuid;
  final CallSignalPayload payload;
}

class CallSignalingRepository {
  CallSignalingRepository(
    this._client, {
    DeviceKeyService? deviceKeyService,
    SignalProtocolService? signalService,
    this.keyVerificationService,
  })  : _deviceKeyService = deviceKeyService ?? DeviceKeyService(_client),
        _signalService = signalService ?? SignalProtocolService(_client);

  final SupabaseClient _client;
  final DeviceKeyService _deviceKeyService;
  final SignalProtocolService _signalService;
  final KeyVerificationService? keyVerificationService;

  final Map<String, int> _deviceSignalIdCache = {};
  Future<void> _cryptoQueue = Future<void>.value();

  String? get currentUserId => _client.auth.currentUser?.id;

  /// Serializes Signal Double Ratchet encrypt/decrypt operations so parallel
  /// ICE batches never race on chain keys in `SecureSignalStore`.
  Future<T> _serializedCrypto<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _cryptoQueue = _cryptoQueue.then((_) async {
      try {
        completer.complete(await action());
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });
    return completer.future;
  }

  Future<CallRecord> createCall({
    required String conversationId,
    required String calleeId,
    required CallType type,
  }) async {
    final uid = currentUserId;
    if (uid == null) throw const AppFailure('Sign in before placing calls.');
    if (calleeId == uid) throw const AppFailure('You cannot call yourself.');

    try {
      final blockRows = await _client
          .from('user_blocks')
          .select('blocker_id')
          .or(
            'and(blocker_id.eq.$uid,blocked_id.eq.$calleeId),'
            'and(blocker_id.eq.$calleeId,blocked_id.eq.$uid)',
          )
          .limit(1);
      if ((blockRows as List).isNotEmpty) {
        throw const AppFailure('Calls are blocked between you and this user.');
      }

      final calleeRow = await _client
          .from('profiles')
          .select('allow_incoming_calls')
          .eq('id', calleeId)
          .maybeSingle();
      if (calleeRow != null && calleeRow['allow_incoming_calls'] == false) {
        throw const AppFailure('This user is not accepting incoming calls.');
      }

      final verifier = keyVerificationService;
      if (verifier != null) {
        await verifier.assertTrustedBeforeSend(calleeId);
      }

      final row = await _client
          .from('calls')
          .insert({
            'conversation_id': conversationId,
            'caller_id': uid,
            'callee_id': calleeId,
            'type': type.name,
            'status': CallStatus.ringing.name,
          })
          .select()
          .single();
      return CallRecord.fromMap(row);
    } on PostgrestException catch (e) {
      throw AppFailure('Unable to start call: ${e.message}');
    }
  }

  Future<CallRecord?> fetchCall(String callId) async {
    try {
      final row = await _client
          .from('calls')
          .select()
          .eq('id', callId)
          .maybeSingle();
      return row == null ? null : CallRecord.fromMap(row);
    } on PostgrestException catch (e) {
      throw AppFailure('Failed to load call: ${e.message}');
    }
  }

  Future<CallRecord?> updateCallStatus(String callId, CallStatus status) async {
    try {
      final row = await _client
          .from('calls')
          .update({'status': status.name})
          .eq('id', callId)
          .select()
          .maybeSingle();
      return row == null ? null : CallRecord.fromMap(row);
    } on PostgrestException {
      return null;
    }
  }

  Future<List<CallRecord>> listCallsForConversation(
    String conversationId, {
    int limit = 25,
  }) async {
    try {
      final rows = await _client
          .from('calls')
          .select()
          .eq('conversation_id', conversationId)
          .order('started_at', ascending: false)
          .limit(limit.clamp(1, 50));

      return (rows as List<dynamic>)
          .cast<Map<String, dynamic>>()
          .map(CallRecord.fromMap)
          .toList(growable: false);
    } catch (_) {
      return const [];
    }
  }

  Future<List<CallHistoryItem>> listRecentCallHistory({int limit = 25}) async {
    final uid = currentUserId;
    if (uid == null) return const [];
    try {
      final rows = await _client
          .from('calls')
          .select()
          .or('caller_id.eq.$uid,callee_id.eq.$uid')
          .order('started_at', ascending: false)
          .limit(limit.clamp(1, 50));

      final calls = (rows as List<dynamic>)
          .cast<Map<String, dynamic>>()
          .map(CallRecord.fromMap)
          .toList(growable: false);
      if (calls.isEmpty) return const [];

      final peerIds = calls
          .map((c) => c.callerId == uid ? c.calleeId : c.callerId)
          .toSet()
          .toList(growable: false);

      final profileRows = await _client
          .from('profiles')
          .select()
          .inFilter('id', peerIds);

      final profilesById = {
        for (final row
            in (profileRows as List<dynamic>).cast<Map<String, dynamic>>())
          row['id'] as String: UserProfile.fromMap(row),
      };

      final history = <CallHistoryItem>[];
      for (final call in calls) {
        final peerId = call.callerId == uid ? call.calleeId : call.callerId;
        final peer = profilesById[peerId];
        if (peer == null) continue;
        history.add(
          CallHistoryItem(
            call: call,
            peer: peer,
            isOutgoing: call.callerId == uid,
          ),
        );
      }
      return history;
    } on PostgrestException catch (e) {
      throw AppFailure('Failed to load call history: ${e.message}');
    }
  }

  /// Encrypts [payload] with the existing pairwise Signal Double Ratchet
  /// session for the peer's active devices and writes ephemeral envelopes to
  /// `public.call_signals`. Never logs SDP, ICE candidates, or keys.
  Future<void> sendCallSignal({
    required String callId,
    required String conversationId,
    required String recipientUserId,
    String? targetDeviceUuid,
    required CallSignalPayload payload,
  }) {
    return _serializedCrypto(() async {
      final uid = currentUserId;
      if (uid == null) throw const AppFailure('Not authenticated.');

      final verifier = keyVerificationService;
      if (verifier != null) {
        await verifier.assertTrustedBeforeSend(recipientUserId);
      }

      final status = await _deviceKeyService.ensureDeviceKeysRegistered();
      final store = _deviceKeyService.storeForUser(uid);
      await store.load();

      var query = _client
          .from('devices')
          .select('id, user_id, signal_device_id')
          .eq('user_id', recipientUserId)
          .isFilter('revoked_at', null);

      if (targetDeviceUuid != null) {
        query = query.eq('id', targetDeviceUuid);
      }

      final deviceRows = await query;
      final targets = (deviceRows as List<dynamic>)
          .cast<Map<String, dynamic>>()
          .map(
            (d) => RemoteDeviceTarget(
              deviceUuid: d['id'] as String,
              userId: d['user_id'] as String,
              signalDeviceId: d['signal_device_id'] as int,
            ),
          )
          .toList(growable: false);

      if (targets.isEmpty) {
        throw const AppFailure('Recipient has no active registered devices.');
      }

      final envelopes = await _signalService.encryptPayload(
        store: store,
        targets: targets,
        payload: payload.toJson(),
      );

      final insertRows = envelopes
          .map(
            (e) => {
              'call_id': callId,
              'conversation_id': conversationId,
              'sender_id': uid,
              'sender_device_uuid': status.deviceUuid,
              'recipient_user_id': e.recipientUserId,
              'recipient_device_uuid': e.recipientDeviceUuid,
              'protocol_type': e.protocolType,
              'ciphertext': e.ciphertextBase64,
            },
          )
          .toList(growable: false);

      await _client.from('call_signals').insert(insertRows);
    });
  }

  /// Fetches and decrypts any pending ephemeral `call_signals` addressed to
  /// this device for [callId], deleting each delivered row immediately.
  Future<List<DecryptedCallSignal>> fetchPendingSignals(String callId) async {
    final uid = currentUserId;
    if (uid == null) return const [];
    final status = await _deviceKeyService.ensureDeviceKeysRegistered();

    final rows = await _client
        .from('call_signals')
        .select()
        .eq('call_id', callId)
        .eq('recipient_device_uuid', status.deviceUuid)
        .order('created_at', ascending: true);

    final out = <DecryptedCallSignal>[];
    for (final row in (rows as List<dynamic>).cast<Map<String, dynamic>>()) {
      final dec = await decryptAndAcknowledgeSignal(row);
      if (dec != null) out.add(dec);
    }
    return out;
  }

  Future<DecryptedCallSignal?> decryptAndAcknowledgeSignal(
    Map<String, dynamic> row,
  ) {
    return _serializedCrypto(() async {
      final uid = currentUserId;
      if (uid == null) return null;

      final status = await _deviceKeyService.ensureDeviceKeysRegistered();
      if (row['recipient_device_uuid'] != status.deviceUuid) return null;

      final rowId = row['id'] as String;
      final callId = row['call_id'] as String;
      final convId = row['conversation_id'] as String;
      final senderId = row['sender_id'] as String;
      final senderDeviceUuid = row['sender_device_uuid'] as String;
      final protocolType = row['protocol_type'] as String;
      final ciphertext = row['ciphertext'] as String;

      final store = _deviceKeyService.storeForUser(uid);
      await store.load();
      final senderSignalId = await _resolveSignalDeviceId(senderDeviceUuid);

      try {
        final decrypted = await _signalService.decryptPayload(
          store: store,
          conversationId: convId,
          senderUserId: senderId,
          senderSignalDeviceId: senderSignalId,
          protocolType: protocolType,
          ciphertextBase64: ciphertext,
        );

        // Delete delivered ephemeral envelope on server immediately.
        await _deleteSignalRowBestEffort(rowId, uid);

        if (decrypted.type != SignalPayloadType.callSignal ||
            decrypted.callSignal == null) {
          return null;
        }
        final signal = CallSignalPayload.fromJson(decrypted.callSignal!);
        if (signal.callId != callId) return null;

        return DecryptedCallSignal(
          signalRowId: rowId,
          callId: callId,
          conversationId: convId,
          senderId: senderId,
          senderDeviceUuid: senderDeviceUuid,
          payload: signal,
        );
      } catch (_) {
        await _deleteSignalRowBestEffort(rowId, uid);
        return null;
      }
    });
  }

  Future<void> _deleteSignalRowBestEffort(String rowId, String uid) async {
    try {
      await _client
          .from('call_signals')
          .delete()
          .eq('id', rowId)
          .eq('recipient_user_id', uid);
    } catch (_) {}
  }

  Future<int> _resolveSignalDeviceId(String deviceUuid) async {
    final cached = _deviceSignalIdCache[deviceUuid];
    if (cached != null) return cached;

    final row = await _client
        .from('devices')
        .select('signal_device_id')
        .eq('id', deviceUuid)
        .single();
    final signalId = row['signal_device_id'] as int;
    _deviceSignalIdCache[deviceUuid] = signalId;
    return signalId;
  }

  RealtimeChannel subscribeToIncomingCalls({
    required void Function(CallRecord call) onCallEvent,
  }) {
    final uid = currentUserId;
    final channel = _client.channel('calls_inbox:${uid ?? 'anon'}');
    if (uid == null) return channel;

    channel
        .onPostgresChanges(
          event: PostgresChangeEvent.insert,
          schema: 'public',
          table: 'calls',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'callee_id',
            value: uid,
          ),
          callback: (payload) {
            try {
              onCallEvent(CallRecord.fromMap(payload.newRecord));
            } catch (_) {}
          },
        )
        .onPostgresChanges(
          event: PostgresChangeEvent.update,
          schema: 'public',
          table: 'calls',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'callee_id',
            value: uid,
          ),
          callback: (payload) {
            try {
              onCallEvent(CallRecord.fromMap(payload.newRecord));
            } catch (_) {}
          },
        )
        .subscribe();

    return channel;
  }

  RealtimeChannel subscribeToCallSession({
    required String callId,
    required void Function(CallRecord updated) onCallUpdated,
    required void Function(DecryptedCallSignal signal) onSignal,
  }) {
    final uid = currentUserId;
    final channel = _client.channel('call_session:$callId:${uid ?? 'anon'}');
    if (uid == null) return channel;

    channel
        .onPostgresChanges(
          event: PostgresChangeEvent.update,
          schema: 'public',
          table: 'calls',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'id',
            value: callId,
          ),
          callback: (payload) {
            try {
              onCallUpdated(CallRecord.fromMap(payload.newRecord));
            } catch (_) {}
          },
        )
        .onPostgresChanges(
          event: PostgresChangeEvent.insert,
          schema: 'public',
          table: 'call_signals',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'call_id',
            value: callId,
          ),
          callback: (payload) async {
            if (payload.newRecord['recipient_user_id'] != uid) return;
            final decoded =
                await decryptAndAcknowledgeSignal(payload.newRecord);
            if (decoded != null) {
              onSignal(decoded);
            }
          },
        )
        .subscribe();

    return channel;
  }

  Future<void> unsubscribeChannel(RealtimeChannel? channel) async {
    if (channel != null) {
      await _client.removeChannel(channel);
    }
  }
}
