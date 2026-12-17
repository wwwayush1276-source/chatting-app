import 'dart:async';
import 'dart:typed_data';

import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/errors/app_failure.dart';
import '../../auth/domain/user_profile.dart';
import '../../chat/data/message_repository.dart';
import '../../chat/presentation/chat_screen.dart';
import '../../presence/data/presence_repository.dart';
import '../../profile/data/profile_repository.dart';
import '../../profile/presentation/profile_avatar.dart';
import '../data/conversation_repository.dart';

class CreateGroupScreen extends StatefulWidget {
  const CreateGroupScreen({
    super.key,
    required this.conversationRepository,
    required this.profileRepository,
    required this.messageRepository,
    this.presenceRepository,
  });

  final ConversationRepository conversationRepository;
  final ProfileRepository profileRepository;
  final MessageRepository messageRepository;
  final PresenceRepository? presenceRepository;

  @override
  State<CreateGroupScreen> createState() => _CreateGroupScreenState();
}

class _CreateGroupScreenState extends State<CreateGroupScreen> {
  final _formKey = GlobalKey<FormState>();
  final _titleController = TextEditingController();
  final _searchController = TextEditingController();
  final _picker = ImagePicker();

  Uint8List? _photoBytes;
  String? _photoFilename;

  Timer? _searchDebounce;
  bool _searching = false;
  bool _creating = false;
  String? _errorMessage;
  List<UserProfile> _searchResults = const [];
  final Map<String, UserProfile> _selectedMembers = {};

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _titleController.dispose();
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _pickPhoto() async {
    try {
      final picked = await _picker.pickImage(
        source: ImageSource.gallery,
        maxWidth: 1024,
        maxHeight: 1024,
        imageQuality: 85,
      );
      if (picked == null) return;
      final bytes = await picked.readAsBytes();
      if (!mounted) return;
      setState(() {
        _photoBytes = bytes;
        _photoFilename = picked.name;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _errorMessage = 'Could not pick photo: $e');
    }
  }

  void _onSearchChanged(String value) {
    _searchDebounce?.cancel();
    final clean = ProfileRepository.normalizeUsername(value);
    if (clean.isEmpty) {
      setState(() {
        _searching = false;
        _searchResults = const [];
      });
      return;
    }

    setState(() => _searching = true);
    _searchDebounce = Timer(const Duration(milliseconds: 300), () async {
      try {
        final rows = await widget.profileRepository.searchByUsername(clean);
        final myUid = widget.profileRepository.currentUserId;
        if (!mounted) return;
        setState(() {
          _searching = false;
          _searchResults =
              rows.where((u) => u.id != myUid).toList(growable: false);
        });
      } on AppFailure catch (e) {
        if (!mounted) return;
        setState(() {
          _searching = false;
          _errorMessage = e.message;
        });
      }
    });
  }

  Future<void> _createGroup() async {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    if (_selectedMembers.isEmpty) {
      setState(() => _errorMessage = 'Add at least 1 other member.');
      return;
    }

    setState(() {
      _creating = true;
      _errorMessage = null;
    });

    try {
      final summary = await widget.conversationRepository.createGroup(
        title: _titleController.text,
        members: _selectedMembers.values.toList(growable: false),
        avatarBytes: _photoBytes,
        avatarFilename: _photoFilename,
      );
      if (!mounted) return;
      await Navigator.of(context).pushReplacement(
        MaterialPageRoute(
          builder: (_) => ChatScreen(
            conversation: summary,
            messageRepository: widget.messageRepository,
            profileRepository: widget.profileRepository,
            conversationRepository: widget.conversationRepository,
            presenceRepository: widget.presenceRepository,
          ),
        ),
      );
    } on AppFailure catch (e) {
      if (!mounted) return;
      setState(() => _errorMessage = e.message);
    } finally {
      if (mounted) setState(() => _creating = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('New Encrypted Group')),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: Form(
              key: _formKey,
              child: ListView(
                padding: const EdgeInsets.all(20),
                children: [
                  Center(
                    child: Column(
                      children: [
                        CircleAvatar(
                          radius: 40,
                          backgroundColor: theme.colorScheme.tertiaryContainer,
                          backgroundImage: _photoBytes != null
                              ? MemoryImage(_photoBytes!)
                              : null,
                          child: _photoBytes == null
                              ? Icon(
                                  Icons.group_outlined,
                                  size: 36,
                                  color: theme.colorScheme.onTertiaryContainer,
                                )
                              : null,
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 8,
                          children: [
                            OutlinedButton.icon(
                              onPressed: _creating ? null : _pickPhoto,
                              icon: const Icon(Icons.photo_camera_outlined),
                              label: const Text('Group Photo'),
                            ),
                            if (_photoBytes != null)
                              TextButton(
                                onPressed: _creating
                                    ? null
                                    : () => setState(() {
                                          _photoBytes = null;
                                          _photoFilename = null;
                                        }),
                                child: const Text('Remove'),
                              ),
                          ],
                        ),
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
                  TextFormField(
                    controller: _titleController,
                    enabled: !_creating,
                    decoration: const InputDecoration(
                      labelText: 'Group Name',
                      prefixIcon: Icon(Icons.group),
                      border: OutlineInputBorder(),
                    ),
                    validator: (v) {
                      final clean = (v ?? '').trim();
                      if (clean.isEmpty || clean.length > 80) {
                        return 'Enter a group name (1–80 chars)';
                      }
                      return null;
                    },
                  ),
                  const SizedBox(height: 16),
                  if (_selectedMembers.isNotEmpty) ...[
                    Text(
                      'Selected Members (${_selectedMembers.length})',
                      style: theme.textTheme.labelLarge,
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: _selectedMembers.values.map((u) {
                        return InputChip(
                          label: Text('@${u.username}'),
                          onDeleted: _creating
                              ? null
                              : () => setState(
                                    () => _selectedMembers.remove(u.id),
                                  ),
                        );
                      }).toList(growable: false),
                    ),
                    const SizedBox(height: 16),
                  ],
                  TextField(
                    controller: _searchController,
                    enabled: !_creating,
                    onChanged: _onSearchChanged,
                    decoration: const InputDecoration(
                      labelText: 'Add members by @username',
                      prefixIcon: Icon(Icons.person_add_outlined),
                      border: OutlineInputBorder(),
                    ),
                  ),
                  if (_searching) const LinearProgressIndicator(),
                  const SizedBox(height: 8),
                  ..._searchResults.map((user) {
                    final selected = _selectedMembers.containsKey(user.id);
                    return ListTile(
                      leading: ProfileAvatar(
                        profileRepository: widget.profileRepository,
                        displayName: user.displayName,
                        avatarPath: user.avatarUrl,
                        radius: 20,
                      ),
                      title: Text(user.displayName),
                      subtitle: Text('@${user.username}'),
                      trailing: Icon(
                        selected
                            ? Icons.check_circle
                            : Icons.add_circle_outline,
                        color: selected ? theme.colorScheme.primary : null,
                      ),
                      onTap: _creating
                          ? null
                          : () {
                              setState(() {
                                if (selected) {
                                  _selectedMembers.remove(user.id);
                                } else {
                                  _selectedMembers[user.id] = user;
                                }
                              });
                            },
                    );
                  }),
                  const SizedBox(height: 20),
                  FilledButton.icon(
                    onPressed: _creating ? null : _createGroup,
                    icon: const Icon(Icons.lock_outline),
                    label: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      child: _creating
                          ? const SizedBox(
                              height: 18,
                              width: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Text('Create Encrypted Group'),
                    ),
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
