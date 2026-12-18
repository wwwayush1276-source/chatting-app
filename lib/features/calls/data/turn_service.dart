import 'package:supabase_flutter/supabase_flutter.dart';

class TurnCredentialsBundle {
  const TurnCredentialsBundle({
    required this.iceServers,
    required this.turnConfigured,
    required this.ttlSeconds,
  });

  final List<Map<String, dynamic>> iceServers;
  final bool turnConfigured;
  final int ttlSeconds;

  static const List<Map<String, dynamic>> publicStunFallback = [
    {'urls': 'stun:stun.l.google.com:19302'},
    {'urls': 'stun:stun1.l.google.com:19302'},
  ];
}

/// Fetches short-lived TURN credentials from the `get-turn-credentials`
/// Edge Function. TURN credentials are never stored in `.env` or logged.
class TurnService {
  TurnService(this._client);

  final SupabaseClient _client;

  Future<TurnCredentialsBundle> fetchIceServers({
    required String conversationId,
  }) async {
    try {
      final response = await _client.functions.invoke(
        'get-turn-credentials',
        body: {'conversationId': conversationId},
      );

      final data = response.data;
      if (response.status < 400 && data is Map) {
        final rawServers = data['iceServers'];
        final parsed = rawServers is List
            ? rawServers
                .whereType<Map>()
                .map((e) => Map<String, dynamic>.from(e))
                .toList(growable: false)
            : TurnCredentialsBundle.publicStunFallback;

        return TurnCredentialsBundle(
          iceServers: parsed.isEmpty
              ? TurnCredentialsBundle.publicStunFallback
              : parsed,
          turnConfigured: (data['turnConfigured'] as bool?) ?? false,
          ttlSeconds: (data['ttlSeconds'] as num?)?.toInt() ?? 300,
        );
      }
    } catch (_) {
      // Fall back cleanly to public STUN if TURN lookup fails. Never log secrets.
    }

    return const TurnCredentialsBundle(
      iceServers: TurnCredentialsBundle.publicStunFallback,
      turnConfigured: false,
      ttlSeconds: 300,
    );
  }
}
