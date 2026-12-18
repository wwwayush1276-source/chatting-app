import 'package:material_ui/material_ui.dart';

import '../../crypto/data/key_verification_service.dart';
import '../../profile/data/profile_repository.dart';
import '../../profile/presentation/profile_avatar.dart';
import '../data/webrtc_call_controller.dart';
import '../domain/call_record.dart';
import 'active_call_screen.dart';

class IncomingCallScreen extends StatefulWidget {
  const IncomingCallScreen({
    super.key,
    required this.controller,
    required this.profileRepository,
    this.keyVerificationService,
  });

  final WebRtcCallController controller;
  final ProfileRepository profileRepository;
  final KeyVerificationService? keyVerificationService;

  @override
  State<IncomingCallScreen> createState() => _IncomingCallScreenState();
}

class _IncomingCallScreenState extends State<IncomingCallScreen> {
  bool _navigated = false;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onPhaseChanged);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onPhaseChanged);
    super.dispose();
  }

  void _onPhaseChanged() {
    if (!mounted || _navigated) return;
    final phase = widget.controller.phase;
    if (phase == CallPhase.connecting ||
        phase == CallPhase.connected ||
        phase == CallPhase.reconnecting) {
      _navigated = true;
      Navigator.of(context).pushReplacement(
        MaterialPageRoute(
          builder: (_) => ActiveCallScreen(
            controller: widget.controller,
            profileRepository: widget.profileRepository,
            keyVerificationService: widget.keyVerificationService,
          ),
        ),
      );
    } else if (phase == CallPhase.ended || phase == CallPhase.idle) {
      _navigated = true;
      widget.controller.clearEndedState();
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final peer = widget.controller.peerProfile;
        final call = widget.controller.activeCall;
        final isVideo = call?.type == CallType.video;

        return PopScope(
          canPop: false,
          child: Scaffold(
            body: SafeArea(
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const SizedBox(height: 16),
                      Column(
                        children: [
                          Chip(
                            avatar: const Icon(Icons.lock_outline, size: 16),
                            label: Text(
                              isVideo
                                  ? 'Incoming Encrypted Video Call'
                                  : 'Incoming Encrypted Audio Call',
                            ),
                          ),
                          const SizedBox(height: 28),
                          ProfileAvatar(
                            profileRepository: widget.profileRepository,
                            displayName: peer?.displayName ?? 'Caller',
                            avatarPath: peer?.avatarUrl,
                            radius: 52,
                          ),
                          const SizedBox(height: 20),
                          Text(
                            peer?.displayName ?? 'Incoming Call',
                            style: theme.textTheme.headlineSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                            textAlign: TextAlign.center,
                          ),
                          if (peer != null) ...[
                            const SizedBox(height: 4),
                            Text(
                              '@${peer.username}',
                              style: theme.textTheme.bodyMedium?.copyWith(
                                color: theme.colorScheme.primary,
                              ),
                            ),
                          ],
                          const SizedBox(height: 12),
                          Text(
                            widget.controller.statusNote ?? 'Ringing...',
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                      Padding(
                        padding: const EdgeInsets.only(bottom: 24),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                          children: [
                            Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                IconButton.filled(
                                  style: IconButton.styleFrom(
                                    backgroundColor: theme.colorScheme.error,
                                    foregroundColor:
                                        theme.colorScheme.onError,
                                    minimumSize: const Size(68, 68),
                                  ),
                                  onPressed: () =>
                                      widget.controller.declineIncomingCall(),
                                  icon: const Icon(Icons.call_end, size: 30),
                                ),
                                const SizedBox(height: 8),
                                const Text('Decline'),
                              ],
                            ),
                            Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                IconButton.filled(
                                  style: IconButton.styleFrom(
                                    backgroundColor: Colors.green,
                                    foregroundColor: Colors.white,
                                    minimumSize: const Size(68, 68),
                                  ),
                                  onPressed: () =>
                                      widget.controller.acceptIncomingCall(),
                                  icon: Icon(
                                    isVideo ? Icons.videocam : Icons.call,
                                    size: 30,
                                  ),
                                ),
                                const SizedBox(height: 8),
                                const Text('Accept'),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
