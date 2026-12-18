import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:libsignal_protocol_dart/libsignal_protocol_dart.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:chat_app/core/errors/app_failure.dart';
import 'package:chat_app/core/theme/theme_controller.dart';
import 'package:chat_app/features/auth/domain/user_profile.dart';
import 'package:chat_app/features/chat/data/message_repository.dart';
import 'package:chat_app/features/chat/data/offline_outbox_queue.dart';
import 'package:chat_app/features/chat/domain/decrypted_message.dart';
import 'package:chat_app/features/chat/domain/raw_ciphertext_record.dart';
import 'package:chat_app/features/chat/presentation/chat_screen.dart';
import 'package:chat_app/features/conversations/domain/conversation_summary.dart';
import 'package:chat_app/features/crypto/data/key_verification_service.dart';
import 'package:chat_app/features/crypto/data/storage/key_value_store.dart';
import 'package:chat_app/features/crypto/data/storage/secure_signal_store.dart';
import 'package:chat_app/features/crypto/presentation/safety_number_screen.dart';
import 'package:chat_app/features/profile/data/profile_repository.dart';
import 'package:chat_app/features/settings/data/safety_repository.dart';
import 'package:chat_app/features/settings/presentation/settings_privacy_screen.dart';

class _MemoryKeyValueStore implements SecureKeyValueStore {
  final Map<String, String> entries = {};

  @override
  Future<void> delete(String key) async => entries.remove(key);

  @override
  Future<String?> read(String key) async => entries[key];

  @override
  Future<void> write(String key, String value) async => entries[key] = value;
}

class _FakeSafetyRepo implements SafetyRepository {
  _FakeSafetyRepo({
    PrivacySettings? initialPrivacy,
    List<UserProfile>? blockedUsers,
    this.blockStatus = const BlockStatus(
      iBlockedPeer: false,
      peerBlockedMe: false,
    ),
  })  : privacy = initialPrivacy ?? const PrivacySettings(),
        blocked = List.of(blockedUsers ?? const []);

  PrivacySettings privacy;
  final List<UserProfile> blocked;
  BlockStatus blockStatus;
  bool deleteAccountCalled = false;

  @override
  String? get currentUserId => 'alice-uid';

  @override
  Future<PrivacySettings> fetchPrivacySettings() async => privacy;

  @override
  Future<PrivacySettings> updatePrivacySettings(PrivacySettings next) async {
    privacy = next;
    return privacy;
  }

  @override
  Future<List<UserProfile>> listBlockedUsers() async => List.of(blocked);

  @override
  Future<BlockStatus> getBlockStatus(String peerUserId) async => blockStatus;

  @override
  Future<void> blockUser(String peerUserId) async {
    blockStatus = BlockStatus(
      iBlockedPeer: true,
      peerBlockedMe: blockStatus.peerBlockedMe,
    );
  }

  @override
  Future<void> unblockUser(String peerUserId) async {
    blocked.removeWhere((u) => u.id == peerUserId);
    blockStatus = BlockStatus(
      iBlockedPeer: false,
      peerBlockedMe: blockStatus.peerBlockedMe,
    );
  }

  @override
  Future<void> reportUser({
    required String reportedUserId,
    required String reason,
    String details = '',
    String? conversationId,
  }) async {}

  @override
  Future<void> deleteAccount() async {
    deleteAccountCalled = true;
  }
}

class _FakeKeyVerificationService implements KeyVerificationService {
  _FakeKeyVerificationService(this.state);

  PeerSafetyState state;

  @override
  Future<PeerSafetyState> inspectPeerSafety(String peerUserId) async => state;

  @override
  Future<void> assertTrustedBeforeSend(String peerUserId) async {
    if (state.trustStatus == KeyTrustStatus.changed) {
      throw const AppFailure('Key changed.');
    }
  }

  @override
  Future<PeerSafetyState> evaluatePeerDevices({
    required String myUserId,
    required IdentityKey myIdentityKey,
    required String peerUserId,
    required List<PeerDeviceKeyInfo> peerDevices,
  }) async =>
      state;

  @override
  Future<PeerSafetyState> saveTrustDecision(
    PeerSafetyState current, {
    required bool verified,
    bool resetSessionsIfChanged = true,
    String? myUserId,
  }) async {
    state = PeerSafetyState(
      peerUserId: current.peerUserId,
      safetyNumberDigits: current.safetyNumberDigits,
      formattedSafetyNumber: current.formattedSafetyNumber,
      trustStatus:
          verified ? KeyTrustStatus.verified : KeyTrustStatus.unverified,
      wasPreviouslyVerified: verified,
      peerDevices: current.peerDevices,
      verifiedAt: verified ? DateTime.now() : null,
    );
    return state;
  }
}

class _FakeProfileRepo implements ProfileRepository {
  @override
  String? get currentUserId => 'alice-uid';

  @override
  Future<UserProfile?> fetchOwnProfile() async => null;

  @override
  Future<bool> isUsernameAvailable(String rawUsername) async => true;

  @override
  Future<UserProfile> removeAvatar({String? currentAvatarPath}) async =>
      throw UnimplementedError();

  @override
  Future<String?> resolveAvatarUrl(String? avatarPath) async => null;

  @override
  Future<List<UserProfile>> searchByUsername(String rawQuery,
          {int limit = 25}) async =>
      const [];

  @override
  Future<UserProfile> updateProfile({
    required String username,
    required String displayName,
    required String bio,
  }) async =>
      throw UnimplementedError();

  @override
  Future<UserProfile> uploadAvatar({
    required Uint8List bytes,
    required String filename,
    String? previousAvatarPath,
  }) async =>
      throw UnimplementedError();
}

class _FakeMessageRepo implements MessageRepository {
  @override
  String? get currentUserId => 'alice-uid';

  @override
  Future<bool> Function()? get isOnlineCheck => null;

  @override
  KeyVerificationService? get keyVerificationService => null;

  @override
  Future<void> refreshPrivacyFlags() async {}

  @override
  void setPrivacyFlags({
    required bool sendReadReceipts,
    required bool showTypingIndicators,
  }) {}

  @override
  OfflineOutboxQueue? outboxQueueForCurrentUser() => null;

  @override
  Future<Set<String>> flushPendingOutbox({bool force = false}) async =>
      const {};

  @override
  Future<List<RawCiphertextRecord>> fetchRawCiphertextRows(
    String conversationId, {
    int limit = 25,
  }) async =>
      const [];

  @override
  Future<List<DecryptedMessage>> loadCachedMessages(
          String conversationId) async =>
      const [];

  @override
  Future<List<DecryptedMessage>> syncConversationMessages(
          String conversationId) async =>
      const [];

  @override
  Future<void> syncAllPendingInbox() async {}

  @override
  Future<void> markConversationRead(String conversationId) async {}

  @override
  Future<void> sendTypingSignal(
          RealtimeChannel? channel, bool isTyping) async {}

  @override
  Future<List<DecryptedMessage>> toggleReaction({
    required String conversationId,
    required String targetMessageId,
    required String emoji,
  }) async =>
      const [];

  @override
  Future<List<DecryptedMessage>> sendTextMessage({
    required String conversationId,
    required String text,
    String? replyToMessageId,
    String? replyToSnippet,
    String? replyToSenderId,
  }) async =>
      const [];

  @override
  Future<List<DecryptedMessage>> sendAttachmentMessage({
    required String conversationId,
    required ChatAttachment attachment,
    String caption = '',
    String? replyToMessageId,
    String? replyToSnippet,
    String? replyToSenderId,
  }) async =>
      const [];

  @override
  Future<List<DecryptedMessage>> editMessage({
    required String conversationId,
    required String targetMessageId,
    required String newText,
  }) async =>
      const [];

  @override
  Future<List<DecryptedMessage>> deleteMessageForEveryone({
    required String conversationId,
    required String targetMessageId,
  }) async =>
      const [];

  @override
  Future<List<DecryptedMessage>> deleteMessageForMe({
    required String conversationId,
    required String targetMessageId,
  }) async =>
      const [];

  @override
  Future<List<DecryptedMessage>> searchLocalMessages({
    String? conversationId,
    required String query,
  }) async =>
      const [];

  @override
  RealtimeChannel subscribeToConversation({
    required String conversationId,
    required void Function(List<DecryptedMessage> messages) onUpdated,
    void Function(bool isPeerTyping)? onPeerTyping,
    void Function(String error)? onError,
  }) =>
      SupabaseClient(
        'https://example.supabase.co',
        'anon',
        authOptions: const AuthClientOptions(autoRefreshToken: false),
      ).channel('noop');

  @override
  RealtimeChannel subscribeToInbox({
    required void Function() onIncomingEnvelope,
  }) =>
      SupabaseClient(
        'https://example.supabase.co',
        'anon',
        authOptions: const AuthClientOptions(autoRefreshToken: false),
      ).channel('noop-inbox');

  @override
  Future<void> unsubscribeChannel(RealtimeChannel? channel) async {}
}

void main() {
  test('computeSafetyNumber produces symmetric 60 digits and detects key change',
      () async {
    final storeMemory = _MemoryKeyValueStore();
    final dummyClient = SupabaseClient('https://example.supabase.co', 'anon');
    final service = KeyVerificationService(
      dummyClient,
      keyValueStore: storeMemory,
    );

    final aliceId = generateIdentityKeyPair();
    final bobId1 = generateIdentityKeyPair();
    final bobId2 = generateIdentityKeyPair();

    final aliceToBob = KeyVerificationService.computeSafetyNumber(
      localUserId: 'alice-uid',
      localIdentityKey: aliceId.getPublicKey(),
      remoteUserId: 'bob-uid',
      remoteIdentityKeys: [bobId1.getPublicKey()],
    );
    final bobToAlice = KeyVerificationService.computeSafetyNumber(
      localUserId: 'bob-uid',
      localIdentityKey: bobId1.getPublicKey(),
      remoteUserId: 'alice-uid',
      remoteIdentityKeys: [aliceId.getPublicKey()],
    );

    expect(aliceToBob.length, 60);
    expect(aliceToBob, bobToAlice);

    final bobDevice1B64 = base64Encode(bobId1.getPublicKey().serialize());
    final bobDevice2B64 = base64Encode(bobId2.getPublicKey().serialize());

    final initial = await service.evaluatePeerDevices(
      myUserId: 'alice-uid',
      myIdentityKey: aliceId.getPublicKey(),
      peerUserId: 'bob-uid',
      peerDevices: [
        PeerDeviceKeyInfo(
          signalDeviceId: 1,
          identityKeyPubBase64: bobDevice1B64,
        ),
      ],
    );
    expect(initial.trustStatus, KeyTrustStatus.unverified);

    final verified = await service.saveTrustDecision(
      initial,
      verified: true,
      myUserId: 'alice-uid',
    );
    expect(verified.trustStatus, KeyTrustStatus.verified);

    final aliceSignalStore = SecureSignalStore(
      userId: 'alice-uid',
      storage: storeMemory,
    );
    await aliceSignalStore.initializeFresh(
      identityKeyPair: aliceId,
      registrationId: generateRegistrationId(false),
      initialSignedPreKey: generateSignedPreKey(aliceId, 1),
      initialPreKeys: generatePreKeys(1, 5),
    );
    final bobAddr = SignalProtocolAddress('bob-uid', 1);
    await aliceSignalStore.storeSession(bobAddr, SessionRecord());
    expect(await aliceSignalStore.containsSession(bobAddr), isTrue);

    final changed = await service.evaluatePeerDevices(
      myUserId: 'alice-uid',
      myIdentityKey: aliceId.getPublicKey(),
      peerUserId: 'bob-uid',
      peerDevices: [
        PeerDeviceKeyInfo(
          signalDeviceId: 1,
          identityKeyPubBase64: bobDevice2B64,
        ),
      ],
    );
    expect(changed.trustStatus, KeyTrustStatus.changed);
    expect(changed.wasPreviouslyVerified, isTrue);
    expect(changed.safetyNumberDigits, isNot(initial.safetyNumberDigits));

    final reVerified = await service.saveTrustDecision(
      changed,
      verified: true,
      myUserId: 'alice-uid',
    );
    expect(reVerified.trustStatus, KeyTrustStatus.verified);
    final reloadedStore = SecureSignalStore(
      userId: 'alice-uid',
      storage: storeMemory,
    );
    await reloadedStore.load();
    expect(await reloadedStore.containsSession(bobAddr), isFalse);
  });

  test('ThemeController persists and restores ThemeMode via SharedPreferences',
      () async {
    SharedPreferences.setMockInitialValues({});
    final controller = ThemeController();
    await controller.load();
    expect(controller.themeMode, ThemeMode.dark);

    await controller.setThemeMode(ThemeMode.light);
    expect(controller.themeMode, ThemeMode.light);

    final reloaded = ThemeController();
    await reloaded.load();
    expect(reloaded.themeMode, ThemeMode.light);
  });

  testWidgets(
      'SettingsPrivacyScreen switches theme, privacy toggles, and unblocks user',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final themeController = ThemeController();
    await themeController.load();

    final blockedBob = UserProfile(
      id: 'bob-uid',
      username: 'bob_sec',
      displayName: 'Bob',
      bio: '',
      avatarUrl: null,
      createdAt: DateTime(2026),
      updatedAt: DateTime(2026),
    );
    final safetyRepo = _FakeSafetyRepo(blockedUsers: [blockedBob]);

    await tester.pumpWidget(
      MaterialApp(
        home: SettingsPrivacyScreen(
          safetyRepository: safetyRepo,
          themeController: themeController,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Dark'));
    await tester.pumpAndSettle();
    expect(themeController.themeMode, ThemeMode.dark);

    await tester.tap(find.text('Send Read Receipts'));
    await tester.pumpAndSettle();
    expect(safetyRepo.privacy.sendReadReceipts, isFalse);

    await tester.scrollUntilVisible(find.text('Allow Incoming Calls'), 150);
    await tester.ensureVisible(find.text('Allow Incoming Calls'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Allow Incoming Calls'));
    await tester.pumpAndSettle();
    expect(safetyRepo.privacy.allowIncomingCalls, isFalse);

    await tester.scrollUntilVisible(find.text('Unblock'), 200);
    await tester.ensureVisible(find.text('Unblock'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Unblock'));
    await tester.pumpAndSettle();
    expect(safetyRepo.blocked, isEmpty);
  });

  testWidgets(
      'SafetyNumberScreen displays key-change warning and verifies number',
      (tester) async {
    final peer = UserProfile(
      id: 'bob-uid',
      username: 'bob_sec',
      displayName: 'Bob',
      bio: '',
      avatarUrl: null,
      createdAt: DateTime(2026),
      updatedAt: DateTime(2026),
    );
    const digits =
        '123456789012345678901234567890123456789012345678901234567890';
    final service = _FakeKeyVerificationService(
      PeerSafetyState(
        peerUserId: peer.id,
        safetyNumberDigits: digits,
        formattedSafetyNumber: KeyVerificationService.formatSafetyNumber(digits),
        trustStatus: KeyTrustStatus.changed,
        wasPreviouslyVerified: true,
        peerDevices: const [
          PeerDeviceKeyInfo(signalDeviceId: 1, identityKeyPubBase64: 'ZmFrZQ=='),
        ],
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: SafetyNumberScreen(
          peer: peer,
          keyVerificationService: service,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('Security key changed!'), findsOneWidget);
    await tester.ensureVisible(find.text('Mark as Verified'));
    await tester.tap(find.text('Mark as Verified'));
    await tester.pumpAndSettle();

    expect(find.textContaining('Status: VERIFIED'), findsOneWidget);
  });

  testWidgets(
      'ChatScreen renders key-change banner and disables composer when blocked',
      (tester) async {
    final peer = UserProfile(
      id: 'bob-uid',
      username: 'bob_sec',
      displayName: 'Bob',
      bio: '',
      avatarUrl: null,
      createdAt: DateTime(2026),
      updatedAt: DateTime(2026),
    );
    final conversation = ConversationSummary(
      conversationId: 'conv-1',
      isGroup: false,
      title: 'Bob',
      createdAt: DateTime(2026),
      senderKeyEpoch: 1,
      memberCount: 2,
      myRole: 'member',
      peerProfile: peer,
    );
    const digits =
        '123456789012345678901234567890123456789012345678901234567890';
    final verifier = _FakeKeyVerificationService(
      PeerSafetyState(
        peerUserId: peer.id,
        safetyNumberDigits: digits,
        formattedSafetyNumber: KeyVerificationService.formatSafetyNumber(digits),
        trustStatus: KeyTrustStatus.changed,
        wasPreviouslyVerified: true,
        peerDevices: const [],
      ),
    );
    final safetyRepo = _FakeSafetyRepo(
      blockStatus: const BlockStatus(
        iBlockedPeer: true,
        peerBlockedMe: false,
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: ChatScreen(
          conversation: conversation,
          messageRepository: _FakeMessageRepo(),
          profileRepository: _FakeProfileRepo(),
          safetyRepository: safetyRepo,
          keyVerificationService: verifier,
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(
      find.textContaining('Your safety number with @bob_sec changed.'),
      findsOneWidget,
    );
    expect(
      find.text('You blocked this user. Unblock to send messages.'),
      findsOneWidget,
    );
    expect(find.text('Encrypted message...'), findsNothing);
  });
}
