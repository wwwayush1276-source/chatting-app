import 'package:material_ui/material_ui.dart';

import '../../../core/utils/time_format.dart';
import '../../auth/domain/user_profile.dart';
import '../../profile/data/profile_repository.dart';
import '../../profile/presentation/profile_avatar.dart';
import '../data/call_signaling_repository.dart';
import '../domain/call_record.dart';

class CallHistoryScreen extends StatefulWidget {
  const CallHistoryScreen({
    super.key,
    required this.signalingRepository,
    required this.profileRepository,
    required this.onCallBack,
  });

  final CallSignalingRepository signalingRepository;
  final ProfileRepository profileRepository;
  final Future<void> Function(
    String conversationId,
    UserProfile peer,
    CallType type,
  ) onCallBack;

  @override
  State<CallHistoryScreen> createState() => _CallHistoryScreenState();
}

class _CallHistoryScreenState extends State<CallHistoryScreen> {
  late Future<List<CallHistoryItem>> _historyFuture;

  @override
  void initState() {
    super.initState();
    _historyFuture = widget.signalingRepository.listRecentCallHistory();
  }

  void _reload() {
    setState(() {
      _historyFuture = widget.signalingRepository.listRecentCallHistory();
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final myUid = widget.signalingRepository.currentUserId ?? '';

    return Scaffold(
      appBar: AppBar(
        title: const Text('Call History'),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            onPressed: _reload,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: FutureBuilder<List<CallHistoryItem>>(
              future: _historyFuture,
              builder: (context, snapshot) {
                if (snapshot.connectionState == ConnectionState.waiting) {
                  return const Center(child: CircularProgressIndicator());
                }
                if (snapshot.hasError) {
                  return Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            'Could not load calls right now.',
                            style: theme.textTheme.titleMedium,
                          ),
                          const SizedBox(height: 12),
                          OutlinedButton(
                            onPressed: _reload,
                            child: const Text('Retry'),
                          ),
                        ],
                      ),
                    ),
                  );
                }

                final items = snapshot.data ?? const [];
                if (items.isEmpty) {
                  return Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.call_outlined,
                            size: 44,
                            color: theme.colorScheme.primary,
                          ),
                          const SizedBox(height: 12),
                          Text(
                            'No calls yet',
                            style: theme.textTheme.titleMedium,
                          ),
                          const SizedBox(height: 6),
                          Text(
                            'Open any 1-to-1 chat and tap the phone or video icon to place an end-to-end encrypted call.',
                            textAlign: TextAlign.center,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                }

                return ListView.separated(
                  itemCount: items.length,
                  separatorBuilder: (_, _) => const Divider(height: 1),
                  itemBuilder: (context, index) {
                    final item = items[index];
                    final call = item.call;
                    final isMissedOrFailed =
                        call.status == CallStatus.missed ||
                            call.status == CallStatus.declined ||
                            call.status == CallStatus.failed;
                    final dirIcon = isMissedOrFailed && !item.isOutgoing
                        ? Icons.call_missed
                        : item.isOutgoing
                            ? Icons.call_made
                            : Icons.call_received;

                    return ListTile(
                      leading: ProfileAvatar(
                        profileRepository: widget.profileRepository,
                        displayName: item.peer.displayName,
                        avatarPath: item.peer.avatarUrl,
                        radius: 22,
                      ),
                      title: Text(item.peer.displayName),
                      subtitle: Row(
                        children: [
                          Icon(
                            dirIcon,
                            size: 14,
                            color: isMissedOrFailed
                                ? theme.colorScheme.error
                                : theme.colorScheme.primary,
                          ),
                          const SizedBox(width: 4),
                          Expanded(
                            child: Text(
                              '${call.systemMessageText(myUserId: myUid)} • ${formatConversationTime(call.startedAt)}',
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            tooltip: 'Audio call',
                            onPressed: () => widget.onCallBack(
                              call.conversationId,
                              item.peer,
                              CallType.audio,
                            ),
                            icon: const Icon(Icons.call_outlined),
                          ),
                          IconButton(
                            tooltip: 'Video call',
                            onPressed: () => widget.onCallBack(
                              call.conversationId,
                              item.peer,
                              CallType.video,
                            ),
                            icon: const Icon(Icons.videocam_outlined),
                          ),
                        ],
                      ),
                      onTap: () => widget.onCallBack(
                        call.conversationId,
                        item.peer,
                        call.type,
                      ),
                    );
                  },
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
