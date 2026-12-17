import 'package:material_ui/material_ui.dart';

import '../../../core/errors/app_failure.dart';
import '../data/auth_repository.dart';

class VerifyEmailScreen extends StatefulWidget {
  const VerifyEmailScreen({
    super.key,
    required this.authRepository,
    required this.email,
  });

  final AuthRepository authRepository;
  final String email;

  @override
  State<VerifyEmailScreen> createState() => _VerifyEmailScreenState();
}

class _VerifyEmailScreenState extends State<VerifyEmailScreen> {
  bool _isBusy = false;
  String? _statusMessage;
  bool _isError = false;

  Future<void> _resend() async {
    setState(() {
      _isBusy = true;
      _statusMessage = null;
      _isError = false;
    });
    try {
      await widget.authRepository.resendVerificationEmail(widget.email);
      if (!mounted) return;
      setState(() {
        _statusMessage = 'Verification email sent to ${widget.email}.';
      });
    } on AppFailure catch (e) {
      if (!mounted) return;
      setState(() {
        _statusMessage = e.message;
        _isError = true;
      });
    } finally {
      if (mounted) {
        setState(() {
          _isBusy = false;
        });
      }
    }
  }

  Future<void> _checkVerified() async {
    setState(() {
      _isBusy = true;
      _statusMessage = null;
      _isError = false;
    });
    try {
      final user = await widget.authRepository.refreshCurrentUser();
      if (!mounted) return;
      if (user?.emailConfirmedAt == null) {
        setState(() {
          _statusMessage = 'Email is still not verified yet.';
          _isError = true;
        });
      }
    } on AppFailure catch (e) {
      if (!mounted) return;
      setState(() {
        _statusMessage = e.message;
        _isError = true;
      });
    } finally {
      if (mounted) {
        setState(() {
          _isBusy = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Verify Email'),
        actions: [
          TextButton(
            onPressed: _isBusy ? null : widget.authRepository.signOut,
            child: const Text('Log Out'),
          ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Icon(
                      Icons.mark_email_unread_outlined,
                      size: 48,
                      color: theme.colorScheme.primary,
                    ),
                    const SizedBox(height: 16),
                    Text(
                      'Confirm your email address',
                      style: theme.textTheme.titleLarge,
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'We sent a verification link to ${widget.email}. Open it and then refresh your status below.',
                      textAlign: TextAlign.center,
                    ),
                    if (_statusMessage != null) ...[
                      const SizedBox(height: 16),
                      Text(
                        _statusMessage!,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: _isError
                              ? theme.colorScheme.error
                              : theme.colorScheme.primary,
                        ),
                      ),
                    ],
                    const SizedBox(height: 20),
                    FilledButton(
                      onPressed: _isBusy ? null : _checkVerified,
                      child: const Text("I've Verified — Check Status"),
                    ),
                    const SizedBox(height: 10),
                    OutlinedButton(
                      onPressed: _isBusy ? null : _resend,
                      child: const Text('Resend Verification Email'),
                    ),
                  ],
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
