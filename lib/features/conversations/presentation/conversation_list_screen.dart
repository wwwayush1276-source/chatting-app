import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/utils/time_format.dart';
import '../../chat/data/message_repository.dart';
import '../../chat/data/outbox_sync_service.dart';
import '../../chat/domain/decrypted_message.dart';
import '../../chat/presentation/chat_screen.dart';
import '../../presence/data/presence_repository.dart';
import '../../profile/data/profile_repository.dart';
import '../../profile/presentation/profile_avatar.dart';
import '../../profile/presentation/user_search_screen.dart';
import '../data/conversation_repository.dart';
import '../domain/conversation_summary.dart';
import 'create_group_screen.dart';
import 'group_avatar.dart';

class ConversationListScreen extends StatefulWidget {
  const ConversationListScreen({
    super.key,
    required this.conversationRepository,
    required this.messageRepository,
    required this.profileRepository,
    this.presenceRepository,
    this.outboxSyncService,
  });

  final ConversationRepository conversationRepository;
  final MessageRepository messageRepository;
  final ProfileRepository profileRepository;
  final PresenceRepository? presenceRepository;
  final OutboxSyncService? outboxSyncService;

  @override
  State<ConversationListScreen> createState() => _ConversationListScreenState();
}

class _ConversationListScreenState extends State<ConversationListScreen> {
  final _searchController = TextEditingController();

  List<ConversationSummary> _conversations = const [];
  Set<String> _onlineUserIds = const {};
  bool _loading = true;
  String? _errorMessage;

  bool _searchMode = false;
  List<DecryptedMessage> _localSearchResults = const [];

  RealtimeChannel? _inboxChannel;
  StreamSubscription<Set<String>>? _presenceSub;
  StreamSubscription<String>? _outboxSub;

  @override
  void initState() {
    super.initState();
    _initPresence();
    _outboxSub = widget.outboxSyncService?.conversationFlushedStream.listen(
      (_) => _refresh(),
    );
    _loadAndSubscribe();
  }

  @override
  void dispose() {
    _outboxSub?.cancel();
    _presenceSub?.cancel();
    final channel = _inboxChannel;
    _inboxChannel = null;
    if (channel != null) {
      widget.messageRepository.unsubscribeChannel(channel);
    }
    _searchController.dispose();
    super.dispose();
  }

  void _initPresence() {
    final presence = widget.presenceRepository;
    if (presence == null) return;
    _onlineUserIds = presence.onlineUserIds;
    _presenceSub = presence.onlineUserIdsStream.listen((ids) {
      if (mounted) {
        setState(() => _onlineUserIds = ids);
      }
    });
  }

  Future<void> _loadAndSubscribe() async {
    _inboxChannel = widget.messageRepository.subscribeToInbox(
      onIncomingEnvelope: _refresh,
    );
    await _refresh();
  }

  Future<void> _refresh() async {
    try {
      await widget.messageRepository.syncAllPendingInbox();
      final list = await widget.conversationRepository.listConversations();
      if (!mounted) return;
      setState(() {
        _conversations = list;
        _loading = false;
        _errorMessage = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _errorMessage = '$e';
      });
    }
  }

  Future<void> _runLocalSearch(String query) async {
    if (query.trim().isEmpty) {
      setState(() => _localSearchResults = const []);
      return;
    }
    final hits = await widget.messageRepository.searchLocalMessages(
      query: query,
    );
    if (!mounted) return;
    setState(() => _localSearchResults = hits);
  }

  Future<void> _openConversation(ConversationSummary summary) async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ChatScreen(
          conversation: summary,
          messageRepository: widget.messageRepository,
          profileRepository: widget.profileRepository,
          conversationRepository: widget.conversationRepository,
          presenceRepository: widget.presenceRepository,
          outboxSyncService: widget.outboxSyncService,
        ),
      ),
    );
    if (mounted) {
      await _refresh();
    }
  }

  Future<void> _startNewGroup() async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => CreateGroupScreen(
          conversationRepository: widget.conversationRepository,
          profileRepository: widget.profileRepository,
          messageRepository: widget.messageRepository,
          presenceRepository: widget.presenceRepository,
        ),
      ),
    );
    if (mounted) {
      await _refresh();
    }
  }

  Future<void> _startNewChat() async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => UserSearchScreen(
          profileRepository: widget.profileRepository,
          conversationRepository: widget.conversationRepository,
          messageRepository: widget.messageRepository,
          presenceRepository: widget.presenceRepository,
        ),
      ),
    );
    if (mounted) {
      await _refresh();
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Encrypted Chats'),
        actions: [
          IconButton(
            tooltip: 'New encrypted group',
            onPressed: _startNewGroup,
            icon: const Icon(Icons.group_add_outlined),
          ),
          IconButton(
            tooltip: 'Search cached messages on device',
            onPressed: () {
              setState(() {
                _searchMode = !_searchMode;
                if (!_searchMode) {
                  _searchController.clear();
                  _localSearchResults = const [];
                }
              });
            },
            icon: Icon(_searchMode ? Icons.search_off : Icons.search),
          ),
          IconButton(
            tooltip: 'Refresh chats',
            onPressed: _refresh,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _startNewChat,
        icon: const Icon(Icons.chat_bubble_outline),
        label: const Text('New Chat'),
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: Column(
              children: [
                if (_searchMode)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                    child: TextField(
                      controller: _searchController,
                      autofocus: true,
                      onChanged: _runLocalSearch,
                      decoration: const InputDecoration(
                        labelText: 'Search all cached messages (on-device)',
                        prefixIcon: Icon(Icons.search),
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                  ),
                Expanded(child: _buildBody(theme)),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildBody(ThemeData theme) {
    if (_searchMode && _searchController.text.trim().isNotEmpty) {
      if (_localSearchResults.isEmpty) {
        return Center(
          child: Text(
            'No cached messages match "${_searchController.text.trim()}".',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        );
      }
      final byConvId = {
        for (final c in _conversations) c.conversationId: c,
      };
      return ListView.separated(
        itemCount: _localSearchResults.length,
        separatorBuilder: (_, _) => const Divider(height: 1),
        itemBuilder: (context, index) {
          final msg = _localSearchResults[index];
          final conv = byConvId[msg.conversationId];
          return ListTile(
            leading: const Icon(Icons.lock_outline),
            title: Text(conv?.title ?? 'Encrypted Chat'),
            subtitle: Text(
              msg.isMine ? 'You: ${msg.body}' : msg.body,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: Text(
              formatConversationTime(msg.createdAt),
              style: theme.textTheme.labelSmall,
            ),
            onTap: conv != null ? () => _openConversation(conv) : null,
          );
        },
      );
    }

    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_errorMessage != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                _errorMessage!,
                style: TextStyle(color: theme.colorScheme.error),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 12),
              OutlinedButton(
                onPressed: _refresh,
                child: const Text('Retry'),
              ),
            ],
          ),
        ),
      );
    }
    if (_conversations.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.lock_outline,
                size: 48,
                color: theme.colorScheme.primary,
              ),
              const SizedBox(height: 12),
              Text(
                'No encrypted chats yet',
                style: theme.textTheme.titleMedium,
              ),
              const SizedBox(height: 6),
              Text(
                'Tap New Chat to search a user by @username and start an end-to-end encrypted conversation.',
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

    return RefreshIndicator(
      onRefresh: _refresh,
      child: ListView.separated(
        itemCount: _conversations.length,
        separatorBuilder: (_, _) => const Divider(height: 1),
        itemBuilder: (context, index) {
          final c = _conversations[index];
          final isPeerOnline = !c.isGroup &&
              c.peerProfile != null &&
              _onlineUserIds.contains(c.peerProfile!.id);
          final preview = c.lastMessagePreview != null
              ? (c.lastMessageIsMine
                  ? 'You: ${c.lastMessagePreview}'
                  : c.lastMessagePreview!)
              : c.isGroup
                  ? '${c.memberCount} members • Sender Keys'
                  : (c.peerProfile != null
                      ? '@${c.peerProfile!.username} • Tap to message'
                      : 'Encrypted conversation');
          final timestamp = c.lastMessageAt != null
              ? formatConversationTime(c.lastMessageAt!)
              : '';

          return ListTile(
            leading: c.isGroup
                ? GroupAvatar(
                    conversationRepository: widget.conversationRepository,
                    title: c.title,
                    avatarPath: c.avatarUrl,
                    radius: 24,
                  )
                : Stack(
                    children: [
                      ProfileAvatar(
                        profileRepository: widget.profileRepository,
                        displayName: c.title,
                        avatarPath: c.peerProfile?.avatarUrl,
                        radius: 24,
                      ),
                      if (isPeerOnline)
                        Positioned(
                          right: 0,
                          bottom: 0,
                          child: Container(
                            width: 12,
                            height: 12,
                            decoration: BoxDecoration(
                              color: Colors.green,
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: theme.colorScheme.surface,
                                width: 2,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
            title: Text(
              c.title,
              overflow: TextOverflow.ellipsis,
              style: c.unreadCount > 0
                  ? const TextStyle(fontWeight: FontWeight.w700)
                  : null,
            ),
            subtitle: Text(
              preview,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                if (timestamp.isNotEmpty)
                  Text(
                    timestamp,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: c.unreadCount > 0
                          ? theme.colorScheme.primary
                          : null,
                    ),
                  ),
                if (c.unreadCount > 0) ...[
                  const SizedBox(height: 4),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.primary,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Text(
                      '${c.unreadCount}',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.onPrimary,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ],
            ),
            onTap: () => _openConversation(c),
          );
        },
      ),
    );
  }
}
