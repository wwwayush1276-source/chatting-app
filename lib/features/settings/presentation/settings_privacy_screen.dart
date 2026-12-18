import 'package:material_ui/material_ui.dart';

import '../../../core/errors/app_failure.dart';
import '../../../core/theme/theme_controller.dart';
import '../../auth/domain/user_profile.dart';
import '../../chat/data/message_repository.dart';
import '../../presence/data/presence_repository.dart';
import '../data/safety_repository.dart';

class SettingsPrivacyScreen extends StatefulWidget {
  const SettingsPrivacyScreen({
    super.key,
    required this.safetyRepository,
    this.themeController,
    this.presenceRepository,
    this.messageRepository,
  });

  final SafetyRepository safetyRepository;
  final ThemeController? themeController;
  final PresenceRepository? presenceRepository;
  final MessageRepository? messageRepository;

  @override
  State<SettingsPrivacyScreen> createState() => _SettingsPrivacyScreenState();
}

class _SettingsPrivacyScreenState extends State<SettingsPrivacyScreen> {
  PrivacySettings _privacy = const PrivacySettings();
  List<UserProfile> _blockedUsers = const [];
  bool _loading = true;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final privacy = await widget.safetyRepository.fetchPrivacySettings();
      final blocked = await widget.safetyRepository.listBlockedUsers();
      if (!mounted) return;
      setState(() {
        _privacy = privacy;
        _blockedUsers = blocked;
        _loading = false;
      });
    } on AppFailure catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.message;
      });
    }
  }

  Future<void> _updatePrivacy(PrivacySettings next) async {
    final prev = _privacy;
    setState(() {
      _privacy = next;
      _saving = true;
      _error = null;
    });
    try {
      final saved = await widget.safetyRepository.updatePrivacySettings(next);
      await widget.presenceRepository
          ?.setShowOnlineStatus(saved.showOnlineStatus);
      await widget.presenceRepository?.setShowLastSeen(saved.showLastSeen);
      widget.messageRepository?.setPrivacyFlags(
        sendReadReceipts: saved.sendReadReceipts,
        showTypingIndicators: saved.showTypingIndicators,
      );
      if (!mounted) return;
      setState(() {
        _privacy = saved;
        _saving = false;
      });
    } on AppFailure catch (e) {
      if (!mounted) return;
      setState(() {
        _privacy = prev;
        _saving = false;
        _error = e.message;
      });
    }
  }

  Future<void> _unblock(UserProfile user) async {
    setState(() => _saving = true);
    try {
      await widget.safetyRepository.unblockUser(user.id);
      if (!mounted) return;
      setState(() {
        _blockedUsers = _blockedUsers.where((u) => u.id != user.id).toList();
        _saving = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Unblocked @${user.username}.')),
      );
    } on AppFailure catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = e.message;
      });
    }
  }

  Future<void> _confirmDeleteAccount() async {
    final controller = TextEditingController();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete Account Permanently?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'This permanently deletes your Supabase account, profile, registered device keys, and erases all private Signal keys and cached messages on this device.',
            ),
            const SizedBox(height: 12),
            TextField(
              controller: controller,
              decoration: const InputDecoration(
                labelText: 'Type DELETE to confirm',
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(ctx).colorScheme.error,
              foregroundColor: Theme.of(ctx).colorScheme.onError,
            ),
            onPressed: () =>
                Navigator.of(ctx).pop(controller.text.trim() == 'DELETE'),
            child: const Text('Delete Forever'),
          ),
        ],
      ),
    );
    controller.dispose();

    if (confirmed != true || !mounted) return;
    setState(() {
      _saving = true;
      _error = null;
    });

    try {
      await widget.safetyRepository.deleteAccount();
      if (!mounted) return;
      Navigator.of(context).popUntil((route) => route.isFirst);
    } on AppFailure catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = e.message;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final themeController = widget.themeController;

    return Scaffold(
      appBar: AppBar(title: const Text('Settings & Privacy')),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 600),
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : ListView(
                    padding: const EdgeInsets.all(20),
                    children: [
                      if (_error != null) ...[
                        Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: theme.colorScheme.errorContainer,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            _error!,
                            style: TextStyle(
                              color: theme.colorScheme.onErrorContainer,
                            ),
                          ),
                        ),
                        const SizedBox(height: 16),
                      ],
                      if (themeController != null) ...[
                        Text('Appearance', style: theme.textTheme.titleMedium),
                        const SizedBox(height: 8),
                        Card(
                          child: Padding(
                            padding: const EdgeInsets.all(16),
                            child: ListenableBuilder(
                              listenable: themeController,
                              builder: (_, _) => Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  const Text('Theme Mode'),
                                  const SizedBox(height: 10),
                                  SegmentedButton<ThemeMode>(
                                    segments: const [
                                      ButtonSegment(
                                        value: ThemeMode.system,
                                        icon: Icon(Icons.brightness_auto),
                                        label: Text('System'),
                                      ),
                                      ButtonSegment(
                                        value: ThemeMode.light,
                                        icon: Icon(Icons.light_mode),
                                        label: Text('Light'),
                                      ),
                                      ButtonSegment(
                                        value: ThemeMode.dark,
                                        icon: Icon(Icons.dark_mode),
                                        label: Text('Dark'),
                                      ),
                                    ],
                                    selected: {themeController.themeMode},
                                    onSelectionChanged: (sel) =>
                                        themeController.setThemeMode(sel.first),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 20),
                      ],
                      Text('Privacy Controls', style: theme.textTheme.titleMedium),
                      const SizedBox(height: 8),
                      Card(
                        child: Column(
                          children: [
                            SwitchListTile(
                              title: const Text('Show Online Status'),
                              subtitle: const Text(
                                'Allow others to see when you are actively online',
                              ),
                              value: _privacy.showOnlineStatus,
                              onChanged: _saving
                                  ? null
                                  : (v) => _updatePrivacy(
                                        _privacy.copyWith(showOnlineStatus: v),
                                      ),
                            ),
                            const Divider(height: 1),
                            SwitchListTile(
                              title: const Text('Show Last Seen'),
                              subtitle: const Text(
                                'Allow others to see your last seen timestamp',
                              ),
                              value: _privacy.showLastSeen,
                              onChanged: _saving
                                  ? null
                                  : (v) => _updatePrivacy(
                                        _privacy.copyWith(showLastSeen: v),
                                      ),
                            ),
                            const Divider(height: 1),
                            SwitchListTile(
                              title: const Text('Send Read Receipts'),
                              subtitle: const Text(
                                'Turn off to hide blue read ticks (✓✓)',
                              ),
                              value: _privacy.sendReadReceipts,
                              onChanged: _saving
                                  ? null
                                  : (v) => _updatePrivacy(
                                        _privacy.copyWith(sendReadReceipts: v),
                                      ),
                            ),
                            const Divider(height: 1),
                            SwitchListTile(
                              title: const Text('Show Typing Indicators'),
                              subtitle: const Text(
                                'Broadcast ephemeral typing indicator while composing',
                              ),
                              value: _privacy.showTypingIndicators,
                              onChanged: _saving
                                  ? null
                                  : (v) => _updatePrivacy(
                                        _privacy.copyWith(
                                          showTypingIndicators: v,
                                        ),
                                      ),
                            ),
                            const Divider(height: 1),
                            SwitchListTile(
                              title: const Text('Allow Incoming Calls'),
                              subtitle: const Text(
                                'Receive end-to-end encrypted audio and video calls',
                              ),
                              value: _privacy.allowIncomingCalls,
                              onChanged: _saving
                                  ? null
                                  : (v) => _updatePrivacy(
                                        _privacy.copyWith(
                                          allowIncomingCalls: v,
                                        ),
                                      ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 20),
                      Text(
                        'Blocked Users (${_blockedUsers.length})',
                        style: theme.textTheme.titleMedium,
                      ),
                      const SizedBox(height: 8),
                      Card(
                        child: _blockedUsers.isEmpty
                            ? const ListTile(
                                title: Text('No blocked users'),
                              )
                            : Column(
                                children: _blockedUsers
                                    .map(
                                      (u) => ListTile(
                                        title: Text(u.displayName),
                                        subtitle: Text('@${u.username}'),
                                        trailing: TextButton(
                                          onPressed:
                                              _saving ? null : () => _unblock(u),
                                          child: const Text('Unblock'),
                                        ),
                                      ),
                                    )
                                    .toList(growable: false),
                              ),
                      ),
                      const SizedBox(height: 24),
                      Text(
                        'Danger Zone',
                        style: theme.textTheme.titleMedium?.copyWith(
                          color: theme.colorScheme.error,
                        ),
                      ),
                      const SizedBox(height: 8),
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: theme.colorScheme.error,
                        ),
                        onPressed: _saving ? null : _confirmDeleteAccount,
                        icon: const Icon(Icons.delete_forever_outlined),
                        label: const Text('Delete Account'),
                      ),
                    ],
                  ),
          ),
        ),
      ),
    );
  }
}
