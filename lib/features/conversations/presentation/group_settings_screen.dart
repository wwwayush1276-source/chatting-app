import 'dart:async';

import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/errors/app_failure.dart';
import '../../auth/domain/user_profile.dart';
import '../../profile/data/profile_repository.dart';
import '../../profile/presentation/profile_avatar.dart';
import '../data/conversation_repository.dart';
import '../domain/conversation_summary.dart';
import '../domain/group_member.dart';
import 'group_avatar.dart';

class GroupSettingsResult {
  const GroupSettingsResult({
    this.leftGroup = false,
    this.updatedSummary,
  });

  final bool leftGroup;
  final ConversationSummary? updatedSummary;
}

class GroupSettingsScreen extends StatefulWidget {
  const GroupSettingsScreen({
    super.key,
    required this.conversation,
    required this.conversationRepository,
    required this.profileRepository,
  });

  final ConversationSummary conversation;
  final ConversationRepository conversationRepository;
  final ProfileRepository profileRepository;

  @override
  State<GroupSettingsScreen> createState() => _GroupSettingsScreenState();
}

class _GroupSettingsScreenState extends State<GroupSettingsScreen> {
  final _titleController = TextEditingController();
  final _searchController = TextEditingController();
  final _picker = ImagePicker();

  late ConversationSummary _summary;
  List<GroupMember> _members = const [];
  bool _loading = true;
  bool _busy = false;
  String? _errorMessage;

  Timer? _searchDebounce;
  List<UserProfile> _candidateResults = const [];

  @override
  void initState() {
    super.initState();
    _summary = widget.conversation;
    _titleController.text = _summary.title;
    _reload();
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _titleController.dispose();
    _searchController.dispose();
    super.dispose();
  }

  bool get _isMeAdmin {
    final uid = widget.conversationRepository.currentUserId;
    return _members.any((m) => m.userId == uid && m.isAdmin) ||
        _summary.isMyRoleAdmin;
  }

  Future<void> _reload() async {
    setState(() {
      _loading = true;
      _errorMessage = null;
    });
    try {
      final summary = await widget.conversationRepository
          .fetchConversationSummary(_summary.conversationId);
      final members = await widget.conversationRepository
          .listGroupMembers(_summary.conversationId);
      if (!mounted) return;
      setState(() {
        _summary = summary;
        _titleController.text = summary.title;
        _members = members;
        _loading = false;
      });
    } on AppFailure catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _errorMessage = e.message;
      });
    }
  }

  Future<void> _saveTitle() async {
    setState(() {
      _busy = true;
      _errorMessage = null;
    });
    try {
      await widget.conversationRepository.updateGroupTitle(
        conversationId: _summary.conversationId,
        title: _titleController.text,
      );
      await _reload();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Group name updated.')),
      );
    } on AppFailure catch (e) {
      if (!mounted) return;
      setState(() => _errorMessage = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _changePhoto() async {
    try {
      final picked = await _picker.pickImage(
        source: ImageSource.gallery,
        maxWidth: 1024,
        maxHeight: 1024,
        imageQuality: 85,
      );
      if (picked == null) return;
      setState(() {
        _busy = true;
        _errorMessage = null;
      });
      final bytes = await picked.readAsBytes();
      await widget.conversationRepository.uploadGroupAvatar(
        conversationId: _summary.conversationId,
        bytes: bytes,
        filename: picked.name,
        previousAvatarPath: _summary.avatarUrl,
      );
      await _reload();
    } on AppFailure catch (e) {
      if (!mounted) return;
      setState(() => _errorMessage = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _onSearchUsers(String value) {
    _searchDebounce?.cancel();
    final clean = ProfileRepository.normalizeUsername(value);
    if (clean.isEmpty) {
      setState(() => _candidateResults = const []);
      return;
    }
    _searchDebounce = Timer(const Duration(milliseconds: 300), () async {
      try {
        final found = await widget.profileRepository.searchByUsername(clean);
        final memberIds = _members.map((m) => m.userId).toSet();
        if (!mounted) return;
        setState(() {
          _candidateResults =
              found.where((u) => !memberIds.contains(u.id)).toList();
        });
      } catch (_) {}
    });
  }

  Future<void> _addMember(UserProfile user) async {
    setState(() {
      _busy = true;
      _errorMessage = null;
    });
    try {
      await widget.conversationRepository.addGroupMember(
        conversationId: _summary.conversationId,
        userId: user.id,
      );
      _searchController.clear();
      setState(() => _candidateResults = const []);
      await _reload();
    } on AppFailure catch (e) {
      if (!mounted) return;
      setState(() => _errorMessage = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _toggleRole(GroupMember member) async {
    setState(() {
      _busy = true;
      _errorMessage = null;
    });
    try {
      await widget.conversationRepository.setMemberRole(
        conversationId: _summary.conversationId,
        userId: member.userId,
        role: member.isAdmin ? 'member' : 'admin',
      );
      await _reload();
    } on AppFailure catch (e) {
      if (!mounted) return;
      setState(() => _errorMessage = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _removeMember(GroupMember member) async {
    setState(() {
      _busy = true;
      _errorMessage = null;
    });
    try {
      await widget.conversationRepository.removeGroupMember(
        conversationId: _summary.conversationId,
        userId: member.userId,
      );
      await _reload();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Removed @${member.profile.username}. Sender Key rotated to Epoch #${_summary.senderKeyEpoch}.',
          ),
        ),
      );
    } on AppFailure catch (e) {
      if (!mounted) return;
      setState(() => _errorMessage = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _leaveGroup() async {
    setState(() {
      _busy = true;
      _errorMessage = null;
    });
    try {
      await widget.conversationRepository.leaveGroup(_summary.conversationId);
      if (!mounted) return;
      Navigator.of(context).pop(const GroupSettingsResult(leftGroup: true));
    } on AppFailure catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _errorMessage = e.message;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final myUid = widget.conversationRepository.currentUserId;
    final isAdmin = _isMeAdmin;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          Navigator.of(context).pop(GroupSettingsResult(updatedSummary: _summary));
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Group Settings'),
          leading: IconButton(
            icon: const Icon(Icons.arrow_back),
            onPressed: () => Navigator.of(context)
                .pop(GroupSettingsResult(updatedSummary: _summary)),
          ),
        ),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 600),
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : ListView(
                      padding: const EdgeInsets.all(20),
                      children: [
                        Center(
                          child: Column(
                            children: [
                              GroupAvatar(
                                conversationRepository:
                                    widget.conversationRepository,
                                title: _summary.title,
                                avatarPath: _summary.avatarUrl,
                                radius: 44,
                              ),
                              if (isAdmin) ...[
                                const SizedBox(height: 8),
                                OutlinedButton.icon(
                                  onPressed: _busy ? null : _changePhoto,
                                  icon: const Icon(Icons.photo_camera_outlined),
                                  label: const Text('Change Group Photo'),
                                ),
                              ],
                            ],
                          ),
                        ),
                        const SizedBox(height: 16),
                        if (_errorMessage != null) ...[
                          Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: theme.colorScheme.errorContainer,
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              _errorMessage!,
                              style: TextStyle(
                                color: theme.colorScheme.onErrorContainer,
                              ),
                            ),
                          ),
                          const SizedBox(height: 12),
                        ],
                        if (isAdmin)
                          Row(
                            children: [
                              Expanded(
                                child: TextField(
                                  controller: _titleController,
                                  enabled: !_busy,
                                  decoration: const InputDecoration(
                                    labelText: 'Group Name',
                                    border: OutlineInputBorder(),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              FilledButton(
                                onPressed: _busy ? null : _saveTitle,
                                child: const Text('Save'),
                              ),
                            ],
                          )
                        else
                          Text(
                            _summary.title,
                            style: theme.textTheme.headlineSmall,
                            textAlign: TextAlign.center,
                          ),
                        const SizedBox(height: 12),
                        Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: theme.colorScheme.surfaceContainerHighest,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Row(
                            children: [
                              const Icon(Icons.vpn_key_outlined, size: 18),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  'Sender Key Epoch #${_summary.senderKeyEpoch} • Automatically rotates whenever a member leaves or is removed.',
                                  style: theme.textTheme.bodySmall,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 20),
                        if (isAdmin) ...[
                          TextField(
                            controller: _searchController,
                            enabled: !_busy,
                            onChanged: _onSearchUsers,
                            decoration: const InputDecoration(
                              labelText: 'Add member by @username',
                              prefixIcon: Icon(Icons.person_add_outlined),
                              border: OutlineInputBorder(),
                            ),
                          ),
                          ..._candidateResults.map(
                            (u) => ListTile(
                              leading: ProfileAvatar(
                                profileRepository: widget.profileRepository,
                                displayName: u.displayName,
                                avatarPath: u.avatarUrl,
                                radius: 18,
                              ),
                              title: Text(u.displayName),
                              subtitle: Text('@${u.username}'),
                              trailing: FilledButton.tonal(
                                onPressed: _busy ? null : () => _addMember(u),
                                child: const Text('Add'),
                              ),
                            ),
                          ),
                          const SizedBox(height: 16),
                        ],
                        Text(
                          'Members (${_members.length})',
                          style: theme.textTheme.titleMedium,
                        ),
                        const SizedBox(height: 8),
                        ..._members.map((m) {
                          final isSelf = m.userId == myUid;
                          return Card(
                            child: ListTile(
                              leading: ProfileAvatar(
                                profileRepository: widget.profileRepository,
                                displayName: m.profile.displayName,
                                avatarPath: m.profile.avatarUrl,
                                radius: 20,
                              ),
                              title: Row(
                                children: [
                                  Flexible(
                                    child: Text(
                                      isSelf
                                          ? '${m.profile.displayName} (You)'
                                          : m.profile.displayName,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                  if (m.isAdmin) ...[
                                    const SizedBox(width: 8),
                                    Chip(
                                      label: const Text('Admin'),
                                      visualDensity: VisualDensity.compact,
                                    ),
                                  ],
                                ],
                              ),
                              subtitle: Text('@${m.profile.username}'),
                              trailing: (isAdmin && !isSelf)
                                  ? PopupMenuButton<String>(
                                      onSelected: (action) {
                                        if (action == 'role') {
                                          _toggleRole(m);
                                        } else if (action == 'remove') {
                                          _removeMember(m);
                                        }
                                      },
                                      itemBuilder: (_) => [
                                        PopupMenuItem(
                                          value: 'role',
                                          child: Text(
                                            m.isAdmin
                                                ? 'Demote to Member'
                                                : 'Make Admin',
                                          ),
                                        ),
                                        const PopupMenuItem(
                                          value: 'remove',
                                          child: Text('Remove & Rotate Keys'),
                                        ),
                                      ],
                                    )
                                  : null,
                            ),
                          );
                        }),
                        const SizedBox(height: 20),
                        OutlinedButton.icon(
                          onPressed: _busy ? null : _leaveGroup,
                          style: OutlinedButton.styleFrom(
                            foregroundColor: theme.colorScheme.error,
                          ),
                          icon: const Icon(Icons.exit_to_app),
                          label: const Text('Leave Group (Rotates Sender Keys)'),
                        ),
                      ],
                    ),
            ),
          ),
        ),
      ),
    );
  }
}
