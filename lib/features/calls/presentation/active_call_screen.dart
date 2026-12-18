import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:material_ui/material_ui.dart';

import '../../crypto/data/key_verification_service.dart';
import '../../crypto/presentation/safety_number_screen.dart';
import '../../profile/data/profile_repository.dart';
import '../../profile/presentation/profile_avatar.dart';
import '../data/webrtc_call_controller.dart';
import '../domain/call_record.dart';

class ActiveCallScreen extends StatefulWidget {
  const ActiveCallScreen({
    super.key,
    required this.controller,
    required this.profileRepository,
    this.keyVerificationService,
  });

  final WebRtcCallController controller;
  final ProfileRepository profileRepository;
  final KeyVerificationService? keyVerificationService;

  @override
  State<ActiveCallScreen> createState() => _ActiveCallScreenState();
}

class _ActiveCallScreenState extends State<ActiveCallScreen> {
  double _pipRight = 16;
  double _pipTop = 96;
  PeerSafetyState? _safetyState;
  bool _popScheduled = false;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onControllerChanged);
    _loadSafetyNumber();
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerChanged);
    super.dispose();
  }

  Future<void> _loadSafetyNumber() async {
    final peer = widget.controller.peerProfile;
    final verifier = widget.keyVerificationService;
    if (peer == null || verifier == null) return;
    try {
      final s = await verifier.inspectPeerSafety(peer.id);
      if (mounted) setState(() => _safetyState = s);
    } catch (_) {}
  }

  Future<void> _openSafetyVerification() async {
    final peer = widget.controller.peerProfile;
    final verifier = widget.keyVerificationService;
    if (peer == null || verifier == null) return;
    final updated = await Navigator.of(context).push<PeerSafetyState>(
      MaterialPageRoute(
        builder: (_) => SafetyNumberScreen(
          peer: peer,
          keyVerificationService: verifier,
          initialState: _safetyState,
        ),
      ),
    );
    if (updated != null && mounted) {
      setState(() => _safetyState = updated);
    }
  }

  void _onControllerChanged() {
    if (!mounted || _popScheduled) return;
    if (widget.controller.phase == CallPhase.ended) {
      _popScheduled = true;
      final err = widget.controller.errorMessage;
      final note = widget.controller.statusNote;
      Future.delayed(
        Duration(milliseconds: err != null ? 1600 : 700),
        () {
          if (!mounted) return;
          widget.controller.clearEndedState();
          Navigator.of(context).pop();
          if (note != null && note.isNotEmpty) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text(note)),
            );
          }
        },
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final c = widget.controller;
        final peer = c.peerProfile;
        final remoteRenderer = c.remoteRenderer;
        final localRenderer = c.localRenderer;

        final statusLabel = switch (c.phase) {
          CallPhase.outgoing => c.statusNote ?? 'Calling...',
          CallPhase.incoming => 'Ringing...',
          CallPhase.connecting => c.statusNote ?? 'Connecting...',
          CallPhase.connected => CallRecord.formatDuration(c.elapsed),
          CallPhase.reconnecting => c.statusNote ?? 'Reconnecting...',
          CallPhase.ended => c.statusNote ?? 'Call ended',
          CallPhase.idle => 'Ended',
        };

        return PopScope(
          canPop: false,
          child: Scaffold(
            body: SafeArea(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  return Stack(
                    children: [
                      // Full-screen remote video or audio-call placeholder
                      Positioned.fill(
                        child: c.hasRemoteVideo && remoteRenderer != null
                            ? RTCVideoView(
                                remoteRenderer,
                                objectFit: RTCVideoViewObjectFit
                                    .RTCVideoViewObjectFitCover,
                              )
                            : Container(
                                color: theme.colorScheme.surfaceContainerLow,
                                child: Center(
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      ProfileAvatar(
                                        profileRepository:
                                            widget.profileRepository,
                                        displayName:
                                            peer?.displayName ?? 'Contact',
                                        avatarPath: peer?.avatarUrl,
                                        radius: 56,
                                      ),
                                      const SizedBox(height: 18),
                                      Text(
                                        peer?.displayName ?? 'Encrypted Call',
                                        style: theme.textTheme.headlineSmall
                                            ?.copyWith(
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                      if (peer != null) ...[
                                        const SizedBox(height: 4),
                                        Text(
                                          '@${peer.username}',
                                          style: theme.textTheme.bodyMedium
                                              ?.copyWith(
                                            color: theme.colorScheme.primary,
                                          ),
                                        ),
                                      ],
                                      const SizedBox(height: 12),
                                      Text(
                                        statusLabel,
                                        style: theme.textTheme.titleMedium
                                            ?.copyWith(
                                          color: c.phase ==
                                                  CallPhase.reconnecting
                                              ? theme.colorScheme.error
                                              : theme
                                                  .colorScheme.onSurfaceVariant,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                      ),

                      // Top bar: status, E2EE indicator & Safety Number
                      Positioned(
                        left: 16,
                        right: 16,
                        top: 12,
                        child: Card(
                          color:
                              theme.colorScheme.surface.withValues(alpha: 0.88),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 10,
                            ),
                            child: Row(
                              children: [
                                Icon(
                                  c.phase == CallPhase.reconnecting
                                      ? Icons.wifi_tethering_error_rounded
                                      : Icons.lock_outline,
                                  size: 18,
                                  color: c.phase == CallPhase.reconnecting
                                      ? theme.colorScheme.error
                                      : Colors.green,
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        peer?.displayName ?? 'Encrypted Call',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: theme.textTheme.titleSmall
                                            ?.copyWith(
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                      Text(
                                        '$statusLabel • DTLS-SRTP + Signal',
                                        style: theme.textTheme.labelSmall
                                            ?.copyWith(
                                          color: theme
                                              .colorScheme.onSurfaceVariant,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                if (widget.keyVerificationService != null)
                                  ActionChip(
                                    avatar: Icon(
                                      _safetyState?.trustStatus ==
                                              KeyTrustStatus.verified
                                          ? Icons.verified_user
                                          : Icons.shield_outlined,
                                      size: 16,
                                      color: _safetyState?.trustStatus ==
                                              KeyTrustStatus.verified
                                          ? Colors.green
                                          : theme.colorScheme.primary,
                                    ),
                                    label: Text(
                                      _safetyState?.trustStatus ==
                                              KeyTrustStatus.verified
                                          ? 'Verified'
                                          : 'Safety #',
                                    ),
                                    visualDensity: VisualDensity.compact,
                                    onPressed: _openSafetyVerification,
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),

                      // Draggable small local video preview
                      if (c.hasLocalVideo &&
                          !c.isCameraOff &&
                          localRenderer != null)
                        Positioned(
                          right: _pipRight.clamp(
                            12,
                            (constraints.maxWidth - 132).clamp(12, 2000),
                          ),
                          top: _pipTop.clamp(
                            76,
                            (constraints.maxHeight - 280).clamp(76, 2000),
                          ),
                          child: GestureDetector(
                            onPanUpdate: (details) {
                              setState(() {
                                _pipRight = (_pipRight - details.delta.dx)
                                    .clamp(12, constraints.maxWidth - 132);
                                _pipTop = (_pipTop + details.delta.dy)
                                    .clamp(76, constraints.maxHeight - 280);
                              });
                            },
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(14),
                              child: Container(
                                width: 116,
                                height: 164,
                                decoration: BoxDecoration(
                                  border: Border.all(
                                    color: theme.colorScheme.outlineVariant,
                                    width: 1.5,
                                  ),
                                  borderRadius: BorderRadius.circular(14),
                                  color: theme.colorScheme.surfaceContainer,
                                ),
                                child: RTCVideoView(
                                  localRenderer,
                                  mirror: true,
                                  objectFit: RTCVideoViewObjectFit
                                      .RTCVideoViewObjectFitCover,
                                ),
                              ),
                            ),
                          ),
                        ),

                      // Bottom media & call controls
                      Positioned(
                        left: 16,
                        right: 16,
                        bottom: 18,
                        child: Card(
                          color:
                              theme.colorScheme.surface.withValues(alpha: 0.92),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 12,
                            ),
                            child: Wrap(
                              alignment: WrapAlignment.spaceEvenly,
                              spacing: 8,
                              runSpacing: 8,
                              children: [
                                IconButton.filledTonal(
                                  tooltip: c.isMuted ? 'Unmute mic' : 'Mute mic',
                                  onPressed: c.toggleMute,
                                  icon: Icon(
                                    c.isMuted ? Icons.mic_off : Icons.mic,
                                  ),
                                ),
                                if (c.hasLocalVideo) ...[
                                  IconButton.filledTonal(
                                    tooltip: c.isCameraOff
                                        ? 'Turn camera on'
                                        : 'Turn camera off',
                                    onPressed: c.toggleCamera,
                                    icon: Icon(
                                      c.isCameraOff
                                          ? Icons.videocam_off
                                          : Icons.videocam,
                                    ),
                                  ),
                                  IconButton.filledTonal(
                                    tooltip: 'Switch camera',
                                    onPressed: c.switchCamera,
                                    icon: const Icon(
                                      Icons.cameraswitch_outlined,
                                    ),
                                  ),
                                ],
                                if (!kIsWeb)
                                  IconButton.filledTonal(
                                    tooltip: c.isSpeakerOn
                                        ? 'Switch to earpiece'
                                        : 'Switch to speaker',
                                    onPressed: c.toggleSpeaker,
                                    icon: Icon(
                                      c.isSpeakerOn
                                          ? Icons.volume_up
                                          : Icons.hearing,
                                    ),
                                  ),
                                IconButton.filled(
                                  style: IconButton.styleFrom(
                                    backgroundColor: theme.colorScheme.error,
                                    foregroundColor:
                                        theme.colorScheme.onError,
                                  ),
                                  tooltip: 'End call',
                                  onPressed: c.endCall,
                                  icon: const Icon(Icons.call_end),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        );
      },
    );
  }
}
