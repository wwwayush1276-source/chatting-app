import 'package:material_ui/material_ui.dart';

import '../../../core/errors/app_failure.dart';
import '../../auth/domain/user_profile.dart';
import '../data/key_verification_service.dart';

class SafetyNumberScreen extends StatefulWidget {
  const SafetyNumberScreen({
    super.key,
    required this.peer,
    required this.keyVerificationService,
    this.initialState,
  });

  final UserProfile peer;
  final KeyVerificationService keyVerificationService;
  final PeerSafetyState? initialState;

  @override
  State<SafetyNumberScreen> createState() => _SafetyNumberScreenState();
}

class _SafetyNumberScreenState extends State<SafetyNumberScreen> {
  PeerSafetyState? _state;
  bool _loading = true;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (widget.initialState != null) {
      _state = widget.initialState;
      _loading = false;
    } else {
      _load();
    }
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final state = await widget.keyVerificationService
          .inspectPeerSafety(widget.peer.id);
      if (!mounted) return;
      setState(() {
        _state = state;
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

  Future<void> _setTrust({required bool verified}) async {
    final current = _state;
    if (current == null) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final updated = await widget.keyVerificationService.saveTrustDecision(
        current,
        verified: verified,
      );
      if (!mounted) return;
      setState(() {
        _state = updated;
        _saving = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            verified
                ? 'Safety number verified for @${widget.peer.username}.'
                : 'Accepted new key (unverified).',
          ),
        ),
      );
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
    final state = _state;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) Navigator.of(context).pop(_state);
      },
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Verify Safety Number'),
          leading: IconButton(
            icon: const Icon(Icons.arrow_back),
            onPressed: () => Navigator.of(context).pop(_state),
          ),
        ),
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 480),
                child: _loading
                    ? const Center(child: CircularProgressIndicator())
                    : _error != null
                        ? Card(
                            child: Padding(
                              padding: const EdgeInsets.all(20),
                              child: Text(
                                _error!,
                                style: TextStyle(color: theme.colorScheme.error),
                              ),
                            ),
                          )
                        : state == null ||
                                state.trustStatus == KeyTrustStatus.noPeerKeys
                            ? const Card(
                                child: Padding(
                                  padding: EdgeInsets.all(20),
                                  child: Text(
                                    'This user has not registered any active Signal devices yet.',
                                  ),
                                ),
                              )
                            : Card(
                                child: Padding(
                                  padding: const EdgeInsets.all(24),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      if (state.trustStatus ==
                                          KeyTrustStatus.changed) ...[
                                        Container(
                                          padding: const EdgeInsets.all(12),
                                          decoration: BoxDecoration(
                                            color:
                                                theme.colorScheme.errorContainer,
                                            borderRadius:
                                                BorderRadius.circular(8),
                                          ),
                                          child: Row(
                                            children: [
                                              Icon(
                                                Icons.warning_amber_rounded,
                                                color: theme.colorScheme
                                                    .onErrorContainer,
                                              ),
                                              const SizedBox(width: 10),
                                              Expanded(
                                                child: Text(
                                                  state.wasPreviouslyVerified
                                                      ? 'Security key changed! @${widget.peer.username} reinstalled, cleared browser storage, or added a new device. Re-verify this number.'
                                                      : 'Security key changed for @${widget.peer.username}. Verify this safety number before trusting.',
                                                  style: TextStyle(
                                                    color: theme.colorScheme
                                                        .onErrorContainer,
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                        const SizedBox(height: 16),
                                      ],
                                      Row(
                                        children: [
                                          Icon(
                                            state.trustStatus ==
                                                    KeyTrustStatus.verified
                                                ? Icons.verified_user
                                                : Icons.shield_outlined,
                                            color: state.trustStatus ==
                                                    KeyTrustStatus.verified
                                                ? Colors.green
                                                : theme.colorScheme.primary,
                                          ),
                                          const SizedBox(width: 8),
                                          Expanded(
                                            child: Text(
                                              '${widget.peer.displayName} (@${widget.peer.username})',
                                              style:
                                                  theme.textTheme.titleMedium,
                                            ),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 8),
                                      Text(
                                        'Status: ${state.trustStatus.name.toUpperCase()} • ${state.peerDevices.length} active device(s)',
                                        style: theme.textTheme.bodySmall,
                                      ),
                                      const SizedBox(height: 18),
                                      Container(
                                        padding: const EdgeInsets.all(16),
                                        decoration: BoxDecoration(
                                          color: theme.colorScheme
                                              .surfaceContainerHighest,
                                          borderRadius:
                                              BorderRadius.circular(10),
                                        ),
                                        child: SelectableText(
                                          state.formattedSafetyNumber,
                                          textAlign: TextAlign.center,
                                          style: const TextStyle(
                                            fontFamily: 'monospace',
                                            fontSize: 18,
                                            letterSpacing: 1.4,
                                            height: 1.6,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(height: 14),
                                      Text(
                                        'Compare these 60 digits with @${widget.peer.username} in person or over a trusted call. If they match, mark them verified.',
                                        style:
                                            theme.textTheme.bodySmall?.copyWith(
                                          color: theme
                                              .colorScheme.onSurfaceVariant,
                                        ),
                                        textAlign: TextAlign.center,
                                      ),
                                      const SizedBox(height: 20),
                                      if (state.trustStatus !=
                                          KeyTrustStatus.verified)
                                        FilledButton.icon(
                                          onPressed: _saving
                                              ? null
                                              : () => _setTrust(verified: true),
                                          icon: const Icon(Icons.verified_user),
                                          label: const Text('Mark as Verified'),
                                        ),
                                      if (state.trustStatus ==
                                          KeyTrustStatus.changed) ...[
                                        const SizedBox(height: 8),
                                        OutlinedButton(
                                          onPressed: _saving
                                              ? null
                                              : () =>
                                                  _setTrust(verified: false),
                                          child: const Text(
                                            'Accept New Key Without Verifying',
                                          ),
                                        ),
                                      ] else if (state.trustStatus ==
                                          KeyTrustStatus.verified)
                                        OutlinedButton(
                                          onPressed: _saving
                                              ? null
                                              : () =>
                                                  _setTrust(verified: false),
                                          child:
                                              const Text('Clear Verification'),
                                        ),
                                    ],
                                  ),
                                ),
                              ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
