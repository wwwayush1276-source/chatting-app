import 'package:material_ui/material_ui.dart';

import '../../../core/errors/app_failure.dart';
import '../data/auth_repository.dart';

enum AuthMode { login, signUp, forgotPassword }

class AuthScreen extends StatefulWidget {
  const AuthScreen({
    super.key,
    required this.authRepository,
    this.initialMode = AuthMode.login,
  });

  final AuthRepository authRepository;
  final AuthMode initialMode;

  @override
  State<AuthScreen> createState() => _AuthScreenState();
}

class _AuthScreenState extends State<AuthScreen> {
  final _formKey = GlobalKey<FormState>();
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  final _confirmPasswordController = TextEditingController();
  final _usernameController = TextEditingController();
  final _displayNameController = TextEditingController();

  late AuthMode _mode;
  bool _isSubmitting = false;
  bool _obscurePassword = true;
  String? _errorMessage;
  String? _infoMessage;
  String? _pendingVerificationEmail;

  @override
  void initState() {
    super.initState();
    _mode = widget.initialMode;
  }

  @override
  void dispose() {
    _emailController.dispose();
    _passwordController.dispose();
    _confirmPasswordController.dispose();
    _usernameController.dispose();
    _displayNameController.dispose();
    super.dispose();
  }

  void _switchMode(AuthMode mode) {
    setState(() {
      _mode = mode;
      _errorMessage = null;
      _infoMessage = null;
    });
  }

  Future<void> _submit() async {
    if (!(_formKey.currentState?.validate() ?? false)) return;

    setState(() {
      _isSubmitting = true;
      _errorMessage = null;
      _infoMessage = null;
    });

    final email = _emailController.text.trim().toLowerCase();

    try {
      switch (_mode) {
        case AuthMode.login:
          await widget.authRepository.signIn(
            email: email,
            password: _passwordController.text,
          );
          break;
        case AuthMode.signUp:
          final outcome = await widget.authRepository.signUp(
            email: email,
            password: _passwordController.text,
            username: _usernameController.text,
            displayName: _displayNameController.text,
          );
          if (!mounted) return;
          if (outcome.needsEmailVerification) {
            setState(() {
              _pendingVerificationEmail = outcome.email;
              _infoMessage =
                  'Account created! Check ${outcome.email} and click the verification link before logging in.';
              _mode = AuthMode.login;
            });
          }
          break;
        case AuthMode.forgotPassword:
          await widget.authRepository.sendPasswordResetEmail(email);
          if (!mounted) return;
          setState(() {
            _infoMessage =
                'If an account exists for $email, a password reset link has been sent.';
          });
          break;
      }
    } on AppFailure catch (e) {
      if (!mounted) return;
      final lower = e.message.toLowerCase();
      setState(() {
        _errorMessage = e.message;
        if (lower.contains('email not confirmed') ||
            lower.contains('not confirmed')) {
          _pendingVerificationEmail = email;
        }
      });
    } finally {
      if (mounted) {
        setState(() {
          _isSubmitting = false;
        });
      }
    }
  }

  Future<void> _resendVerification() async {
    final targetEmail = _pendingVerificationEmail ??
        _emailController.text.trim().toLowerCase();
    if (targetEmail.isEmpty) return;

    setState(() {
      _isSubmitting = true;
      _errorMessage = null;
    });

    try {
      await widget.authRepository.resendVerificationEmail(targetEmail);
      if (!mounted) return;
      setState(() {
        _infoMessage = 'Verification email resent to $targetEmail.';
      });
    } on AppFailure catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage = e.message;
      });
    } finally {
      if (mounted) {
        setState(() {
          _isSubmitting = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Form(
                    key: _formKey,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            Icon(
                              Icons.lock_outline,
                              color: theme.colorScheme.primary,
                              size: 28,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                'Secure Chat',
                                style: theme.textTheme.headlineSmall,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Text(
                          'End-to-end encrypted messaging',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: 20),
                        SegmentedButton<AuthMode>(
                          segments: const [
                            ButtonSegment(
                              value: AuthMode.login,
                              label: Text('Log In'),
                            ),
                            ButtonSegment(
                              value: AuthMode.signUp,
                              label: Text('Sign Up'),
                            ),
                            ButtonSegment(
                              value: AuthMode.forgotPassword,
                              label: Text('Reset'),
                            ),
                          ],
                          selected: {_mode},
                          onSelectionChanged: _isSubmitting
                              ? null
                              : (selection) => _switchMode(selection.first),
                        ),
                        const SizedBox(height: 20),
                        if (_infoMessage != null) ...[
                          _StatusBanner(
                            message: _infoMessage!,
                            isError: false,
                            actionLabel: _pendingVerificationEmail != null
                                ? 'Resend Email'
                                : null,
                            onAction: _isSubmitting ? null : _resendVerification,
                          ),
                          const SizedBox(height: 16),
                        ],
                        if (_errorMessage != null) ...[
                          _StatusBanner(
                            message: _errorMessage!,
                            isError: true,
                            actionLabel: _pendingVerificationEmail != null
                                ? 'Resend Verification'
                                : null,
                            onAction: _isSubmitting ? null : _resendVerification,
                          ),
                          const SizedBox(height: 16),
                        ],
                        TextFormField(
                          controller: _emailController,
                          keyboardType: TextInputType.emailAddress,
                          autofillHints: const [AutofillHints.email],
                          decoration: const InputDecoration(
                            labelText: 'Email',
                            prefixIcon: Icon(Icons.email_outlined),
                            border: OutlineInputBorder(),
                          ),
                          validator: (value) {
                            final v = (value ?? '').trim();
                            if (v.isEmpty || !v.contains('@') || !v.contains('.')) {
                              return 'Enter a valid email address';
                            }
                            return null;
                          },
                        ),
                        if (_mode == AuthMode.signUp) ...[
                          const SizedBox(height: 14),
                          TextFormField(
                            controller: _usernameController,
                            decoration: const InputDecoration(
                              labelText: 'Username',
                              hintText: 'lowercase letters, numbers, _',
                              prefixIcon: Icon(Icons.alternate_email),
                              border: OutlineInputBorder(),
                            ),
                            validator: (value) {
                              final v = (value ?? '').trim().toLowerCase();
                              if (!RegExp(r'^[a-z0-9_]{3,32}$').hasMatch(v)) {
                                return '3–32 chars: a-z, 0-9, or _';
                              }
                              return null;
                            },
                          ),
                          const SizedBox(height: 14),
                          TextFormField(
                            controller: _displayNameController,
                            decoration: const InputDecoration(
                              labelText: 'Display Name',
                              prefixIcon: Icon(Icons.person_outline),
                              border: OutlineInputBorder(),
                            ),
                            validator: (value) {
                              final v = (value ?? '').trim();
                              if (v.isEmpty || v.length > 80) {
                                return 'Enter a display name (1–80 chars)';
                              }
                              return null;
                            },
                          ),
                        ],
                        if (_mode != AuthMode.forgotPassword) ...[
                          const SizedBox(height: 14),
                          TextFormField(
                            controller: _passwordController,
                            obscureText: _obscurePassword,
                            autofillHints: _mode == AuthMode.login
                                ? const [AutofillHints.password]
                                : const [AutofillHints.newPassword],
                            decoration: InputDecoration(
                              labelText: 'Password',
                              prefixIcon: const Icon(Icons.password_outlined),
                              border: const OutlineInputBorder(),
                              suffixIcon: IconButton(
                                onPressed: () {
                                  setState(() {
                                    _obscurePassword = !_obscurePassword;
                                  });
                                },
                                icon: Icon(
                                  _obscurePassword
                                      ? Icons.visibility_outlined
                                      : Icons.visibility_off_outlined,
                                ),
                              ),
                            ),
                            validator: (value) {
                              final v = value ?? '';
                              if (v.isEmpty) return 'Enter your password';
                              if (_mode == AuthMode.signUp && v.length < 8) {
                                return 'Password must be at least 8 characters';
                              }
                              return null;
                            },
                          ),
                        ],
                        if (_mode == AuthMode.signUp) ...[
                          const SizedBox(height: 14),
                          TextFormField(
                            controller: _confirmPasswordController,
                            obscureText: _obscurePassword,
                            decoration: const InputDecoration(
                              labelText: 'Confirm Password',
                              prefixIcon: Icon(Icons.password_outlined),
                              border: OutlineInputBorder(),
                            ),
                            validator: (value) {
                              if (value != _passwordController.text) {
                                return 'Passwords do not match';
                              }
                              return null;
                            },
                          ),
                        ],
                        const SizedBox(height: 20),
                        FilledButton(
                          onPressed: _isSubmitting ? null : _submit,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 12),
                            child: _isSubmitting
                                ? const SizedBox(
                                    height: 20,
                                    width: 20,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : Text(_submitLabel),
                          ),
                        ),
                        if (_mode == AuthMode.login) ...[
                          const SizedBox(height: 8),
                          TextButton(
                            onPressed: _isSubmitting
                                ? null
                                : () => _switchMode(AuthMode.forgotPassword),
                            child: const Text('Forgot password?'),
                          ),
                        ],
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

  String get _submitLabel {
    switch (_mode) {
      case AuthMode.login:
        return 'Log In';
      case AuthMode.signUp:
        return 'Create Account';
      case AuthMode.forgotPassword:
        return 'Send Reset Link';
    }
  }
}

class _StatusBanner extends StatelessWidget {
  const _StatusBanner({
    required this.message,
    required this.isError,
    this.actionLabel,
    this.onAction,
  });

  final String message;
  final bool isError;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final bg = isError
        ? theme.colorScheme.errorContainer
        : theme.colorScheme.primaryContainer;
    final fg = isError
        ? theme.colorScheme.onErrorContainer
        : theme.colorScheme.onPrimaryContainer;

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(message, style: TextStyle(color: fg)),
          if (actionLabel != null && onAction != null) ...[
            const SizedBox(height: 8),
            TextButton(
              onPressed: onAction,
              style: TextButton.styleFrom(
                foregroundColor: fg,
                padding: EdgeInsets.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: Text(actionLabel!),
            ),
          ],
        ],
      ),
    );
  }
}
