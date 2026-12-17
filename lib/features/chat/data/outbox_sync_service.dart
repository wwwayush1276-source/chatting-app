import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';

import 'message_repository.dart';

/// Watches connectivity + periodic retry timer and automatically flushes
/// queued encrypted outbound messages when the device returns online.
class OutboxSyncService {
  OutboxSyncService({
    required this.messageRepository,
    Connectivity? connectivity,
  }) : _connectivity = connectivity ?? Connectivity();

  final MessageRepository messageRepository;
  final Connectivity _connectivity;

  final _flushedConvController = StreamController<String>.broadcast();
  StreamSubscription<List<ConnectivityResult>>? _connectivitySub;
  Timer? _retryTimer;
  bool _flushing = false;
  bool _started = false;

  Stream<String> get conversationFlushedStream => _flushedConvController.stream;

  void start() {
    if (_started) return;
    _started = true;

    _connectivitySub = _connectivity.onConnectivityChanged.listen((results) {
      final hasNetwork =
          results.any((result) => result != ConnectivityResult.none);
      if (hasNetwork) {
        flushQueue(force: true);
      }
    });

    _retryTimer = Timer.periodic(
      const Duration(seconds: 5),
      (_) => flushQueue(),
    );

    flushQueue(force: true);
  }

  Future<int> flushQueue({bool force = false}) async {
    if (_flushing) return 0;
    _flushing = true;
    var sentCount = 0;

    try {
      final affectedConvs = await messageRepository.flushPendingOutbox(
        force: force,
      );
      sentCount = affectedConvs.length;
      for (final convId in affectedConvs) {
        if (!_flushedConvController.isClosed) {
          _flushedConvController.add(convId);
        }
      }
    } finally {
      _flushing = false;
    }

    return sentCount;
  }

  Future<void> retryNow({
    required String conversationId,
    required String localMessageId,
  }) async {
    final queue = messageRepository.outboxQueueForCurrentUser();
    if (queue != null) {
      final items = await queue.loadAll();
      final target = items
          .where((i) => i.localMessageId == localMessageId)
          .firstOrNull;
      if (target != null) {
        await queue.update(
          target.copyWith(
            nextRetryAt: DateTime.now().subtract(const Duration(seconds: 1)),
          ),
        );
      }
    }
    await flushQueue(force: true);
  }

  Future<void> stop() async {
    _retryTimer?.cancel();
    _retryTimer = null;
    await _connectivitySub?.cancel();
    _connectivitySub = null;
    _started = false;
  }

  void dispose() {
    _retryTimer?.cancel();
    _connectivitySub?.cancel();
    _flushedConvController.close();
  }
}
