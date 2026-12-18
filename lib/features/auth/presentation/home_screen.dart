import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/errors/app_failure.dart';
import '../../../core/supabase/supabase_client.dart';
import '../../../core/theme/theme_controller.dart';
import '../../calls/data/call_signaling_repository.dart';
import '../../calls/data/callkit_bridge.dart';
import '../../calls/data/turn_service.dart';
import '../../calls/data/webrtc_call_controller.dart';
import '../../calls/domain/call_record.dart';
import '../../calls/presentation/active_call_screen.dart';
import '../../calls/presentation/call_history_screen.dart';
import '../../calls/presentation/incoming_call_screen.dart';
import '../../chat/data/message_repository.dart';
import '../../chat/data/outbox_sync_service.dart';
import '../../chat/presentation/chat_screen.dart';
import '../../conversations/data/conversation_repository.dart';
import '../../conversations/domain/conversation_summary.dart';
import '../../conversations/presentation/conversation_list_screen.dart';
import '../../conversations/presentation/create_group_screen.dart';
import '../../crypto/data/device_key_service.dart';
import '../../crypto/data/key_verification_service.dart';
import '../../crypto/domain/device_key_status.dart';
import '../../dashboard/presentation/dashboard_widgets.dart';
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

enum _HomeMenuAction { refresh, settings, logout }

enum _RecentFilter { all, unread, groups }

/// The signed-in landing screen: a dashboard with live chat statistics,
/// quick actions, recent conversations and the device's encryption status.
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
  static const int _recentChatLimit = 5;

  late final ProfileRepository _profileRepository;
  late final DeviceKeyService _deviceKeyService;
  late final ConversationRepository _conversationRepository;
  late final MessageRepository _messageRepository;
  late final PresenceRepository _presenceRepository;
  late final OutboxSyncService _outboxSyncService;
  late final FcmService _fcmService;
  late final SafetyRepository _safetyRepository;
  late final KeyVerificationService _keyVerificationService;
  late final CallSignalingRepository _callSignaling;
  late final WebRtcCallController _callController;
  StreamSubscription<PushWakeupEvent>? _pushSub;
  StreamSubscription<Set<String>>? _presenceSub;
  StreamSubscription<String>? _outboxFlushSub;
  StreamSubscription<CallKitActionEvent>? _callKitSub;
  RealtimeChannel? _inboxChannel;
  RealtimeChannel? _callsInboxChannel;
  bool _incomingCallRouteOpen = false;
  PushRegistrationStatus _pushStatus = PushRegistrationStatus.notConfigured;
  late Future<UserProfile?> _profileFuture;
  late Future<DeviceKeyStatus> _deviceKeysFuture;
  bool _signingOut = false;

  // Dashboard data.
  List<ConversationSummary> _conversations = const [];
  Set<String> _onlineUserIds = const {};
  bool _conversationsLoading = true;
  bool _syncing = false;
  bool _notificationBannerDismissed = false;
  String? _conversationsError;
  _RecentFilter _recentFilter = _RecentFilter.all;

  // Refreshes are coalesced: only one inbox sync runs at a time. Overlapping
  // syncs could process the same encrypted envelope twice, which can break a
  // Signal ratchet session.
  Future<void>? _refreshInFlight;
  bool _refreshAgain = false;
  bool _refreshAgainWithSync = false;

  /// True while a chat-related screen is open on top of the dashboard. Those
  /// screens own the realtime inbox channel, so the dashboard steps aside.
  bool _childOpen = false;

  @override
  void initState() {
    super.initState();
    final client = SupabaseBootstrap.client;
    _profileRepository =
        widget.profileRepository ?? ProfileRepository(client);
    _deviceKeyService = widget.deviceKeyService ?? DeviceKeyService(client);
    _keyVerificationService = KeyVerificationService(client);
    _conversationRepository = ConversationRepository(client);
    _messageRepository = MessageRepository(
      client,
      deviceKeyService: _deviceKeyService,
      keyVerificationService: _keyVerificationService,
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
    _callSignaling = CallSignalingRepository(
      client,
      deviceKeyService: _deviceKeyService,
      keyVerificationService: _keyVerificationService,
    );
    _callController = WebRtcCallController(
      signalingRepository: _callSignaling,
      turnService: TurnService(client),
    );

    _onlineUserIds = _presenceRepository.onlineUserIds;
    _presenceSub = _presenceRepository.onlineUserIdsStream.listen((ids) {
      if (mounted) {
        setState(() => _onlineUserIds = ids);
      }
    });
    _outboxFlushSub = _outboxSyncService.conversationFlushedStream.listen(
      (_) => _refreshConversations(),
    );
    _pushSub = _fcmService.wakeupStream.listen((event) {
      if (!mounted) return;
      if (event.eventType == 'incoming_call' && event.callId != null) {
        unawaited(_handleIncomingCallById(event.callId!));
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            event.decryptedPreview != null && event.decryptedPreview!.isNotEmpty
                ? 'Encrypted message: ${event.decryptedPreview}'
                : 'New encrypted message received',
          ),
        ),
      );
      _refreshConversations(sync: true);
    });
    _callKitSub = CallKitBridge.events.listen((event) async {
      if (!mounted) return;
      switch (event.kind) {
        case CallKitActionKind.accept:
          await _handleIncomingCallById(event.callId, autoAccept: true);
        case CallKitActionKind.decline:
          await _callController.declineIncomingCall();
        case CallKitActionKind.ended:
          await _callController.endCall();
        case CallKitActionKind.timeout:
          break;
      }
    });
    _profileFuture = widget.authRepository.fetchOwnProfile();
    _deviceKeysFuture = _initKeysAndPush();
  }

  Future<DeviceKeyStatus> _initKeysAndPush() async {
    final status = await _deviceKeyService.ensureDeviceKeysRegistered();
    // Keys are ready, so the inbox can be decrypted and the chat stats loaded.
    _subscribeInbox();
    _subscribeCallsInbox();
    unawaited(_refreshConversations(sync: true));
    final pushStatus = await _fcmService.initializeForDevice(status.deviceUuid);
    if (mounted) {
      setState(() => _pushStatus = pushStatus);
    }
    return status;
  }

  @override
  void dispose() {
    _pushSub?.cancel();
    _presenceSub?.cancel();
    _outboxFlushSub?.cancel();
    _callKitSub?.cancel();
    final channel = _inboxChannel;
    _inboxChannel = null;
    if (channel != null) {
      _messageRepository.unsubscribeChannel(channel);
    }
    final callsCh = _callsInboxChannel;
    _callsInboxChannel = null;
    if (callsCh != null) {
      _callSignaling.unsubscribeChannel(callsCh);
    }
    _callController.dispose();
    _fcmService.dispose();
    _outboxSyncService.stop();
    _outboxSyncService.dispose();
    _presenceRepository.stop();
    _presenceRepository.dispose();
    super.dispose();
  }

  // ---------------------------------------------------------------------------
  // Data
  // ---------------------------------------------------------------------------

  void _subscribeInbox() {
    if (_inboxChannel != null || _childOpen || !mounted) return;
    _inboxChannel = _messageRepository.subscribeToInbox(
      onIncomingEnvelope: () => _refreshConversations(sync: true),
    );
  }

  void _subscribeCallsInbox() {
    if (_callsInboxChannel != null || !mounted) return;
    _callsInboxChannel = _callSignaling.subscribeToIncomingCalls(
      onCallEvent: _onIncomingCallEvent,
    );
  }

  Future<void> _handleIncomingCallById(
    String callId, {
    bool autoAccept = false,
  }) async {
    try {
      final call = await _callSignaling.fetchCall(callId);
      if (call != null) {
        await _onIncomingCallEvent(call, autoAccept: autoAccept);
      }
    } catch (_) {}
  }

  Future<void> _onIncomingCallEvent(
    CallRecord call, {
    bool autoAccept = false,
  }) async {
    if (!mounted) return;
    try {
      final row = await SupabaseBootstrap.client
          .from('profiles')
          .select()
          .eq('id', call.callerId)
          .maybeSingle();
      if (row == null || !mounted) return;
      final caller = UserProfile.fromMap(row);
      await _callController.handleIncomingCallRecord(
        call: call,
        caller: caller,
      );
      if (!mounted) return;
      if (_callController.activeCall?.id == call.id &&
          _callController.phase == CallPhase.incoming) {
        if (autoAccept) {
          await _callController.acceptIncomingCall();
          if (!mounted || _incomingCallRouteOpen) return;
          _incomingCallRouteOpen = true;
          await Navigator.of(context).push<void>(
            MaterialPageRoute(
              builder: (_) => ActiveCallScreen(
                controller: _callController,
                profileRepository: _profileRepository,
                keyVerificationService: _keyVerificationService,
              ),
            ),
          );
          _incomingCallRouteOpen = false;
        } else if (!_incomingCallRouteOpen) {
          _incomingCallRouteOpen = true;
          await Navigator.of(context).push<void>(
            MaterialPageRoute(
              builder: (_) => IncomingCallScreen(
                controller: _callController,
                profileRepository: _profileRepository,
                keyVerificationService: _keyVerificationService,
              ),
            ),
          );
          _incomingCallRouteOpen = false;
        }
      }
    } catch (e) {
      debugPrint('Incoming call dispatch error: $e');
    }
  }

  Future<void> _unsubscribeInbox() async {
    final channel = _inboxChannel;
    _inboxChannel = null;
    if (channel != null) {
      await _messageRepository.unsubscribeChannel(channel);
    }
  }

  Future<void> _refreshConversations({bool sync = false}) {
    if (_childOpen) return Future<void>.value();

    final inFlight = _refreshInFlight;
    if (inFlight != null) {
      // A refresh is already running: remember to run once more afterwards
      // and let the caller wait for the current one.
      _refreshAgain = true;
      _refreshAgainWithSync = _refreshAgainWithSync || sync;
      return inFlight;
    }

    final run = _runRefresh(sync: sync).whenComplete(() {
      _refreshInFlight = null;
      final again = _refreshAgain;
      final againWithSync = _refreshAgainWithSync;
      _refreshAgain = false;
      _refreshAgainWithSync = false;
      if (again && mounted && !_childOpen) {
        unawaited(_refreshConversations(sync: againWithSync));
      }
    });
    _refreshInFlight = run;
    return run;
  }

  Future<void> _runRefresh({required bool sync}) async {
    if (mounted) setState(() => _syncing = true);
    try {
      if (sync) {
        try {
          await _messageRepository.syncAllPendingInbox();
        } catch (e) {
          debugPrint('Dashboard: inbox sync failed: $e');
        }
      }
      final list = await _conversationRepository.listConversations();
      if (!mounted) return;
      setState(() {
        _conversations = list;
        _conversationsLoading = false;
        _conversationsError = null;
      });
    } catch (e) {
      debugPrint('Dashboard: could not load conversations: $e');
      if (!mounted) return;
      setState(() {
        _conversationsLoading = false;
        _conversationsError =
            "We couldn't load your chats. Check your connection and try again.";
      });
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  void _reloadAll() {
    setState(() {
      _profileFuture = widget.authRepository.fetchOwnProfile();
      _deviceKeysFuture = _initKeysAndPush();
    });
    _outboxSyncService.flushQueue(force: true);
  }

  Future<void> _pullToRefresh() async {
    setState(() {
      _profileFuture = widget.authRepository.fetchOwnProfile();
    });
    _outboxSyncService.flushQueue(force: true);
    await _refreshConversations(sync: true);
  }

  List<ConversationSummary> get _recentConversations {
    final filtered = _conversations.where((c) {
      switch (_recentFilter) {
        case _RecentFilter.all:
          return true;
        case _RecentFilter.unread:
          return c.unreadCount > 0;
        case _RecentFilter.groups:
          return c.isGroup;
      }
    }).toList()
      ..sort((a, b) => b.sortTimestamp.compareTo(a.sortTimestamp));
    return filtered.take(_recentChatLimit).toList();
  }

  bool _isPeerOnline(ConversationSummary c) =>
      !c.isGroup &&
      c.peerProfile != null &&
      _onlineUserIds.contains(c.peerProfile!.id);

  // ---------------------------------------------------------------------------
  // Navigation
  // ---------------------------------------------------------------------------

  /// Opens a chat-related screen. The realtime inbox channel is released while
  /// it is open (those screens subscribe to the same channel) and restored,
  /// with a fresh refresh, when the user comes back to the dashboard.
  Future<void> _pushChatRoute(WidgetBuilder builder) async {
    // Ignore a second tap while a chat screen is already opening or open.
    if (_childOpen) return;
    _childOpen = true;
    try {
      await _unsubscribeInbox();
      if (!mounted) return;
      await Navigator.of(context).push<void>(
        MaterialPageRoute(builder: builder),
      );
    } finally {
      _childOpen = false;
    }
    if (!mounted) return;
    _subscribeInbox();
    unawaited(_refreshConversations(sync: true));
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
    _pushChatRoute(
      (_) => UserSearchScreen(
        profileRepository: _profileRepository,
        conversationRepository: _conversationRepository,
        messageRepository: _messageRepository,
        presenceRepository: _presenceRepository,
      ),
    );
  }

  void _openNewGroup() {
    _pushChatRoute(
      (_) => CreateGroupScreen(
        conversationRepository: _conversationRepository,
        profileRepository: _profileRepository,
        messageRepository: _messageRepository,
        presenceRepository: _presenceRepository,
      ),
    );
  }

  void _openChats() {
    _pushChatRoute(
      (_) => ConversationListScreen(
        conversationRepository: _conversationRepository,
        messageRepository: _messageRepository,
        profileRepository: _profileRepository,
        presenceRepository: _presenceRepository,
        outboxSyncService: _outboxSyncService,
      ),
    );
  }

  void _openConversation(ConversationSummary conversation) {
    _pushChatRoute(
      (_) => ChatScreen(
        conversation: conversation,
        messageRepository: _messageRepository,
        profileRepository: _profileRepository,
        conversationRepository: _conversationRepository,
        presenceRepository: _presenceRepository,
        outboxSyncService: _outboxSyncService,
        callController: _callController,
        callSignalingRepository: _callSignaling,
      ),
    );
  }

  void _openCallHistory() {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => CallHistoryScreen(
          signalingRepository: _callSignaling,
          profileRepository: _profileRepository,
          onCallBack: (convId, peer, type) async {
            if (_callController.isBusy) return;
            unawaited(
              _callController.startOutgoingCall(
                conversationId: convId,
                peer: peer,
                type: type,
              ),
            );
            await Navigator.of(context).push<void>(
              MaterialPageRoute(
                builder: (_) => ActiveCallScreen(
                  controller: _callController,
                  profileRepository: _profileRepository,
                  keyVerificationService: _keyVerificationService,
                ),
              ),
            );
          },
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

  void _toggleTheme() {
    final controller = widget.themeController;
    if (controller == null) return;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    controller.setThemeMode(isDark ? ThemeMode.light : ThemeMode.dark);
  }

  Future<void> _confirmSignOut() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Log out?'),
        content: const Text('You will need to sign in again to use Secure Chat.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Log out'),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) {
      await _signOut();
    }
  }

  void _onMenuAction(_HomeMenuAction action) {
    switch (action) {
      case _HomeMenuAction.refresh:
        _reloadAll();
      case _HomeMenuAction.settings:
        _openSettingsPrivacy();
      case _HomeMenuAction.logout:
        if (!_signingOut) _confirmSignOut();
    }
  }

  Future<void> _signOut() async {
    setState(() => _signingOut = true);
    try {
      await _outboxSyncService.stop();
      await _presenceRepository.stop();
      await widget.authRepository.signOut();
    } on AppFailure catch (e) {
      debugPrint('Dashboard: signOut failed: ${e.message}');
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.message)),
      );
      setState(() => _signingOut = false);
    }
  }

  // ---------------------------------------------------------------------------
  // UI
  // ---------------------------------------------------------------------------

  String _greeting() {
    final hour = DateTime.now().hour;
    if (hour < 12) return 'Good morning';
    if (hour < 17) return 'Good afternoon';
    return 'Good evening';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Secure Chat'),
        actions: [
          IconButton(
            tooltip: 'Search users',
            onPressed: _openUserSearch,
            icon: const Icon(Icons.person_search_outlined),
          ),
          if (widget.themeController != null)
            IconButton(
              tooltip: 'Switch light / dark theme',
              onPressed: _toggleTheme,
              icon: Icon(
                theme.brightness == Brightness.dark
                    ? Icons.light_mode_outlined
                    : Icons.dark_mode_outlined,
              ),
            ),
          PopupMenuButton<_HomeMenuAction>(
            tooltip: 'More',
            onSelected: _onMenuAction,
            itemBuilder: (_) => const [
              PopupMenuItem(
                value: _HomeMenuAction.refresh,
                child: ListTile(
                  leading: Icon(Icons.refresh),
                  title: Text('Refresh'),
                  contentPadding: EdgeInsets.zero,
                ),
              ),
              PopupMenuItem(
                value: _HomeMenuAction.settings,
                child: ListTile(
                  leading: Icon(Icons.settings_outlined),
                  title: Text('Settings & Privacy'),
                  contentPadding: EdgeInsets.zero,
                ),
              ),
              PopupMenuItem(
                value: _HomeMenuAction.logout,
                child: ListTile(
                  leading: Icon(Icons.logout),
                  title: Text('Log out'),
                  contentPadding: EdgeInsets.zero,
                ),
              ),
            ],
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _openUserSearch,
        icon: const Icon(Icons.chat_bubble_outline),
        label: const Text('New Chat'),
      ),
      body: SafeArea(
        child: RefreshIndicator(
          onRefresh: _pullToRefresh,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 960),
              child: ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
                children: [
                  // Thin progress bar that appears while chats are syncing.
                  SizedBox(
                    height: 3,
                    child: _syncing
                        ? const LinearProgressIndicator(minHeight: 3)
                        : null,
                  ),
                  const SizedBox(height: 13),
                  _buildHeaderCard(theme),
                  if (_pushStatus == PushRegistrationStatus.permissionDenied &&
                      !_notificationBannerDismissed) ...[
                    const SizedBox(height: 16),
                    _buildNotificationBanner(theme),
                  ],
                  const SizedBox(height: 16),
                  _buildStats(theme),
                  if (_conversations.any(_isPeerOnline)) ...[
                    const SizedBox(height: 16),
                    _buildOnlineStrip(theme),
                  ],
                  const SizedBox(height: 16),
                  _buildQuickActions(),
                  const SizedBox(height: 16),
                  _buildRecentChats(theme),
                  const SizedBox(height: 16),
                  _buildSecurityCard(theme),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHeaderCard(ThemeData theme) {
    final user = widget.session.user;
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: FutureBuilder<UserProfile?>(
          future: _profileFuture,
          builder: (context, snapshot) {
            if (snapshot.connectionState == ConnectionState.waiting) {
              return const Center(
                child: Padding(
                  padding: EdgeInsets.all(16),
                  child: CircularProgressIndicator(),
                ),
              );
            }

            if (snapshot.hasError) {
              debugPrint('Dashboard: profile load failed: ${snapshot.error}');
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    "We couldn't load your profile. Check your connection and try again.",
                    style: theme.textTheme.titleMedium,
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
            final name = profile?.displayName ?? user.email ?? 'there';
            final needsProfileCompletion = profile != null &&
                (profile.bio.isEmpty ||
                    profile.avatarUrl == null ||
                    profile.avatarUrl!.isEmpty);
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    ProfileAvatar(
                      profileRepository: _profileRepository,
                      displayName: profile?.displayName ?? user.email ?? 'User',
                      avatarPath: profile?.avatarUrl,
                      radius: 32,
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${_greeting()},',
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                          Text(
                            name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleLarge?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          if (profile != null)
                            Text(
                              '@${profile.username}',
                              style: theme.textTheme.bodyMedium?.copyWith(
                                color: theme.colorScheme.primary,
                              ),
                            ),
                        ],
                      ),
                    ),
                    if (profile != null)
                      IconButton(
                        tooltip: 'Edit profile',
                        onPressed: () => _openEditProfile(profile),
                        icon: const Icon(Icons.edit_outlined),
                      ),
                  ],
                ),
                if (profile != null && profile.bio.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Text(profile.bio, style: theme.textTheme.bodyMedium),
                ],
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    const Chip(
                      avatar: Icon(Icons.lock_outline, size: 16),
                      label: Text('End-to-end encrypted'),
                      visualDensity: VisualDensity.compact,
                    ),
                    Chip(
                      avatar: Icon(
                        user.emailConfirmedAt != null
                            ? Icons.verified_outlined
                            : Icons.mark_email_unread_outlined,
                        size: 16,
                      ),
                      label: Text(
                        user.emailConfirmedAt != null
                            ? 'Email verified'
                            : 'Email not verified',
                      ),
                      visualDensity: VisualDensity.compact,
                    ),
                    if (needsProfileCompletion)
                      ActionChip(
                        avatar: const Icon(Icons.edit_outlined, size: 16),
                        label: const Text('Complete your profile'),
                        visualDensity: VisualDensity.compact,
                        onPressed: () => _openEditProfile(profile),
                      ),
                  ],
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildStats(ThemeData theme) {
    final unread =
        _conversations.fold<int>(0, (sum, c) => sum + c.unreadCount);
    final groups = _conversations.where((c) => c.isGroup).length;
    final direct = _conversations.length - groups;
    final online = _conversations.where(_isPeerOnline).length;
    String show(int value) => _conversationsLoading ? '–' : '$value';

    return DashboardStatsGrid(
      tiles: [
        DashboardStatTile(
          icon: Icons.mark_chat_unread_outlined,
          value: show(unread),
          label: 'Unread messages',
          color: theme.colorScheme.primary,
          onTap: _openChats,
        ),
        DashboardStatTile(
          icon: Icons.person_outline,
          value: show(direct),
          label: 'Direct chats',
          color: theme.colorScheme.secondary,
          onTap: _openChats,
        ),
        DashboardStatTile(
          icon: Icons.groups_outlined,
          value: show(groups),
          label: 'Groups',
          color: theme.colorScheme.tertiary,
          onTap: _openChats,
        ),
        DashboardStatTile(
          icon: Icons.circle,
          value: show(online),
          label: 'Contacts online',
          color: Colors.green,
          onTap: _openChats,
        ),
      ],
    );
  }

  Widget _buildNotificationBanner(ThemeData theme) {
    return Card(
      margin: EdgeInsets.zero,
      color: theme.colorScheme.tertiaryContainer,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
        child: Row(
          children: [
            Icon(
              Icons.notifications_off_outlined,
              color: theme.colorScheme.onTertiaryContainer,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                'Notifications are off, so you may miss new messages while '
                'the app is closed. You can turn them on in your device or '
                'browser settings.',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onTertiaryContainer,
                ),
              ),
            ),
            IconButton(
              tooltip: 'Dismiss',
              onPressed: () =>
                  setState(() => _notificationBannerDismissed = true),
              icon: Icon(
                Icons.close,
                color: theme.colorScheme.onTertiaryContainer,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildOnlineStrip(ThemeData theme) {
    final online = _conversations.where(_isPeerOnline).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 4, bottom: 8),
          child: Text(
            'Online now',
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        SizedBox(
          height: 92,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: online.length,
            separatorBuilder: (_, _) => const SizedBox(width: 8),
            itemBuilder: (context, index) {
              final c = online[index];
              return InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () => _openConversation(c),
                child: SizedBox(
                  width: 72,
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Stack(
                        children: [
                          ProfileAvatar(
                            profileRepository: _profileRepository,
                            displayName: c.title,
                            avatarPath: c.peerProfile?.avatarUrl,
                            radius: 26,
                          ),
                          Positioned(
                            right: 0,
                            bottom: 0,
                            child: Container(
                              width: 14,
                              height: 14,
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
                      const SizedBox(height: 6),
                      Text(
                        c.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textAlign: TextAlign.center,
                        style: theme.textTheme.labelMedium,
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildQuickActions() {
    return Wrap(
      spacing: 12,
      runSpacing: 8,
      children: [
        FilledButton.icon(
          onPressed: _openChats,
          icon: const Icon(Icons.chat_outlined),
          label: const Text('All Chats'),
        ),
        FilledButton.tonalIcon(
          onPressed: _openUserSearch,
          icon: const Icon(Icons.person_add_alt_outlined),
          label: const Text('New Chat'),
        ),
        FilledButton.tonalIcon(
          onPressed: _openNewGroup,
          icon: const Icon(Icons.group_add_outlined),
          label: const Text('New Group'),
        ),
        OutlinedButton.icon(
          onPressed: _openCallHistory,
          icon: const Icon(Icons.call_outlined),
          label: const Text('Calls'),
        ),
        OutlinedButton.icon(
          onPressed: _openSettingsPrivacy,
          icon: const Icon(Icons.privacy_tip_outlined),
          label: const Text('Settings & Privacy'),
        ),
      ],
    );
  }

  Widget _buildRecentChats(ThemeData theme) {
    final recent = _recentConversations;

    Widget body;
    if (_conversationsLoading) {
      body = const Padding(
        padding: EdgeInsets.all(24),
        child: Center(child: CircularProgressIndicator()),
      );
    } else if (_conversationsError != null) {
      body = Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          children: [
            Text(
              _conversationsError!,
              style: TextStyle(color: theme.colorScheme.error),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 12),
            OutlinedButton(
              onPressed: () => _refreshConversations(sync: true),
              child: const Text('Retry'),
            ),
          ],
        ),
      );
    } else if (_conversations.isNotEmpty && recent.isEmpty) {
      body = Padding(
        padding: const EdgeInsets.all(24),
        child: Text(
          _recentFilter == _RecentFilter.unread
              ? "You're all caught up. No unread chats."
              : 'No group chats yet. Tap New Group to create one.',
          textAlign: TextAlign.center,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      );
    } else if (recent.isEmpty) {
      body = Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          children: [
            Icon(
              Icons.lock_outline,
              size: 40,
              color: theme.colorScheme.primary,
            ),
            const SizedBox(height: 12),
            Text('No encrypted chats yet', style: theme.textTheme.titleMedium),
            const SizedBox(height: 6),
            Text(
              'Search a user by @username to start an end-to-end encrypted conversation.',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 12),
            FilledButton.tonalIcon(
              onPressed: _openUserSearch,
              icon: const Icon(Icons.search),
              label: const Text('Find people'),
            ),
          ],
        ),
      );
    } else {
      body = Column(
        children: [
          for (var i = 0; i < recent.length; i++) ...[
            if (i > 0) const Divider(height: 1),
            DashboardRecentChatTile(
              conversation: recent[i],
              conversationRepository: _conversationRepository,
              profileRepository: _profileRepository,
              isPeerOnline: _isPeerOnline(recent[i]),
              onTap: () => _openConversation(recent[i]),
            ),
          ],
        ],
      );
    }

    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 12, 4),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    'Recent chats',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                TextButton(
                  onPressed: _openChats,
                  child: const Text('View all'),
                ),
              ],
            ),
          ),
          if (_conversations.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Wrap(
                spacing: 8,
                children: [
                  for (final entry in const {
                    _RecentFilter.all: 'All',
                    _RecentFilter.unread: 'Unread',
                    _RecentFilter.groups: 'Groups',
                  }.entries)
                    ChoiceChip(
                      label: Text(entry.value),
                      selected: _recentFilter == entry.key,
                      visualDensity: VisualDensity.compact,
                      onSelected: (_) =>
                          setState(() => _recentFilter = entry.key),
                    ),
                ],
              ),
            ),
          const Divider(height: 1),
          body,
        ],
      ),
    );
  }

  Widget _buildSecurityCard(ThemeData theme) {
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: FutureBuilder<DeviceKeyStatus>(
        future: _deviceKeysFuture,
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const Padding(
              padding: EdgeInsets.all(20),
              child: Row(
                children: [
                  SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      'Generating & verifying Signal Protocol keys on device...',
                    ),
                  ),
                ],
              ),
            );
          }

          if (snapshot.hasError) {
            debugPrint(
              'Dashboard: Signal key setup failed: ${snapshot.error}',
            );
            return Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Signal Device Key Setup Failed',
                    style: theme.textTheme.titleMedium?.copyWith(
                      color: theme.colorScheme.error,
                    ),
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    "We couldn't initialize your encryption keys on this device. Please try again.",
                  ),
                  const SizedBox(height: 12),
                  OutlinedButton(
                    onPressed: _reloadAll,
                    child: const Text('Retry Key Setup'),
                  ),
                ],
              ),
            );
          }

          final status = snapshot.data!;
          return ExpansionTile(
            tilePadding: const EdgeInsets.symmetric(horizontal: 20),
            childrenPadding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
            leading: const Icon(
              Icons.enhanced_encryption_outlined,
              color: Colors.green,
            ),
            title: Text(
              status.newlyGenerated
                  ? 'Signal Keys Generated & Registered'
                  : 'Signal Device Keys Active',
              style: theme.textTheme.titleMedium,
            ),
            subtitle: Text('${status.deviceName} (${status.platform})'),
            expandedCrossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _InfoRow(
                label: 'Device',
                value: '${status.deviceName} (${status.platform})',
              ),
              _InfoRow(
                label: 'Signal ID',
                value:
                    '${status.signalDeviceId} (Reg #${status.registrationId})',
              ),
              _InfoRow(
                label: 'PreKeys Uploaded',
                value: '${status.unconsumedPreKeyCount} unconsumed public prekeys',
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
              _InfoRow(
                label: 'User ID',
                value: widget.session.user.id,
              ),
              const SizedBox(height: 8),
              Text(
                'Private identity, signed prekey, and one-time prekeys remain in device secure storage only.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: () => _openDevices(status.deviceUuid),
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
