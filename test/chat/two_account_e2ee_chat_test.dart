import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:libsignal_protocol_dart/libsignal_protocol_dart.dart';
import 'package:material_ui/material_ui.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:chat_app/core/utils/time_format.dart';
import 'package:chat_app/features/auth/domain/user_profile.dart';
import 'package:chat_app/features/chat/data/local_message_cache.dart';
import 'package:chat_app/features/chat/data/message_repository.dart';
import 'package:chat_app/features/chat/data/offline_outbox_queue.dart';
import 'package:chat_app/features/chat/domain/decrypted_message.dart';
import 'package:chat_app/features/chat/domain/raw_ciphertext_record.dart';
import 'package:chat_app/features/conversations/data/conversation_repository.dart';
import 'package:chat_app/features/conversations/domain/conversation_summary.dart';
import 'package:chat_app/features/conversations/domain/group_member.dart';
import 'package:chat_app/features/conversations/presentation/conversation_list_screen.dart';
import 'package:chat_app/features/crypto/data/device_key_service.dart';
import 'package:chat_app/features/crypto/data/key_verification_service.dart';
import 'package:chat_app/features/crypto/data/signal_protocol_service.dart';
import 'package:chat_app/features/crypto/data/storage/key_value_store.dart';
import 'package:chat_app/features/crypto/data/storage/secure_signal_store.dart';
import 'package:chat_app/features/profile/data/profile_repository.dart';

class _MemoryKeyValueStore implements SecureKeyValueStore {
  final Map<String, String> entries = {};

  @override
  Future<void> delete(String key) async => entries.remove(key);

  @override
  Future<String?> read(String key) async => entries[key];

  @override
  Future<void> write(String key, String value) async => entries[key] = value;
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
  Future<UserProfile> updateProfile(
          {required String username,
          required String displayName,
          required String bio}) async =>
      throw UnimplementedError();

  @override
  Future<UserProfile> uploadAvatar(
          {required bytes,
          required String filename,
          String? previousAvatarPath}) async =>
      throw UnimplementedError();
}

class _FakeConversationRepo implements ConversationRepository {
  _FakeConversationRepo(this._list);

  final List<ConversationSummary> _list;

  @override
  String? get currentUserId => 'alice-uid';

  @override
  Future<ConversationSummary> getOrCreateDirectConversation(
          UserProfile peer) async =>
      _list.first;

  @override
  Future<List<ConversationSummary>> listConversations() async => _list;

  @override
  Future<void> addGroupMember({
    required String conversationId,
    required String userId,
  }) async {}

  @override
  Future<ConversationSummary> createGroup({
    required String title,
    required List<UserProfile> members,
    Uint8List? avatarBytes,
    String? avatarFilename,
  }) async =>
      _list.first;

  @override
  Future<ConversationSummary> fetchConversationSummary(
          String conversationId) async =>
      _list.first;

  @override
  Future<void> leaveGroup(String conversationId) async {}

  @override
  Future<List<GroupMember>> listGroupMembers(String conversationId) async =>
      const [];

  @override
  Future<void> removeGroupMember({
    required String conversationId,
    required String userId,
  }) async {}

  @override
  Future<String?> resolveGroupAvatarUrl(String? avatarPath) async => null;

  @override
  Future<void> setMemberRole({
    required String conversationId,
    required String userId,
    required String role,
  }) async {}

  @override
  Future<void> updateGroupTitle({
    required String conversationId,
    required String title,
  }) async {}

  @override
  Future<String> uploadGroupAvatar({
    required String conversationId,
    required Uint8List bytes,
    required String filename,
    String? previousAvatarPath,
  }) async =>
      '';
}

class _FakeMessageRepo implements MessageRepository {
  _FakeMessageRepo(this._messages);

  final List<DecryptedMessage> _messages;
  String? lastSentText;

  @override
  String? get currentUserId => 'alice-uid';

  @override
  Future<void> refreshPrivacyFlags() async {}

  @override
  void setPrivacyFlags({
    required bool sendReadReceipts,
    required bool showTypingIndicators,
  }) {}

  @override
  Future<bool> Function()? get isOnlineCheck => null;

  @override
  KeyVerificationService? get keyVerificationService => null;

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
      List.of(_messages);

  @override
  Future<List<DecryptedMessage>> sendTextMessage({
    required String conversationId,
    required String text,
    String? replyToMessageId,
    String? replyToSnippet,
    String? replyToSenderId,
  }) async {
    lastSentText = text;
    final added = DecryptedMessage(
      messageId: 'msg-${_messages.length + 1}',
      conversationId: conversationId,
      senderId: 'alice-uid',
      senderDeviceUuid: 'alice-dev',
      body: text,
      createdAt: DateTime.now(),
      isMine: true,
      replyToMessageId: replyToMessageId,
      replyToSnippet: replyToSnippet,
      replyToSenderId: replyToSenderId,
    );
    _messages.add(added);
    return List.of(_messages);
  }

  @override
  Future<List<DecryptedMessage>> sendAttachmentMessage({
    required String conversationId,
    required ChatAttachment attachment,
    String caption = '',
    String? replyToMessageId,
    String? replyToSnippet,
    String? replyToSenderId,
  }) async {
    final added = DecryptedMessage(
      messageId: 'msg-${_messages.length + 1}',
      conversationId: conversationId,
      senderId: 'alice-uid',
      senderDeviceUuid: 'alice-dev',
      body: caption,
      createdAt: DateTime.now(),
      isMine: true,
      attachment: attachment,
    );
    _messages.add(added);
    return List.of(_messages);
  }

  @override
  Future<List<DecryptedMessage>> editMessage({
    required String conversationId,
    required String targetMessageId,
    required String newText,
  }) async {
    for (var i = 0; i < _messages.length; i++) {
      if (_messages[i].messageId == targetMessageId) {
        _messages[i] =
            _messages[i].copyWith(body: newText, editedAt: DateTime.now());
      }
    }
    return List.of(_messages);
  }

  @override
  Future<List<DecryptedMessage>> deleteMessageForEveryone({
    required String conversationId,
    required String targetMessageId,
  }) async {
    for (var i = 0; i < _messages.length; i++) {
      if (_messages[i].messageId == targetMessageId) {
        _messages[i] = _messages[i]
            .copyWith(body: 'This message was deleted', isDeleted: true);
      }
    }
    return List.of(_messages);
  }

  @override
  Future<List<DecryptedMessage>> deleteMessageForMe({
    required String conversationId,
    required String targetMessageId,
  }) async =>
      deleteMessageForEveryone(
        conversationId: conversationId,
        targetMessageId: targetMessageId,
      );

  @override
  Future<List<DecryptedMessage>> toggleReaction({
    required String conversationId,
    required String targetMessageId,
    required String emoji,
  }) async {
    for (var i = 0; i < _messages.length; i++) {
      if (_messages[i].messageId == targetMessageId) {
        final next = Map<String, List<String>>.from(_messages[i].reactions);
        final list = List<String>.from(next[emoji] ?? const []);
        if (list.contains('alice-uid')) {
          list.remove('alice-uid');
        } else {
          list.add('alice-uid');
        }
        if (list.isEmpty) {
          next.remove(emoji);
        } else {
          next[emoji] = list;
        }
        _messages[i] = _messages[i].copyWith(reactions: next);
      }
    }
    return List.of(_messages);
  }

  @override
  Future<void> markConversationRead(String conversationId) async {}

  @override
  Future<List<DecryptedMessage>> searchLocalMessages({
    String? conversationId,
    required String query,
  }) async {
    final q = query.trim().toLowerCase();
    return _messages
        .where((m) => !m.isDeleted && m.body.toLowerCase().contains(q))
        .toList();
  }

  @override
  Future<void> sendTypingSignal(RealtimeChannel? channel, bool isTyping) async {}

  @override
  RealtimeChannel subscribeToConversation({
    required String conversationId,
    required void Function(List<DecryptedMessage> messages) onUpdated,
    void Function(bool isPeerTyping)? onPeerTyping,
    void Function(String error)? onError,
  }) {
    final fakeClient = SupabaseClient(
      'https://example.supabase.co',
      'anon',
      authOptions: const AuthClientOptions(autoRefreshToken: false),
    );
    return fakeClient.channel('noop');
  }

  @override
  RealtimeChannel subscribeToInbox({
    required void Function() onIncomingEnvelope,
  }) {
    final fakeClient = SupabaseClient(
      'https://example.supabase.co',
      'anon',
      authOptions: const AuthClientOptions(autoRefreshToken: false),
    );
    return fakeClient.channel('noop-inbox');
  }

  @override
  Future<void> syncAllPendingInbox() async {}

  @override
  Future<List<DecryptedMessage>> syncConversationMessages(
          String conversationId) async =>
      List.of(_messages);

  @override
  Future<void> unsubscribeChannel(RealtimeChannel? channel) async {}
}

void main() {
  test(
      'Two-account E2EE chat stores only Signal ciphertext in DB and persists encrypted local cache',
      () async {
    const aliceUid = '11111111-1111-1111-1111-111111111111';
    const bobUid = '22222222-2222-2222-2222-222222222222';
    const aliceDevUuid = 'aaaa1111-1111-1111-1111-111111111111';
    const bobDevUuid = 'bbbb2222-2222-2222-2222-222222222222';
    const convId = 'cccc3333-3333-3333-3333-333333333333';

    final aliceKv = _MemoryKeyValueStore();
    final bobKv = _MemoryKeyValueStore();

    final aliceStore = SecureSignalStore(userId: aliceUid, storage: aliceKv);
    final bobStore = SecureSignalStore(userId: bobUid, storage: bobKv);

    final aliceId = generateIdentityKeyPair();
    final bobId = generateIdentityKeyPair();
    final aliceReg = generateRegistrationId(false);
    final bobReg = generateRegistrationId(false);
    final aliceSigned = generateSignedPreKey(aliceId, 1);
    final bobSigned = generateSignedPreKey(bobId, 1);
    final alicePreKeys = generatePreKeys(1, 5);
    final bobPreKeys = generatePreKeys(1, 5);

    await aliceStore.initializeFresh(
      identityKeyPair: aliceId,
      registrationId: aliceReg,
      initialSignedPreKey: aliceSigned,
      initialPreKeys: alicePreKeys,
      signalDeviceId: 101,
    );
    await aliceStore.setDeviceUuid(aliceDevUuid);

    await bobStore.initializeFresh(
      identityKeyPair: bobId,
      registrationId: bobReg,
      initialSignedPreKey: bobSigned,
      initialPreKeys: bobPreKeys,
      signalDeviceId: 202,
    );
    await bobStore.setDeviceUuid(bobDevUuid);

    // Public-only DB directory simulation (like `devices` + `one_time_prekeys`).
    final bobPublicPayload = DeviceKeyService.buildPublicDevicePayload(
      userId: bobUid,
      signalDeviceId: 202,
      deviceName: 'Bob Web',
      platform: 'web',
      registrationId: bobReg,
      identityKeyPair: bobId,
      signedPreKey: bobSigned,
    );
    final bobPublicPreKeys = List<Map<String, dynamic>>.of(
      DeviceKeyService.buildPublicPreKeyRows(
        userId: bobUid,
        deviceUuid: bobDevUuid,
        preKeys: bobPreKeys,
      ),
    );

    final alicePublicPayload = DeviceKeyService.buildPublicDevicePayload(
      userId: aliceUid,
      signalDeviceId: 101,
      deviceName: 'Alice Android',
      platform: 'android',
      registrationId: aliceReg,
      identityKeyPair: aliceId,
      signedPreKey: aliceSigned,
    );
    final alicePublicPreKeys = List<Map<String, dynamic>>.of(
      DeviceKeyService.buildPublicPreKeyRows(
        userId: aliceUid,
        deviceUuid: aliceDevUuid,
        preKeys: alicePreKeys,
      ),
    );

    final fakeSupabase = SupabaseClient(
      'https://example.supabase.co',
      'anon',
      authOptions: const AuthClientOptions(autoRefreshToken: false),
    );
    addTearDown(fakeSupabase.dispose);

    final aliceSignal = SignalProtocolService(
      fakeSupabase,
      bundleFetcher: (targetDevUuid) async {
        expect(targetDevUuid, bobDevUuid);
        final popped = bobPublicPreKeys.removeAt(0);
        return ClaimedPreKeyBundleData(
          deviceUuid: bobDevUuid,
          userId: bobUid,
          signalDeviceId: bobPublicPayload['signal_device_id'] as int,
          registrationId: bobPublicPayload['registration_id'] as int,
          identityKeyPubBase64: bobPublicPayload['identity_key_pub'] as String,
          signedPreKeyId: bobPublicPayload['signed_prekey_id'] as int,
          signedPreKeyPubBase64: bobPublicPayload['signed_prekey_pub'] as String,
          signedPreKeySigBase64: bobPublicPayload['signed_prekey_sig'] as String,
          oneTimePreKeyId: popped['key_id'] as int,
          oneTimePreKeyPubBase64: popped['public_key'] as String,
        );
      },
    );

    final bobSignal = SignalProtocolService(
      fakeSupabase,
      bundleFetcher: (targetDevUuid) async {
        expect(targetDevUuid, aliceDevUuid);
        final popped = alicePublicPreKeys.removeAt(0);
        return ClaimedPreKeyBundleData(
          deviceUuid: aliceDevUuid,
          userId: aliceUid,
          signalDeviceId: alicePublicPayload['signal_device_id'] as int,
          registrationId: alicePublicPayload['registration_id'] as int,
          identityKeyPubBase64: alicePublicPayload['identity_key_pub'] as String,
          signedPreKeyId: alicePublicPayload['signed_prekey_id'] as int,
          signedPreKeyPubBase64:
              alicePublicPayload['signed_prekey_pub'] as String,
          signedPreKeySigBase64:
              alicePublicPayload['signed_prekey_sig'] as String,
          oneTimePreKeyId: popped['key_id'] as int,
          oneTimePreKeyPubBase64: popped['public_key'] as String,
        );
      },
    );

    // Simulated Postgres `message_ciphertexts` table.
    final dbMessageCiphertexts = <Map<String, dynamic>>[];

    const msg1Plain = 'Secret meeting at 4pm';
    final msg1Time = DateTime.utc(2026, 12, 18, 0, 10, 0);
    final env1List = await aliceSignal.encryptTextMessage(
      store: aliceStore,
      targets: const [
        RemoteDeviceTarget(
          deviceUuid: bobDevUuid,
          userId: bobUid,
          signalDeviceId: 202,
        ),
      ],
      text: msg1Plain,
      sentAt: msg1Time,
    );
    expect(env1List.length, 1);
    final env1 = env1List.first;

    // Store row in simulated DB table (`message_ciphertexts`).
    final dbRow1 = {
      'id': 'row-1',
      'message_id': 'msg-1',
      'conversation_id': convId,
      'sender_id': aliceUid,
      'sender_device_uuid': aliceDevUuid,
      'recipient_user_id': env1.recipientUserId,
      'recipient_device_uuid': env1.recipientDeviceUuid,
      'protocol_type': env1.protocolType,
      'ciphertext': env1.ciphertextBase64,
      'created_at': msg1Time.toIso8601String(),
    };
    dbMessageCiphertexts.add(dbRow1);

    // Verify DB contains ONLY ciphertext (no plaintext substring anywhere).
    final dbRowJson = jsonEncode(dbRow1);
    expect(dbRowJson.contains(msg1Plain), isFalse);
    expect(dbRowJson.contains('Secret'), isFalse);
    expect(dbRowJson.contains('meeting'), isFalse);
    expect(env1.protocolType, 'prekey');

    // Alice saves her own sent message in her encrypted local cache.
    final aliceCache = LocalMessageCache(userId: aliceUid, storage: aliceKv);
    await aliceCache.saveMessage(
      DecryptedMessage(
        messageId: 'msg-1',
        conversationId: convId,
        senderId: aliceUid,
        senderDeviceUuid: aliceDevUuid,
        body: msg1Plain,
        createdAt: msg1Time.toLocal(),
        isMine: true,
        protocolType: env1.protocolType,
      ),
    );

    // Bob receives DB row and decrypts on his device.
    final bobPlain1 = await bobSignal.decryptTextMessage(
      store: bobStore,
      senderUserId: aliceUid,
      senderSignalDeviceId: 101,
      protocolType: dbRow1['protocol_type'] as String,
      ciphertextBase64: dbRow1['ciphertext'] as String,
    );
    expect(bobPlain1, msg1Plain);

    final bobCache = LocalMessageCache(userId: bobUid, storage: bobKv);
    await bobCache.saveMessage(
      DecryptedMessage(
        messageId: 'msg-1',
        conversationId: convId,
        senderId: aliceUid,
        senderDeviceUuid: aliceDevUuid,
        body: bobPlain1,
        createdAt: msg1Time.toLocal(),
        isMine: false,
        protocolType: env1.protocolType,
      ),
    );

    // Bob replies using Double Ratchet (now upgrades to `whisper` message).
    const msg2Plain = 'Got it, see you then!';
    final msg2Time = DateTime.utc(2026, 12, 18, 0, 11, 0);
    final env2List = await bobSignal.encryptTextMessage(
      store: bobStore,
      targets: const [
        RemoteDeviceTarget(
          deviceUuid: aliceDevUuid,
          userId: aliceUid,
          signalDeviceId: 101,
        ),
      ],
      text: msg2Plain,
      sentAt: msg2Time,
    );
    final env2 = env2List.first;
    expect(env2.protocolType, 'whisper');

    final dbRow2 = {
      'id': 'row-2',
      'message_id': 'msg-2',
      'conversation_id': convId,
      'sender_id': bobUid,
      'sender_device_uuid': bobDevUuid,
      'recipient_user_id': env2.recipientUserId,
      'recipient_device_uuid': env2.recipientDeviceUuid,
      'protocol_type': env2.protocolType,
      'ciphertext': env2.ciphertextBase64,
      'created_at': msg2Time.toIso8601String(),
    };
    dbMessageCiphertexts.add(dbRow2);

    expect(jsonEncode(dbRow2).contains(msg2Plain), isFalse);
    expect(jsonEncode(dbRow2).contains('Got it'), isFalse);

    // Alice decrypts Bob's reply.
    final alicePlain2 = await aliceSignal.decryptTextMessage(
      store: aliceStore,
      senderUserId: bobUid,
      senderSignalDeviceId: 202,
      protocolType: dbRow2['protocol_type'] as String,
      ciphertextBase64: dbRow2['ciphertext'] as String,
    );
    expect(alicePlain2, msg2Plain);

    await aliceCache.saveMessage(
      DecryptedMessage(
        messageId: 'msg-2',
        conversationId: convId,
        senderId: bobUid,
        senderDeviceUuid: bobDevUuid,
        body: alicePlain2,
        createdAt: msg2Time.toLocal(),
        isMine: false,
        protocolType: env2.protocolType,
      ),
    );
    await bobCache.saveMessage(
      DecryptedMessage(
        messageId: 'msg-2',
        conversationId: convId,
        senderId: bobUid,
        senderDeviceUuid: bobDevUuid,
        body: msg2Plain,
        createdAt: msg2Time.toLocal(),
        isMine: true,
        protocolType: env2.protocolType,
      ),
    );

    // Simulate app reload: fresh LocalMessageCache instances recover history & previews.
    final aliceReloadedCache =
        LocalMessageCache(userId: aliceUid, storage: aliceKv);
    final bobReloadedCache =
        LocalMessageCache(userId: bobUid, storage: bobKv);

    final aliceMsgs = await aliceReloadedCache.loadMessages(convId);
    final bobMsgs = await bobReloadedCache.loadMessages(convId);
    expect(aliceMsgs.map((m) => m.body).toList(), [msg1Plain, msg2Plain]);
    expect(bobMsgs.map((m) => m.body).toList(), [msg1Plain, msg2Plain]);

    final alicePreviews = await aliceReloadedCache.loadPreviews();
    expect(alicePreviews[convId]?.lastMessageText, msg2Plain);

    // Test encrypted edit, reaction, delete, delivery ticks, unread count, and on-device search.
    await aliceReloadedCache.updateDeliveryStatus(
      convId,
      'msg-1',
      MessageDeliveryStatus.read,
    );
    expect(
      (await aliceReloadedCache.loadMessages(convId)).first.deliveryStatus,
      MessageDeliveryStatus.read,
    );

    final editTime = DateTime.utc(2026, 12, 18, 0, 12, 0);
    final editEnvelopes = await aliceSignal.encryptPayload(
      store: aliceStore,
      targets: const [
        RemoteDeviceTarget(
          deviceUuid: bobDevUuid,
          userId: bobUid,
          signalDeviceId: 202,
        ),
      ],
      payload: {
        'v': 1,
        'type': 'edit',
        'targetMessageId': 'msg-1',
        'newText': 'Secret meeting moved to 5pm',
        'editedAt': editTime.toIso8601String(),
      },
    );
    expect(
      editEnvelopes.first.ciphertextBase64.contains('5pm'),
      isFalse,
    );
    final decryptedEdit = await bobSignal.decryptPayload(
      store: bobStore,
      conversationId: convId,
      senderUserId: aliceUid,
      senderSignalDeviceId: 101,
      protocolType: editEnvelopes.first.protocolType,
      ciphertextBase64: editEnvelopes.first.ciphertextBase64,
    );
    await bobReloadedCache.applyEdit(
      conversationId: convId,
      targetMessageId: decryptedEdit.targetMessageId!,
      actorUserId: aliceUid,
      newText: decryptedEdit.newText!,
      editedAt: decryptedEdit.editedAt!,
      controlMessageId: 'ctrl-edit-1',
    );
    await bobReloadedCache.applyReaction(
      conversationId: convId,
      targetMessageId: 'msg-1',
      reactorUserId: aliceUid,
      emoji: '👍',
      action: 'add',
      controlMessageId: 'ctrl-react-1',
    );

    final searchMatches =
        await bobReloadedCache.searchInConversation(convId, '5pm');
    expect(searchMatches.length, 1);
    expect(searchMatches.first.isEdited, isTrue);
    expect(searchMatches.first.reactions['👍'], [aliceUid]);

    await bobReloadedCache.applyDelete(
      conversationId: convId,
      targetMessageId: 'msg-1',
      actorUserId: aliceUid,
      controlMessageId: 'ctrl-del-1',
    );
    final afterDelete = await bobReloadedCache.loadMessages(convId);
    expect(afterDelete.first.isDeleted, isTrue);
    expect(afterDelete.first.body, 'This message was deleted');
    expect(await bobReloadedCache.searchInConversation(convId, '5pm'), isEmpty);
  });

  test('formatLastSeen formats recent and older timestamps cleanly', () {
    final now = DateTime(2026, 12, 18, 12, 0);
    expect(
      formatLastSeen(DateTime(2026, 12, 18, 11, 59, 30), now: now),
      'Last seen just now',
    );
    expect(
      formatLastSeen(DateTime(2026, 12, 18, 11, 45), now: now),
      'Last seen 15m ago',
    );
    expect(
      formatLastSeen(DateTime(2026, 12, 17, 21, 5), now: now),
      'Last seen yesterday at 21:05',
    );
  });

  testWidgets('ConversationListScreen and ChatScreen render previews, unread badge, ticks, and on-device search',
      (WidgetTester tester) async {
    final now = DateTime(2026, 12, 18, 0, 15);
    final peer = UserProfile(
      id: 'bob-uid',
      username: 'bob_sec',
      displayName: 'Bob',
      bio: 'Security',
      createdAt: now,
    );
    final conv = ConversationSummary(
      conversationId: 'conv-1',
      isGroup: false,
      title: 'Bob',
      peerProfile: peer,
      createdAt: now,
      lastMessagePreview: 'Secret meeting at 4pm',
      lastMessageAt: now,
      lastMessageIsMine: false,
      unreadCount: 2,
    );
    final msgRepo = _FakeMessageRepo([
      DecryptedMessage(
        messageId: 'msg-1',
        conversationId: 'conv-1',
        senderId: 'bob-uid',
        senderDeviceUuid: 'bob-dev',
        body: 'Secret meeting at 4pm',
        createdAt: now,
        isMine: false,
      ),
    ]);
    final convRepo = _FakeConversationRepo([conv]);
    final profileRepo = _FakeProfileRepo();

    await tester.pumpWidget(
      MaterialApp(
        home: ConversationListScreen(
          conversationRepository: convRepo,
          messageRepository: msgRepo,
          profileRepository: profileRepo,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Bob'), findsOneWidget);
    expect(find.text('2'), findsOneWidget);
    expect(find.text('Secret meeting at 4pm'), findsOneWidget);
    expect(find.text(formatConversationTime(now)), findsOneWidget);

    await tester.tap(find.text('Bob'));
    await tester.pumpAndSettle();

    expect(find.text('Secret meeting at 4pm'), findsOneWidget);
    expect(find.text(formatClockTime(now)), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'See you at 4!');
    await tester.tap(find.byIcon(Icons.send));
    await tester.pumpAndSettle();

    expect(msgRepo.lastSentText, 'See you at 4!');
    expect(find.text('See you at 4!'), findsOneWidget);
    expect(find.byIcon(Icons.check), findsOneWidget);

    // On-device message search inside ChatScreen.
    await tester.tap(find.byIcon(Icons.search));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextField, 'Search encrypted cache on device...'),
      'meeting',
    );
    await tester.pumpAndSettle();
    expect(find.text('1/1'), findsOneWidget);
  });
}
