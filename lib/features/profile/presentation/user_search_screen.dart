import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../../core/errors/app_failure.dart';
import '../../auth/domain/user_profile.dart';
import '../../chat/data/message_repository.dart';
import '../../chat/presentation/chat_screen.dart';
import '../../conversations/data/conversation_repository.dart';
import '../../presence/data/presence_repository.dart';
import '../data/profile_repository.dart';
import 'profile_avatar.dart';

class UserSearchScreen extends StatefulWidget {
  const UserSearchScreen({
    super.key,
    required this.profileRepository,
    this.conversationRepository,
    this.messageRepository,
    this.presenceRepository,
  });

  final ProfileRepository profileRepository;
  final ConversationRepository? conversationRepository;
  final MessageRepository? messageRepository;
  final PresenceRepository? presenceRepository;

  @override
  State<UserSearchScreen> createState() => _UserSearchScreenState();
}

class _UserSearchScreenState extends State<UserSearchScreen> {
  final _searchController = TextEditingController();

  Timer? _debounce;
  bool _loading = false;
  bool _openingChat = false;
  String? _errorMessage;
  String _lastQuery = '';
  List<UserProfile> _results = const [];

  @override
  void dispose() {
    _debounce?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  void _onQueryChanged(String value) {
    _debounce?.cancel();
    final normalized = ProfileRepository.normalizeUsername(value);

    if (normalized.isEmpty) {
      setState(() {
        _loading = false;
        _errorMessage = null;
        _lastQuery = '';
        _results = const [];
      });
      return;
    }

    setState(() {
      _loading = true;
      _errorMessage = null;
      _lastQuery = normalized;
    });

    _debounce = Timer(const Duration(milliseconds: 300), () async {
      await _runSearch(normalized);
    });
  }

  Future<void> _runSearch(String query) async {
    try {
      final matches = await widget.profileRepository.searchByUsername(query);
      if (!mounted) return;
      if (ProfileRepository.normalizeUsername(_searchController.text) != query) {
        return;
      }
      setState(() {
        _loading = false;
        _results = matches;
      });
    } on AppFailure catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _errorMessage = e.message;
      });
    }
  }

  Future<void> _startChatWith(UserProfile peer) async {
    final convRepo = widget.conversationRepository;
    final msgRepo = widget.messageRepository;
    if (convRepo == null || msgRepo == null) return;

    setState(() => _openingChat = true);
    try {
      final summary = await convRepo.getOrCreateDirectConversation(peer);
      if (!mounted) return;
      Navigator.of(context).pop(); // close bottom sheet
      await Navigator.of(context).pushReplacement(
        MaterialPageRoute(
          builder: (_) => ChatScreen(
            conversation: summary,
            messageRepository: msgRepo,
            profileRepository: widget.profileRepository,
            presenceRepository: widget.presenceRepository,
          ),
        ),
      );
    } on AppFailure catch (e) {
      if (!mounted) return;
      Navigator.of(context).pop();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.message)),
      );
    } finally {
      if (mounted) {
        setState(() => _openingChat = false);
      }
    }
  }

  void _showUserProfileSheet(UserProfile user) {
    final theme = Theme.of(context);
    final isMe = user.id == widget.profileRepository.currentUserId;
    final canStartChat = !isMe &&
        widget.conversationRepository != null &&
        widget.messageRepository != null;

    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (context) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ProfileAvatar(
                  profileRepository: widget.profileRepository,
                  displayName: user.displayName,
                  avatarPath: user.avatarUrl,
                  radius: 40,
                ),
                const SizedBox(height: 12),
                Text(
                  user.displayName,
                  style: theme.textTheme.titleLarge,
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 4),
                Text(
                  isMe ? '@${user.username} (You)' : '@${user.username}',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.primary,
                  ),
                ),
                if (user.bio.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Text(
                    user.bio,
                    style: theme.textTheme.bodyMedium,
                    textAlign: TextAlign.center,
                  ),
                ],
                const SizedBox(height: 18),
                if (canStartChat)
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: _openingChat ? null : () => _startChatWith(user),
                      icon: const Icon(Icons.lock_outline),
                      label: const Text('Start Encrypted Chat'),
                    ),
                  )
                else if (isMe)
                  Text(
                    'This is your account.',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final currentUid = widget.profileRepository.currentUserId;

    return Scaffold(
      appBar: AppBar(title: const Text('Find Users')),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: TextField(
                    controller: _searchController,
                    autofocus: true,
                    onChanged: _onQueryChanged,
                    decoration: InputDecoration(
                      labelText: 'Search by username',
                      hintText: 'e.g. alice or @alice',
                      prefixIcon: const Icon(Icons.search),
                      border: const OutlineInputBorder(),
                      suffixIcon: _searchController.text.isNotEmpty
                          ? IconButton(
                              icon: const Icon(Icons.clear),
                              onPressed: () {
                                _searchController.clear();
                                _onQueryChanged('');
                              },
                            )
                          : null,
                    ),
                  ),
                ),
                if (_loading) const LinearProgressIndicator(),
                if (_errorMessage != null)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Text(
                      _errorMessage!,
                      style: TextStyle(color: theme.colorScheme.error),
                    ),
                  ),
                Expanded(
                  child: _buildBody(theme, currentUid),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildBody(ThemeData theme, String? currentUid) {
    if (_lastQuery.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            'Type a username to search registered users.',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
            textAlign: TextAlign.center,
          ),
        ),
      );
    }

    if (!_loading && _results.isEmpty && _errorMessage == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            'No users found matching "@$_lastQuery".',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
            textAlign: TextAlign.center,
          ),
        ),
      );
    }

    return ListView.separated(
      itemCount: _results.length,
      separatorBuilder: (_, _) => const Divider(height: 1),
      itemBuilder: (context, index) {
        final user = _results[index];
        final isMe = user.id == currentUid;
        return ListTile(
          leading: ProfileAvatar(
            profileRepository: widget.profileRepository,
            displayName: user.displayName,
            avatarPath: user.avatarUrl,
            radius: 22,
          ),
          title: Row(
            children: [
              Flexible(
                child: Text(
                  user.displayName,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (isMe) ...[
                const SizedBox(width: 8),
                Text(
                  '(You)',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.primary,
                  ),
                ),
              ],
            ],
          ),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('@${user.username}'),
              if (user.bio.isNotEmpty)
                Text(
                  user.bio,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
            ],
          ),
          onTap: () => _showUserProfileSheet(user),
        );
      },
    );
  }
}
