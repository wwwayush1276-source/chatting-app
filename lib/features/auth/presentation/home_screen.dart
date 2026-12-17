import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/errors/app_failure.dart';
import '../../../core/supabase/supabase_client.dart';
import '../../../core/theme/theme_controller.dart';
import '../../chat/data/message_repository.dart';
import '../../chat/data/outbox_sync_service.dart';
import '../../conversations/data/conversation_repository.dart';
import '../../conversations/presentation/conversation_list_screen.dart';
import '../../crypto/data/device_key_service.dart';
import '../../crypto/data/key_verification_service.dart';
import '../../crypto/domain/device_key_status.dart';
import '../../devices/presentation/devices_screen.dart';
import '../../notifications/data/fcm_service.dart';
import '../../presence/data/presence_repository.dart';
import '../../profile/data/profile_repository.dart';
import '../../profile/presentation/edit_profile_screen.dart';
import '../../profile/presentation/profile_avatar.dart';
import '../../profile/presentation/user_search_screen.dart';
import '../../settings/data/safety_repository.dart';
import '../../settings/presentation/settings_privacy_screen.dart';
import '../data/auth_repository.dart';
import '../domain/user_profile.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({
    super.key,
    required this.authRepository,
    required this.session,
    this.profileRepository,
    this.deviceKeyService,
    this.themeController,
  });

  final AuthRepository authRepository;
  final Session session;
  final ProfileRepository? profileRepository;
  final DeviceKeyService? deviceKeyService;
  final ThemeController? themeController;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  late final ProfileRepository _profileRepository;
  late final DeviceKeyService _deviceKeyService;
  late final ConversationRepository _conversationRepository;
  late final MessageRepository _messageRepository;
  late final PresenceRepository _presenceRepository;
  late final OutboxSyncService _outboxSyncService;
  late final FcmService _fcmService;
  late final SafetyRepository _safetyRepository;
  StreamSubscription<PushWakeupEvent>? _pushSub;
  PushRegistrationStatus _pushStatus = PushRegistrationStatus.notConfigured;
  late Future<UserProfile?> _profileFuture;
  late Future<DeviceKeyStatus> _deviceKeysFuture;
  bool _signingOut = false;

  @override
  void initState() {
    super.initState();
    final client = SupabaseBootstrap.client;
    _profileRepository =
        widget.profileRepository ?? ProfileRepository(client);
    _deviceKeyService = widget.deviceKeyService ?? DeviceKeyService(client);
    _conversationRepository = ConversationRepository(client);
    _messageRepository = MessageRepository(
      client,
      deviceKeyService: _deviceKeyService,
      keyVerificationService: KeyVerificationService(client),
    )..refreshPrivacyFlags();
    _presenceRepository = PresenceRepository(client)..start();
    _outboxSyncService = OutboxSyncService(
      messageRepository: _messageRepository,
    )..start();
    _fcmService = FcmService(
      client,
      messageRepository: _messageRepository,
    );
    _safetyRepository = SafetyRepository(client);
    _pushSub = _fcmService.wakeupStream.listen((event) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            event.decryptedPreview != null && event.decryptedPreview!.isNotEmpty
                ? 'Encrypted message: ${event.decryptedPreview}'
                : 'New encrypted message received',
          ),
        ),
      );
    });
    _profileFuture = widget.authRepository.fetchOwnProfile();
    _deviceKeysFuture = _initKeysAndPush();
  }

  Future<DeviceKeyStatus> _initKeysAndPush() async {
    final status = await _deviceKeyService.ensureDeviceKeysRegistered();
    final pushStatus = await _fcmService.initializeForDevice(status.deviceUuid);
    if (mounted) {
      setState(() => _pushStatus = pushStatus);
    }
    return status;
  }

  @override
  void dispose() {
    _pushSub?.cancel();
    _fcmService.dispose();
    _outboxSyncService.stop();
    _outboxSyncService.dispose();
    _presenceRepository.stop();
    _presenceRepository.dispose();
    super.dispose();
  }

  void _reloadAll() {
    setState(() {
      _profileFuture = widget.authRepository.fetchOwnProfile();
      _deviceKeysFuture = _initKeysAndPush();
    });
    _outboxSyncService.flushQueue(force: true);
  }

  Future<void> _openEditProfile(UserProfile profile) async {
    final updated = await Navigator.of(context).push<UserProfile>(
      MaterialPageRoute(
        builder: (_) => EditProfileScreen(
          profileRepository: _profileRepository,
          initialProfile: profile,
        ),
      ),
    );
    if (!mounted) return;
    if (updated != null) {
      setState(() {
        _profileFuture = Future.value(updated);
      });
    } else {
      _reloadAll();
    }
  }

  void _openUserSearch() {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => UserSearchScreen(
          profileRepository: _profileRepository,
          conversationRepository: _conversationRepository,
          messageRepository: _messageRepository,
          presenceRepository: _presenceRepository,
        ),
      ),
    );
  }

  void _openChats() {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ConversationListScreen(
          conversationRepository: _conversationRepository,
          messageRepository: _messageRepository,
          profileRepository: _profileRepository,
          presenceRepository: _presenceRepository,
          outboxSyncService: _outboxSyncService,
        ),
      ),
    );
  }

  void _openDevices(String? currentDeviceUuid) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => DevicesScreen(
          deviceKeyService: _deviceKeyService,
          currentDeviceUuid: currentDeviceUuid,
        ),
      ),
    );
  }

  void _openSettingsPrivacy() {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => SettingsPrivacyScreen(
          safetyRepository: _safetyRepository,
          themeController: widget.themeController,
          presenceRepository: _presenceRepository,
          messageRepository: _messageRepository,
        ),
      ),
    );
  }

  Future<void> _signOut() async {
    setState(() => _signingOut = true);
    try {
      await _outboxSyncService.stop();
      await _presenceRepository.stop();
      await widget.authRepository.signOut();
    } on AppFailure catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.message)),
      );
      setState(() => _signingOut = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final user = widget.session.user;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Secure Chat'),
        actions: [
          IconButton(
            tooltip: 'Search users',
            onPressed: _openUserSearch,
            icon: const Icon(Icons.person_search_outlined),
          ),
          IconButton(
            tooltip: 'Settings & Privacy',
            onPressed: _openSettingsPrivacy,
            icon: const Icon(Icons.settings_outlined),
          ),
          IconButton(
            tooltip: 'Refresh',
            onPressed: _reloadAll,
            icon: const Icon(Icons.refresh),
          ),
          TextButton.icon(
            onPressed: _signingOut ? null : _signOut,
            icon: const Icon(Icons.logout),
            label: const Text('Log Out'),
          ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: FutureBuilder<UserProfile?>(
                        future: _profileFuture,
                        builder: (context, snapshot) {
                          if (snapshot.connectionState ==
                              ConnectionState.waiting) {
                            return const Center(
                              child: Padding(
                                padding: EdgeInsets.all(24),
                                child: CircularProgressIndicator(),
                              ),
                            );
                          }

                          if (snapshot.hasError) {
                            return Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Connected to Supabase Auth, but profile load failed:',
                                  style: theme.textTheme.titleMedium,
                                ),
                                const SizedBox(height: 8),
                                Text(
                                  '${snapshot.error}',
                                  style:
                                      TextStyle(color: theme.colorScheme.error),
                                ),
                                const SizedBox(height: 16),
                                OutlinedButton(
                                  onPressed: _reloadAll,
                                  child: const Text('Retry'),
                                ),
                              ],
                            );
                          }

                          final profile = snapshot.data;
                          return Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  ProfileAvatar(
                                    profileRepository: _profileRepository,
                                    displayName: profile?.displayName ??
                                        user.email ??
                                        'User',
                                    avatarPath: profile?.avatarUrl,
                                    radius: 32,
                                  ),
                                  const SizedBox(width: 16),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          profile?.displayName ?? '—',
                                          style: theme.textTheme.titleLarge,
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          profile != null
                                              ? '@${profile.username}'
                                              : '—',
                                          style: theme.textTheme.bodyMedium
                                              ?.copyWith(
                                            color: theme.colorScheme.primary,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                              if (profile != null &&
                                  profile.bio.isNotEmpty) ...[
                                const SizedBox(height: 14),
                                Text(
                                  profile.bio,
                                  style: theme.textTheme.bodyMedium,
                                ),
                              ],
                              const SizedBox(height: 16),
                              const Divider(),
                              const SizedBox(height: 12),
                              _InfoRow(
                                label: 'Email',
                                value: user.email ?? '—',
                              ),
                              _InfoRow(
                                label: 'Email Verified',
                                value:
                                    user.emailConfirmedAt != null ? 'Yes' : 'No',
                              ),
                              _InfoRow(
                                label: 'User ID',
                                value: user.id,
                              ),
                              const SizedBox(height: 20),
                              Wrap(
                                spacing: 12,
                                runSpacing: 8,
                                children: [
                                  FilledButton.icon(
                                    onPressed: _openChats,
                                    icon: const Icon(Icons.chat_outlined),
                                    label: const Text('Open Chats'),
                                  ),
                                  if (profile != null)
                                    OutlinedButton.icon(
                                      onPressed: () =>
                                          _openEditProfile(profile),
                                      icon: const Icon(Icons.edit_outlined),
                                      label: const Text('Edit Profile'),
                                    ),
                                  OutlinedButton.icon(
                                    onPressed: _openUserSearch,
                                    icon: const Icon(Icons.search),
                                    label: const Text('Search Users'),
                                  ),
                                  OutlinedButton.icon(
                                    onPressed: _openSettingsPrivacy,
                                    icon: const Icon(Icons.privacy_tip_outlined),
                                    label: const Text('Settings & Privacy'),
                                  ),
                                ],
                              ),
                            ],
                          );
                        },
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: FutureBuilder<DeviceKeyStatus>(
                        future: _deviceKeysFuture,
                        builder: (context, snapshot) {
                          if (snapshot.connectionState ==
                              ConnectionState.waiting) {
                            return const Row(
                              children: [
                                SizedBox(
                                  width: 20,
                                  height: 20,
                                  child:
                                      CircularProgressIndicator(strokeWidth: 2),
                                ),
                                SizedBox(width: 12),
                                Expanded(
                                  child: Text(
                                    'Generating & verifying Signal Protocol keys on device...',
                                  ),
                                ),
                              ],
                            );
                          }

                          if (snapshot.hasError) {
                            return Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Signal Device Key Setup Failed',
                                  style: theme.textTheme.titleMedium?.copyWith(
                                    color: theme.colorScheme.error,
                                  ),
                                ),
                                const SizedBox(height: 8),
                                Text('${snapshot.error}'),
                                const SizedBox(height: 12),
                                OutlinedButton(
                                  onPressed: _reloadAll,
                                  child: const Text('Retry Key Setup'),
                                ),
                              ],
                            );
                          }

                          final status = snapshot.data!;
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  const Icon(
                                    Icons.enhanced_encryption_outlined,
                                    color: Colors.green,
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      status.newlyGenerated
                                          ? 'Signal Keys Generated & Registered'
                                          : 'Signal Device Keys Active',
                                      style: theme.textTheme.titleMedium,
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 12),
                              _InfoRow(
                                label: 'Device',
                                value:
                                    '${status.deviceName} (${status.platform})',
                              ),
                              _InfoRow(
                                label: 'Signal ID',
                                value:
                                    '${status.signalDeviceId} (Reg #${status.registrationId})',
                              ),
                              _InfoRow(
                                label: 'PreKeys Uploaded',
                                value:
                                    '${status.unconsumedPreKeyCount} unconsumed public prekeys',
                              ),
                              _InfoRow(
                                label: 'Public Key',
                                value: status.identityFingerprint,
                              ),
                              _InfoRow(
                                label: 'Push Wake-up',
                                value: switch (_pushStatus) {
                                  PushRegistrationStatus.active =>
                                    'Active (zero-plaintext FCM)',
                                  PushRegistrationStatus.permissionDenied =>
                                    'Notification permission denied',
                                  PushRegistrationStatus.notConfigured =>
                                    'Optional Firebase config not set in .env',
                                  PushRegistrationStatus.unavailable =>
                                    'Unavailable on this context',
                                },
                              ),
                              const SizedBox(height: 12),
                              Text(
                                'Private identity, signed prekey, and one-time prekeys remain in device secure storage only.',
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                              const SizedBox(height: 12),
                              OutlinedButton.icon(
                                onPressed: () =>
                                    _openDevices(status.deviceUuid),
                                icon: const Icon(Icons.devices_outlined),
                                label: const Text('Manage Devices'),
                              ),
                              if (kIsWeb || status.isWeb) ...[
                                const SizedBox(height: 16),
                                const WebStorageLimitsCard(),
                              ],
                            ],
                          );
                        },
                      ),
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

class _InfoRow extends StatelessWidget {
  const _InfoRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 130,
            child: Text(
              label,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
          Expanded(
            child: SelectableText(
              value,
              style: const TextStyle(fontSize: 13),
            ),
          ),
        ],
      ),
    );
  }
}
