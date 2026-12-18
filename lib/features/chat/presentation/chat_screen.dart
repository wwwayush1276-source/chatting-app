import 'dart:async';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/errors/app_failure.dart';
import '../../../core/supabase/supabase_client.dart';
import '../../../core/utils/time_format.dart';
import '../../calls/data/call_signaling_repository.dart';
import '../../calls/data/turn_service.dart';
import '../../calls/data/webrtc_call_controller.dart';
import '../../calls/domain/call_record.dart';
import '../../calls/presentation/active_call_screen.dart';
import '../../conversations/data/conversation_repository.dart';
import '../../conversations/domain/conversation_summary.dart';
import '../../conversations/presentation/group_avatar.dart';
import '../../conversations/presentation/group_settings_screen.dart';
import '../../crypto/data/key_verification_service.dart';
import '../../crypto/presentation/safety_number_screen.dart';
import '../../media/data/encrypted_media_repository.dart';
import '../../presence/data/presence_repository.dart';
import '../../profile/data/profile_repository.dart';
import '../../profile/presentation/profile_avatar.dart';
import '../../settings/data/safety_repository.dart';
import '../data/message_repository.dart';
import '../data/outbox_sync_service.dart';
import '../domain/decrypted_message.dart';
import '../domain/raw_ciphertext_record.dart';
import 'widgets/message_bubble.dart';

class ChatScreen extends StatefulWidget {
  const ChatScreen({
    super.key,
    required this.conversation,
    required this.messageRepository,
    required this.profileRepository,
    this.conversationRepository,
    this.presenceRepository,
    this.mediaRepository,
    this.outboxSyncService,
    this.safetyRepository,
    this.keyVerificationService,
    this.callController,
    this.callSignalingRepository,
  });

  final ConversationSummary conversation;
  final MessageRepository messageRepository;
  final ProfileRepository profileRepository;
  final ConversationRepository? conversationRepository;
  final PresenceRepository? presenceRepository;
  final EncryptedMediaRepository? mediaRepository;
  final OutboxSyncService? outboxSyncService;
  final SafetyRepository? safetyRepository;
  final KeyVerificationService? keyVerificationService;
  final WebRtcCallController? callController;
  final CallSignalingRepository? callSignalingRepository;

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  final _textController = TextEditingController();
  final _searchController = TextEditingController();
  final _scrollController = ScrollController();

  late ConversationSummary _conversation;
  EncryptedMediaRepository? _resolvedMediaRepo;
  SafetyRepository? _resolvedSafetyRepo;
  KeyVerificationService? _resolvedKeyVerification;
  CallSignalingRepository? _resolvedCallSignaling;
  WebRtcCallController? _resolvedCallController;
  bool _ownsCallController = false;
  List<CallRecord> _callRecords = const [];
  BlockStatus _blockStatus = const BlockStatus(
    iBlockedPeer: false,
    peerBlockedMe: false,
  );
  PeerSafetyState? _peerSafetyState;
  Map<String, String> _memberNamesByUserId = const {};
  List<DecryptedMessage> _messages = const [];
  bool _loading = true;
  bool _sending = false;
  String? _errorMessage;

  RealtimeChannel? _channel;
  StreamSubscription<Set<String>>? _presenceSub;
  StreamSubscription<String>? _outboxSub;
  bool _peerOnline = false;
  DateTime? _peerLastSeen;
  bool _peerTyping = false;
  Timer? _peerTypingExpiry;
  Timer? _typingDebounce;
  DateTime? _lastTypingSentAt;

  DecryptedMessage? _replyingTo;
  DecryptedMessage? _editingMessage;

  bool _searchMode = false;
  List<int> _searchMatchIndices = const [];
  int _activeMatchCursor = 0;

  static const _quickEmojis = ['👍', '❤️', '😂', '😮', '😢', '🙏'];

  @override
  void initState() {
    super.initState();
    _conversation = widget.conversation;
    _resolvedMediaRepo = widget.mediaRepository ??
        (SupabaseBootstrap.isInitialized
            ? EncryptedMediaRepository(SupabaseBootstrap.client)
            : null);
    _resolvedSafetyRepo = widget.safetyRepository ??
        (SupabaseBootstrap.isInitialized
            ? SafetyRepository(SupabaseBootstrap.client)
            : null);
    _resolvedKeyVerification = widget.keyVerificationService ??
        (SupabaseBootstrap.isInitialized
            ? KeyVerificationService(SupabaseBootstrap.client)
            : null);
    _resolvedCallSignaling = widget.callSignalingRepository ??
        (SupabaseBootstrap.isInitialized
            ? CallSignalingRepository(
                SupabaseBootstrap.client,
                keyVerificationService: _resolvedKeyVerification,
              )
            : null);
    if (widget.callController != null) {
      _resolvedCallController = widget.callController;
    } else if (_resolvedCallSignaling != null && SupabaseBootstrap.isInitialized) {
      _resolvedCallController = WebRtcCallController(
        signalingRepository: _resolvedCallSignaling!,
        turnService: TurnService(SupabaseBootstrap.client),
      );
      _ownsCallController = true;
    }
    _outboxSub = widget.outboxSyncService?.conversationFlushedStream.listen(
      (convId) async {
        if (convId != _conversation.conversationId || !mounted) return;
        final updated = await widget.messageRepository
            .loadCachedMessages(_conversation.conversationId);
        if (!mounted) return;
        setState(() {
          _messages = updated;
          _recomputeSearchMatches();
        });
      },
    );
    _initPresence();
    _initGroupMembers();
    _initSafetyAndBlock();
    _loadCallRecords();
    _initChat();
  }

  Future<void> _loadCallRecords() async {
    final repo = _resolvedCallSignaling;
    if (_conversation.isGroup || repo == null) return;
    final calls = await repo.listCallsForConversation(_conversation.conversationId);
    if (mounted) {
      setState(() => _callRecords = calls);
    }
  }

  Future<void> _startCall(CallType type) async {
    final peer = _conversation.peerProfile;
    final ctrl = _resolvedCallController;
    if (_conversation.isGroup || peer == null || ctrl == null) return;
    if (_blockStatus.isEitherBlocked) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Cannot call a blocked user.')),
      );
      return;
    }
    if (ctrl.isBusy) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('You are already in a call.')),
      );
      return;
    }

    unawaited(
      ctrl.startOutgoingCall(
        conversationId: _conversation.conversationId,
        peer: peer,
        type: type,
      ),
    );
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => ActiveCallScreen(
          controller: ctrl,
          profileRepository: widget.profileRepository,
          keyVerificationService: _resolvedKeyVerification,
        ),
      ),
    );
    await _loadCallRecords();
  }

  Future<void> _initSafetyAndBlock() async {
    final peer = _conversation.peerProfile;
    if (_conversation.isGroup || peer == null) return;

    final safetyRepo = _resolvedSafetyRepo;
    if (safetyRepo != null) {
      try {
        final block = await safetyRepo.getBlockStatus(peer.id);
        if (mounted) {
          setState(() => _blockStatus = block);
        }
      } catch (_) {}
    }

    final verifier = _resolvedKeyVerification;
    if (verifier != null) {
      try {
        final safety = await verifier.inspectPeerSafety(peer.id);
        if (mounted) {
          setState(() => _peerSafetyState = safety);
        }
      } catch (_) {}
    }
  }

  Future<void> _openSafetyNumber() async {
    final peer = _conversation.peerProfile;
    final verifier = _resolvedKeyVerification;
    if (_conversation.isGroup || peer == null || verifier == null) return;

    final updated = await Navigator.of(context).push<PeerSafetyState>(
      MaterialPageRoute(
        builder: (_) => SafetyNumberScreen(
          peer: peer,
          keyVerificationService: verifier,
          initialState: _peerSafetyState,
        ),
      ),
    );
    if (updated != null && mounted) {
      setState(() => _peerSafetyState = updated);
    }
  }

  Future<void> _toggleBlockPeer() async {
    final peer = _conversation.peerProfile;
    final safetyRepo = _resolvedSafetyRepo;
    if (peer == null || safetyRepo == null) return;

    final blocking = !_blockStatus.iBlockedPeer;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          blocking ? 'Block @${peer.username}?' : 'Unblock @${peer.username}?',
        ),
        content: Text(
          blocking
              ? 'They will not be able to send encrypted messages to you, and you will not be able to send messages until you unblock them.'
              : 'You and @${peer.username} will be able to exchange encrypted messages again.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(blocking ? 'Block' : 'Unblock'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    try {
      if (blocking) {
        await safetyRepo.blockUser(peer.id);
      } else {
        await safetyRepo.unblockUser(peer.id);
      }
      final updated = await safetyRepo.getBlockStatus(peer.id);
      if (!mounted) return;
      setState(() => _blockStatus = updated);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            blocking
                ? '@${peer.username} blocked.'
                : '@${peer.username} unblocked.',
          ),
        ),
      );
    } on AppFailure catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.message)),
      );
    }
  }

  Future<void> _showReportDialog() async {
    final peer = _conversation.peerProfile;
    final safetyRepo = _resolvedSafetyRepo;
    if (peer == null || safetyRepo == null) return;

    var selectedReason = SafetyRepository.reportReasons.first;
    final detailsController = TextEditingController();

    final submit = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text('Report @${peer.username}'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'Reports do not expose your encrypted message plaintext to the server unless you include notes below.',
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                initialValue: selectedReason,
                decoration: const InputDecoration(
                  labelText: 'Reason',
                  border: OutlineInputBorder(),
                ),
                items: SafetyRepository.reportReasons
                    .map(
                      (r) => DropdownMenuItem(
                        value: r,
                        child: Text(r[0].toUpperCase() + r.substring(1)),
                      ),
                    )
                    .toList(growable: false),
                onChanged: (v) {
                  if (v != null) {
                    setDialogState(() => selectedReason = v);
                  }
                },
              ),
              const SizedBox(height: 12),
              TextField(
                controller: detailsController,
                maxLines: 3,
                maxLength: 1000,
                decoration: const InputDecoration(
                  labelText: 'Additional details (optional)',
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
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('Submit Report'),
            ),
          ],
        ),
      ),
    );
    final details = detailsController.text.trim();
    detailsController.dispose();

    if (submit != true || !mounted) return;
    try {
      await safetyRepo.reportUser(
        reportedUserId: peer.id,
        reason: selectedReason,
        details: details,
        conversationId: _conversation.conversationId,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Report submitted. Thank you for helping keep chat safe.'),
        ),
      );
    } on AppFailure catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.message)),
      );
    }
  }

  Future<void> _initGroupMembers() async {
    final convRepo = widget.conversationRepository;
    if (!_conversation.isGroup || convRepo == null) return;
    try {
      final members =
          await convRepo.listGroupMembers(_conversation.conversationId);
      if (!mounted) return;
      setState(() {
        _memberNamesByUserId = {
          for (final m in members) m.userId: m.profile.displayName,
        };
      });
    } catch (_) {}
  }

  Future<void> _openGroupSettings() async {
    final convRepo = widget.conversationRepository;
    if (convRepo == null) return;
    final result = await Navigator.of(context).push<GroupSettingsResult>(
      MaterialPageRoute(
        builder: (_) => GroupSettingsScreen(
          conversation: _conversation,
          conversationRepository: convRepo,
          profileRepository: widget.profileRepository,
        ),
      ),
    );
    if (!mounted) return;
    if (result?.leftGroup == true) {
      Navigator.of(context).pop();
      return;
    }
    if (result?.updatedSummary != null) {
      setState(() => _conversation = result!.updatedSummary!);
    }
    await _initGroupMembers();
  }

  @override
  void dispose() {
    _outboxSub?.cancel();
    _peerTypingExpiry?.cancel();
    _typingDebounce?.cancel();
    _presenceSub?.cancel();
    final channel = _channel;
    _channel = null;
    if (channel != null) {
      widget.messageRepository.sendTypingSignal(channel, false);
      widget.messageRepository.unsubscribeChannel(channel);
    }
    if (_ownsCallController) {
      _resolvedCallController?.dispose();
    }
    _textController.dispose();
    _searchController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _initPresence() {
    final peer = _conversation.peerProfile;
    final presence = widget.presenceRepository;
    if (_conversation.isGroup || peer == null || presence == null) return;

    _peerOnline = presence.isOnline(peer.id);
    _peerLastSeen = peer.lastSeenAt;

    _presenceSub = presence.onlineUserIdsStream.listen((onlineIds) {
      if (!mounted) return;
      final nowOnline = onlineIds.contains(peer.id);
      if (nowOnline != _peerOnline) {
        setState(() => _peerOnline = nowOnline);
        if (!nowOnline) {
          presence.fetchLastSeen(peer.id).then((dt) {
            if (mounted && dt != null) {
              setState(() => _peerLastSeen = dt);
            }
          });
        }
      }
    });

    if (!_peerOnline) {
      presence.fetchLastSeen(peer.id).then((dt) {
        if (mounted && dt != null) {
          setState(() => _peerLastSeen = dt);
        }
      });
    }
  }

  Future<void> _initChat() async {
    try {
      final cached = await widget.messageRepository
          .loadCachedMessages(widget.conversation.conversationId);
      if (!mounted) return;
      if (cached.isNotEmpty) {
        setState(() {
          _messages = cached;
          _loading = false;
        });
        _scrollToBottom();
      }

      _channel = widget.messageRepository.subscribeToConversation(
        conversationId: widget.conversation.conversationId,
        onUpdated: (updated) {
          if (!mounted) return;
          setState(() {
            _messages = updated;
            _recomputeSearchMatches();
          });
          widget.messageRepository
              .markConversationRead(widget.conversation.conversationId);
          _scrollToBottom();
        },
        onPeerTyping: (isTyping) {
          if (!mounted) return;
          _peerTypingExpiry?.cancel();
          setState(() => _peerTyping = isTyping);
          if (isTyping) {
            _peerTypingExpiry = Timer(const Duration(seconds: 4), () {
              if (mounted) setState(() => _peerTyping = false);
            });
          }
        },
        onError: (err) {
          if (!mounted) return;
          setState(() => _errorMessage = err);
        },
      );

      final synced = await widget.messageRepository
          .syncConversationMessages(widget.conversation.conversationId);
      await widget.messageRepository
          .markConversationRead(widget.conversation.conversationId);
      if (!mounted) return;
      setState(() {
        _messages = synced;
        _loading = false;
        _recomputeSearchMatches();
      });
      _scrollToBottom();
    } on AppFailure catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _errorMessage = e.message;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _errorMessage = 'Failed to load chat: $e';
      });
    }
  }

  void _onComposerChanged(String value) {
    final hasText = value.trim().isNotEmpty;
    final now = DateTime.now();

    if (!hasText) {
      _typingDebounce?.cancel();
      widget.messageRepository.sendTypingSignal(_channel, false);
      return;
    }

    if (_lastTypingSentAt == null ||
        now.difference(_lastTypingSentAt!) > const Duration(seconds: 2)) {
      _lastTypingSentAt = now;
      widget.messageRepository.sendTypingSignal(_channel, true);
    }

    _typingDebounce?.cancel();
    _typingDebounce = Timer(const Duration(seconds: 3), () {
      widget.messageRepository.sendTypingSignal(_channel, false);
    });
  }

  Future<void> _sendOrSaveEdit() async {
    final text = _textController.text.trim();
    if (text.isEmpty || _sending) return;

    _typingDebounce?.cancel();
    widget.messageRepository.sendTypingSignal(_channel, false);

    final editing = _editingMessage;
    final replying = _replyingTo;

    setState(() {
      _sending = true;
      _errorMessage = null;
    });
    _textController.clear();

    try {
      List<DecryptedMessage> updated;
      if (editing != null) {
        updated = await widget.messageRepository.editMessage(
          conversationId: widget.conversation.conversationId,
          targetMessageId: editing.messageId,
          newText: text,
        );
      } else {
        updated = await widget.messageRepository.sendTextMessage(
          conversationId: widget.conversation.conversationId,
          text: text,
          replyToMessageId: replying?.messageId,
          replyToSnippet: replying != null
              ? (replying.body.length > 90
                  ? '${replying.body.substring(0, 90)}...'
                  : replying.body)
              : null,
          replyToSenderId: replying?.senderId,
        );
      }

      if (!mounted) return;
      setState(() {
        _messages = updated;
        _editingMessage = null;
        _replyingTo = null;
        _recomputeSearchMatches();
      });
      if (editing == null) _scrollToBottom();
    } on AppFailure catch (e) {
      if (!mounted) return;
      _textController.text = text;
      setState(() => _errorMessage = e.message);
    } catch (e) {
      if (!mounted) return;
      _textController.text = text;
      setState(() => _errorMessage = 'Send failed: $e');
    } finally {
      if (mounted) {
        setState(() => _sending = false);
      }
    }
  }

  Future<void> _toggleReaction(DecryptedMessage msg, String emoji) async {
    try {
      final updated = await widget.messageRepository.toggleReaction(
        conversationId: widget.conversation.conversationId,
        targetMessageId: msg.messageId,
        emoji: emoji,
      );
      if (!mounted) return;
      setState(() => _messages = updated);
    } on AppFailure catch (e) {
      if (!mounted) return;
      setState(() => _errorMessage = e.message);
    }
  }

  Future<void> _deleteMessage(
    DecryptedMessage msg, {
    required bool forEveryone,
  }) async {
    try {
      final updated = forEveryone
          ? await widget.messageRepository.deleteMessageForEveryone(
              conversationId: widget.conversation.conversationId,
              targetMessageId: msg.messageId,
            )
          : await widget.messageRepository.deleteMessageForMe(
              conversationId: widget.conversation.conversationId,
              targetMessageId: msg.messageId,
            );
      if (!mounted) return;
      setState(() {
        _messages = updated;
        _recomputeSearchMatches();
      });
    } on AppFailure catch (e) {
      if (!mounted) return;
      setState(() => _errorMessage = e.message);
    }
  }

  void _showMessageActions(DecryptedMessage msg) {
    if (msg.isDeleted) return;
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheetCtx) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Wrap(
                  spacing: 8,
                  children: _quickEmojis.map((emoji) {
                    return ActionChip(
                      label: Text(emoji, style: const TextStyle(fontSize: 18)),
                      onPressed: () {
                        Navigator.of(sheetCtx).pop();
                        _toggleReaction(msg, emoji);
                      },
                    );
                  }).toList(growable: false),
                ),
                const SizedBox(height: 8),
                const Divider(),
                if (msg.isMine &&
                    (msg.deliveryStatus == MessageDeliveryStatus.queued ||
                        msg.deliveryStatus == MessageDeliveryStatus.failed) &&
                    widget.outboxSyncService != null)
                  ListTile(
                    leading: const Icon(Icons.refresh),
                    title: const Text('Retry send now'),
                    onTap: () async {
                      Navigator.of(sheetCtx).pop();
                      await widget.outboxSyncService!.retryNow(
                        conversationId: _conversation.conversationId,
                        localMessageId: msg.messageId,
                      );
                      if (!mounted) return;
                      final reloaded = await widget.messageRepository
                          .loadCachedMessages(_conversation.conversationId);
                      if (mounted) setState(() => _messages = reloaded);
                    },
                  ),
                ListTile(
                  leading: const Icon(Icons.reply),
                  title: const Text('Reply'),
                  onTap: () {
                    Navigator.of(sheetCtx).pop();
                    setState(() {
                      _editingMessage = null;
                      _replyingTo = msg;
                    });
                  },
                ),
                if (msg.isMine)
                  ListTile(
                    leading: const Icon(Icons.edit_outlined),
                    title: const Text('Edit'),
                    onTap: () {
                      Navigator.of(sheetCtx).pop();
                      setState(() {
                        _replyingTo = null;
                        _editingMessage = msg;
                        _textController.text = msg.body;
                      });
                    },
                  ),
                ListTile(
                  leading: const Icon(Icons.delete_outline),
                  title: const Text('Delete for me'),
                  onTap: () {
                    Navigator.of(sheetCtx).pop();
                    _deleteMessage(msg, forEveryone: false);
                  },
                ),
                if (msg.isMine)
                  ListTile(
                    leading: Icon(
                      Icons.delete_forever_outlined,
                      color: Theme.of(context).colorScheme.error,
                    ),
                    title: Text(
                      'Delete for everyone',
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                    onTap: () {
                      Navigator.of(sheetCtx).pop();
                      _deleteMessage(msg, forEveryone: true);
                    },
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  void _recomputeSearchMatches() {
    final q = _searchController.text.trim().toLowerCase();
    if (!_searchMode || q.isEmpty) {
      _searchMatchIndices = const [];
      _activeMatchCursor = 0;
      return;
    }
    final indices = <int>[];
    for (var i = 0; i < _messages.length; i++) {
      final m = _messages[i];
      if (!m.isDeleted && m.body.toLowerCase().contains(q)) {
        indices.add(i);
      }
    }
    _searchMatchIndices = indices;
    if (indices.isEmpty) {
      _activeMatchCursor = 0;
    } else if (_activeMatchCursor >= indices.length) {
      _activeMatchCursor = indices.length - 1;
    }
  }

  void _jumpToMatch(int delta) {
    if (_searchMatchIndices.isEmpty) return;
    setState(() {
      _activeMatchCursor =
          (_activeMatchCursor + delta) % _searchMatchIndices.length;
      if (_activeMatchCursor < 0) {
        _activeMatchCursor += _searchMatchIndices.length;
      }
    });
    final targetIdx = _searchMatchIndices[_activeMatchCursor];
    if (_scrollController.hasClients && _messages.isNotEmpty) {
      final ratio = targetIdx / (_messages.length.clamp(1, 10000));
      final offset = _scrollController.position.maxScrollExtent * ratio;
      _scrollController.animateTo(
        offset,
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOut,
      );
    }
  }

  Future<void> _pickAndSendAttachment() async {
    final mediaRepo = _resolvedMediaRepo;
    if (mediaRepo == null || _sending) return;

    final kind = await showModalBottomSheet<AttachmentKind>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.image_outlined),
              title: const Text('Image'),
              subtitle: const Text('JPG, PNG, WebP, GIF • Max 10 MB'),
              onTap: () => Navigator.of(ctx).pop(AttachmentKind.image),
            ),
            ListTile(
              leading: const Icon(Icons.videocam_outlined),
              title: const Text('Video'),
              subtitle: const Text('MP4, WebM, MOV • Max 25 MB'),
              onTap: () => Navigator.of(ctx).pop(AttachmentKind.video),
            ),
            ListTile(
              leading: const Icon(Icons.description_outlined),
              title: const Text('Document'),
              subtitle: const Text('PDF, TXT, Office, ZIP • Max 15 MB'),
              onTap: () => Navigator.of(ctx).pop(AttachmentKind.document),
            ),
          ],
        ),
      ),
    );
    if (kind == null || !mounted) return;

    try {
      final picked = await FilePicker.pickFile(
        type: switch (kind) {
          AttachmentKind.image => FileType.image,
          AttachmentKind.video => FileType.video,
          AttachmentKind.document => FileType.custom,
        },
        allowedExtensions: kind == AttachmentKind.document
            ? EncryptedMediaRepository.documentExtensions.toList()
            : null,
      );
      if (picked == null || !mounted) return;

      final bytes = await picked.readAsBytes();
      EncryptedMediaRepository.validateAttachment(
        kind: kind,
        fileName: picked.name,
        bytes: bytes,
      );
      if (!mounted) return;

      final caption = await _showAttachmentPreviewDialog(
        kind: kind,
        fileName: picked.name,
        bytes: bytes,
      );
      if (caption == null || !mounted) return;

      setState(() {
        _sending = true;
        _errorMessage = null;
      });

      final attachment = await mediaRepo.encryptAndUpload(
        conversationId: _conversation.conversationId,
        kind: kind,
        fileName: picked.name,
        plaintextBytes: bytes,
      );

      final replying = _replyingTo;
      final updated = await widget.messageRepository.sendAttachmentMessage(
        conversationId: _conversation.conversationId,
        attachment: attachment,
        caption: caption,
        replyToMessageId: replying?.messageId,
        replyToSnippet: replying?.previewText,
        replyToSenderId: replying?.senderId,
      );

      if (!mounted) return;
      setState(() {
        _messages = updated;
        _replyingTo = null;
        _recomputeSearchMatches();
      });
      _scrollToBottom();
    } on AppFailure catch (e) {
      if (!mounted) return;
      setState(() => _errorMessage = e.message);
    } catch (e) {
      if (!mounted) return;
      setState(() => _errorMessage = 'Attachment send failed: $e');
    } finally {
      if (mounted) {
        setState(() => _sending = false);
      }
    }
  }

  Future<String?> _showAttachmentPreviewDialog({
    required AttachmentKind kind,
    required String fileName,
    required Uint8List bytes,
  }) async {
    final captionController = TextEditingController();
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Encrypt & Send File'),
        content: SizedBox(
          width: 380,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (kind == AttachmentKind.image)
                ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 200),
                    child: Image.memory(bytes, fit: BoxFit.contain),
                  ),
                )
              else
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(
                    kind == AttachmentKind.video
                        ? Icons.videocam_outlined
                        : Icons.description_outlined,
                    size: 36,
                  ),
                  title: Text(fileName, overflow: TextOverflow.ellipsis),
                  subtitle: Text(
                    '${kind.name.toUpperCase()} • ${EncryptedMediaRepository.formatSize(bytes.length)}',
                  ),
                ),
              const SizedBox(height: 12),
              TextField(
                controller: captionController,
                decoration: const InputDecoration(
                  labelText: 'Optional encrypted caption',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'Encrypted on device with AES-256-GCM before upload; key is sent only inside Signal Protocol.',
                style: Theme.of(ctx).textTheme.bodySmall,
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton.icon(
            onPressed: () => Navigator.of(ctx).pop(captionController.text),
            icon: const Icon(Icons.lock_outline),
            label: const Text('Encrypt & Send'),
          ),
        ],
      ),
    );
    captionController.dispose();
    return result;
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scrollController.hasClients) return;
      _scrollController.animateTo(
        _scrollController.position.maxScrollExtent,
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOut,
      );
    });
  }

  Future<void> _inspectRawDbCiphertext() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) {
        return DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.72,
          maxChildSize: 0.92,
          builder: (context, scrollController) {
            return FutureBuilder<List<RawCiphertextRecord>>(
              future: widget.messageRepository.fetchRawCiphertextRows(
                widget.conversation.conversationId,
              ),
              builder: (context, snapshot) {
                final theme = Theme.of(context);
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Database Ciphertext Proof (message_ciphertexts)',
                            style: theme.textTheme.titleMedium,
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'Live query from Supabase Postgres showing only Base64 Signal envelopes for messages, edits, deletes, and reactions.',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const Divider(height: 1),
                    Expanded(
                      child: snapshot.connectionState == ConnectionState.waiting
                          ? const Center(child: CircularProgressIndicator())
                          : snapshot.hasError
                              ? Padding(
                                  padding: const EdgeInsets.all(20),
                                  child: Text(
                                    '${snapshot.error}',
                                    style: TextStyle(
                                      color: theme.colorScheme.error,
                                    ),
                                  ),
                                )
                              : (snapshot.data ?? const []).isEmpty
                                  ? const Center(
                                      child: Text(
                                        'No ciphertext rows stored for this chat yet.',
                                      ),
                                    )
                                  : ListView.separated(
                                      controller: scrollController,
                                      padding: const EdgeInsets.all(16),
                                      itemCount: snapshot.data!.length,
                                      separatorBuilder: (_, _) =>
                                          const SizedBox(height: 10),
                                      itemBuilder: (context, index) {
                                        final r = snapshot.data![index];
                                        return Container(
                                          padding: const EdgeInsets.all(12),
                                          decoration: BoxDecoration(
                                            color: theme.colorScheme
                                                .surfaceContainerHighest,
                                            borderRadius:
                                                BorderRadius.circular(8),
                                          ),
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Text(
                                                '${r.protocolType.toUpperCase()} • ${formatClockTime(r.createdAt)}',
                                                style: theme
                                                    .textTheme.labelMedium
                                                    ?.copyWith(
                                                  fontWeight: FontWeight.w700,
                                                ),
                                              ),
                                              const SizedBox(height: 4),
                                              SelectableText(
                                                'recipient_device: ${r.recipientDeviceUuid}\n'
                                                'read_at: ${r.readAt ?? 'unread'}\n'
                                                'ciphertext: ${r.ciphertext}',
                                                style: const TextStyle(
                                                  fontFamily: 'monospace',
                                                  fontSize: 12,
                                                ),
                                              ),
                                            ],
                                          ),
                                        );
                                      },
                                    ),
                    ),
                  ],
                );
              },
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final peer = _conversation.peerProfile;
    final currentUid = widget.messageRepository.currentUserId ?? '';
    final highlightedMsgIdx = _searchMatchIndices.isNotEmpty
        ? _searchMatchIndices[_activeMatchCursor]
        : -1;

    final statusText = _peerTyping
        ? 'typing...'
        : _conversation.isGroup
            ? '${_conversation.memberCount} members • Epoch #${_conversation.senderKeyEpoch}'
            : _peerOnline
                ? 'Online'
                : formatLastSeen(_peerLastSeen);

    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        title: Row(
          children: [
            if (_conversation.isGroup && widget.conversationRepository != null)
              GroupAvatar(
                conversationRepository: widget.conversationRepository!,
                title: _conversation.title,
                avatarPath: _conversation.avatarUrl,
                radius: 18,
              )
            else
              Stack(
                children: [
                  ProfileAvatar(
                    profileRepository: widget.profileRepository,
                    displayName: _conversation.title,
                    avatarPath: peer?.avatarUrl,
                    radius: 18,
                  ),
                  if (_peerOnline)
                    Positioned(
                      right: 0,
                      bottom: 0,
                      child: Container(
                        width: 10,
                        height: 10,
                        decoration: BoxDecoration(
                          color: Colors.green,
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: theme.colorScheme.surface,
                            width: 1.5,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          _conversation.title,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleMedium,
                        ),
                      ),
                      if (_peerSafetyState?.trustStatus ==
                          KeyTrustStatus.verified) ...[
                        const SizedBox(width: 4),
                        Icon(
                          Icons.verified_user,
                          size: 16,
                          color: theme.colorScheme.primary,
                        ),
                      ],
                    ],
                  ),
                  Text(
                    statusText,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: (_peerTyping || (!_conversation.isGroup && _peerOnline))
                          ? Colors.green
                          : theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        actions: [
          if (!_conversation.isGroup &&
              peer != null &&
              !_blockStatus.isEitherBlocked &&
              _resolvedCallController != null) ...[
            IconButton(
              tooltip: 'Audio call',
              onPressed: () => _startCall(CallType.audio),
              icon: const Icon(Icons.call_outlined),
            ),
            IconButton(
              tooltip: 'Video call',
              onPressed: () => _startCall(CallType.video),
              icon: const Icon(Icons.videocam_outlined),
            ),
          ],
          if (_conversation.isGroup && widget.conversationRepository != null)
            IconButton(
              tooltip: 'Group info & members',
              onPressed: _openGroupSettings,
              icon: const Icon(Icons.group_outlined),
            ),
          IconButton(
            tooltip: 'Search messages on device',
            onPressed: () {
              setState(() {
                _searchMode = !_searchMode;
                if (!_searchMode) _searchController.clear();
                _recomputeSearchMatches();
              });
            },
            icon: Icon(_searchMode ? Icons.search_off : Icons.search),
          ),
          IconButton(
            tooltip: 'Inspect raw database ciphertext',
            onPressed: _inspectRawDbCiphertext,
            icon: const Icon(Icons.data_object),
          ),
          if (!_conversation.isGroup && peer != null)
            PopupMenuButton<String>(
              tooltip: 'Security & Safety',
              onSelected: (action) {
                switch (action) {
                  case 'verify':
                    _openSafetyNumber();
                  case 'block':
                    _toggleBlockPeer();
                  case 'report':
                    _showReportDialog();
                }
              },
              itemBuilder: (context) => [
                if (_resolvedKeyVerification != null)
                  PopupMenuItem(
                    value: 'verify',
                    child: ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(
                        _peerSafetyState?.trustStatus == KeyTrustStatus.verified
                            ? Icons.verified_user
                            : Icons.verified_user_outlined,
                      ),
                      title: const Text('Verify safety number'),
                    ),
                  ),
                if (_resolvedSafetyRepo != null) ...[
                  PopupMenuItem(
                    value: 'block',
                    child: ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(
                        _blockStatus.iBlockedPeer
                            ? Icons.lock_open
                            : Icons.block,
                      ),
                      title: Text(
                        _blockStatus.iBlockedPeer
                            ? 'Unblock user'
                            : 'Block user',
                      ),
                    ),
                  ),
                  const PopupMenuItem(
                    value: 'report',
                    child: ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.flag_outlined),
                      title: Text('Report user'),
                    ),
                  ),
                ],
              ],
            ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            if (_searchMode)
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                color: theme.colorScheme.surfaceContainerHighest,
                child: Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _searchController,
                        autofocus: true,
                        onChanged: (_) => setState(_recomputeSearchMatches),
                        decoration: InputDecoration(
                          hintText: 'Search encrypted cache on device...',
                          isDense: true,
                          border: const OutlineInputBorder(),
                          suffixText: _searchController.text.trim().isEmpty
                              ? null
                              : _searchMatchIndices.isEmpty
                                  ? '0/0'
                                  : '${_activeMatchCursor + 1}/${_searchMatchIndices.length}',
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: 'Previous match',
                      onPressed: _searchMatchIndices.isEmpty
                          ? null
                          : () => _jumpToMatch(-1),
                      icon: const Icon(Icons.keyboard_arrow_up),
                    ),
                    IconButton(
                      tooltip: 'Next match',
                      onPressed: _searchMatchIndices.isEmpty
                          ? null
                          : () => _jumpToMatch(1),
                      icon: const Icon(Icons.keyboard_arrow_down),
                    ),
                  ],
                ),
              ),
            if (_peerSafetyState?.trustStatus == KeyTrustStatus.changed &&
                peer != null)
              MaterialBanner(
                backgroundColor: theme.colorScheme.errorContainer,
                leading: Icon(
                  Icons.warning_amber_rounded,
                  color: theme.colorScheme.onErrorContainer,
                ),
                content: Text(
                  'Your safety number with @${peer.username} changed. Their device key may have changed or been reinstalled.',
                  style: TextStyle(color: theme.colorScheme.onErrorContainer),
                ),
                actions: [
                  TextButton(
                    onPressed: _openSafetyNumber,
                    child: const Text('Verify'),
                  ),
                ],
              ),
            if (_errorMessage != null)
              Container(
                width: double.infinity,
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                color: theme.colorScheme.errorContainer,
                child: Text(
                  _errorMessage!,
                  style: TextStyle(color: theme.colorScheme.onErrorContainer),
                ),
              ),
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : (_messages.isEmpty && _callRecords.isEmpty)
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.all(24),
                            child: Text(
                              'Messages are encrypted end-to-end with Signal Protocol.\nSay hello!',
                              textAlign: TextAlign.center,
                              style: theme.textTheme.bodyMedium?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                        )
                      : Builder(
                          builder: (context) {
                            final timeline = _buildTimelineItems();
                            return ListView.builder(
                              controller: _scrollController,
                              padding: const EdgeInsets.symmetric(vertical: 12),
                              itemCount: timeline.length,
                              itemBuilder: (context, index) {
                                final item = timeline[index];
                                if (item.call != null) {
                                  final call = item.call!;
                                  final label = call.systemMessageText(
                                    myUserId: currentUid,
                                  );
                                  return Padding(
                                    padding: const EdgeInsets.symmetric(
                                      vertical: 6,
                                      horizontal: 16,
                                    ),
                                    child: Center(
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 12,
                                          vertical: 6,
                                        ),
                                        decoration: BoxDecoration(
                                          color: theme.colorScheme
                                              .surfaceContainerHighest,
                                          borderRadius:
                                              BorderRadius.circular(16),
                                        ),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Icon(
                                              call.type == CallType.video
                                                  ? Icons.videocam_outlined
                                                  : Icons.call_outlined,
                                              size: 14,
                                              color: (call.status ==
                                                          CallStatus.missed ||
                                                      call.status ==
                                                          CallStatus.declined ||
                                                      call.status ==
                                                          CallStatus.failed)
                                                  ? theme.colorScheme.error
                                                  : theme.colorScheme.primary,
                                            ),
                                            const SizedBox(width: 6),
                                            Text(
                                              '$label • ${formatClockTime(call.startedAt)}',
                                              style: theme.textTheme.labelSmall
                                                  ?.copyWith(
                                                color: theme.colorScheme
                                                    .onSurfaceVariant,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  );
                                }
                                final msg = item.message!;
                                final msgIndex = item.messageIndex!;
                                return MessageBubble(
                                  message: msg,
                                  currentUserId: currentUid,
                                  mediaRepository: _resolvedMediaRepo,
                                  senderName: _conversation.isGroup
                                      ? _memberNamesByUserId[msg.senderId]
                                      : null,
                                  peerDisplayName: peer?.displayName,
                                  isSearchHighlighted:
                                      msgIndex == highlightedMsgIdx,
                                  onLongPressOrMenu: () =>
                                      _showMessageActions(msg),
                                  onTapReaction: (emoji) =>
                                      _toggleReaction(msg, emoji),
                                );
                              },
                            );
                          },
                        ),
            ),
            if (_replyingTo != null || _editingMessage != null)
              Container(
                width: double.infinity,
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                decoration: BoxDecoration(
                  color: theme.colorScheme.surfaceContainerHighest,
                  border: Border(
                    top: BorderSide(color: theme.colorScheme.outlineVariant),
                  ),
                ),
                child: Row(
                  children: [
                    Icon(
                      _editingMessage != null
                          ? Icons.edit_outlined
                          : Icons.reply,
                      size: 18,
                      color: theme.colorScheme.primary,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _editingMessage != null
                                ? 'Editing message'
                                : (_replyingTo!.isMine
                                    ? 'Replying to yourself'
                                    : 'Replying to ${peer?.displayName ?? 'message'}'),
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: theme.colorScheme.primary,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          Text(
                            _editingMessage?.body ?? _replyingTo!.body,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close, size: 18),
                      onPressed: () {
                        setState(() {
                          _replyingTo = null;
                          if (_editingMessage != null) {
                            _editingMessage = null;
                            _textController.clear();
                          }
                        });
                      },
                    ),
                  ],
                ),
              ),
            const Divider(height: 1),
            if (_blockStatus.isEitherBlocked)
              Container(
                width: double.infinity,
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                color: theme.colorScheme.surfaceContainerHighest,
                child: Row(
                  children: [
                    Icon(
                      Icons.block,
                      size: 18,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        _blockStatus.iBlockedPeer
                            ? 'You blocked this user. Unblock to send messages.'
                            : 'You cannot send messages to this user.',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                    if (_blockStatus.iBlockedPeer)
                      TextButton(
                        onPressed: _toggleBlockPeer,
                        child: const Text('Unblock'),
                      ),
                  ],
                ),
              )
            else
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
                child: Row(
                  children: [
                    if (_editingMessage == null && _resolvedMediaRepo != null)
                      IconButton(
                        tooltip: 'Attach encrypted image, video, or document',
                        onPressed: _sending ? null : _pickAndSendAttachment,
                        icon: const Icon(Icons.attach_file),
                      ),
                    Expanded(
                      child: TextField(
                        controller: _textController,
                        enabled: !_sending,
                        onChanged: _onComposerChanged,
                        textInputAction: TextInputAction.send,
                        onSubmitted: (_) => _sendOrSaveEdit(),
                        minLines: 1,
                        maxLines: 4,
                        decoration: InputDecoration(
                          hintText: _editingMessage != null
                              ? 'Edit encrypted message...'
                              : 'Encrypted message...',
                          border: const OutlineInputBorder(),
                          isDense: true,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 12,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    IconButton.filled(
                      tooltip: _editingMessage != null
                          ? 'Save edit'
                          : 'Send encrypted message',
                      onPressed: _sending ? null : _sendOrSaveEdit,
                      icon: _sending
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : Icon(
                              _editingMessage != null ? Icons.check : Icons.send,
                            ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  List<_TimelineEntry> _buildTimelineItems() {
    final entries = <_TimelineEntry>[
      for (var i = 0; i < _messages.length; i++)
        _TimelineEntry(
          timestamp: _messages[i].createdAt,
          message: _messages[i],
          messageIndex: i,
        ),
      for (final call in _callRecords)
        _TimelineEntry(
          timestamp: call.startedAt,
          call: call,
        ),
    ];
    entries.sort((a, b) => a.timestamp.compareTo(b.timestamp));
    return entries;
  }
}

class _TimelineEntry {
  const _TimelineEntry({
    required this.timestamp,
    this.message,
    this.messageIndex,
    this.call,
  });

  final DateTime timestamp;
  final DecryptedMessage? message;
  final int? messageIndex;
  final CallRecord? call;
}
