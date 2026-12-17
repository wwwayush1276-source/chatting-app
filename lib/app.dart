import 'package:material_ui/material_ui.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'core/config/env.dart';
import 'core/supabase/supabase_client.dart';
import 'core/theme/theme_controller.dart';
import 'features/auth/data/auth_repository.dart';
import 'features/auth/presentation/auth_screen.dart';
import 'features/auth/presentation/home_screen.dart';
import 'features/auth/presentation/password_recovery_screen.dart';
import 'features/auth/presentation/setup_required_screen.dart';
import 'features/auth/presentation/verify_email_screen.dart';

class SecureChatApp extends StatelessWidget {
  const SecureChatApp({
    super.key,
    this.themeController,
  });

  final ThemeController? themeController;

  @override
  Widget build(BuildContext context) {
    final controller = themeController ?? ThemeController();
    return ListenableBuilder(
      listenable: controller,
      builder: (_, _) {
        return MaterialApp(
          title: 'Secure Chat',
          debugShowCheckedModeBanner: false,
          themeMode: controller.themeMode,
          theme: ThemeData(
            colorScheme: ColorScheme.fromSeed(
              seedColor: Colors.teal,
              brightness: Brightness.light,
            ),
            useMaterial3: true,
          ),
          darkTheme: ThemeData(
            colorScheme: ColorScheme.fromSeed(
              seedColor: Colors.teal,
              brightness: Brightness.dark,
            ),
            useMaterial3: true,
          ),
          home: AppEnv.isConfigured && SupabaseBootstrap.isInitialized
              ? _AuthGate(
                  authRepository: AuthRepository(SupabaseBootstrap.client),
                  themeController: controller,
                )
              : const SetupRequiredScreen(),
        );
      },
    );
  }
}

class _AuthGate extends StatefulWidget {
  const _AuthGate({
    required this.authRepository,
    required this.themeController,
  });

  final AuthRepository authRepository;
  final ThemeController themeController;

  @override
  State<_AuthGate> createState() => _AuthGateState();
}

class _AuthGateState extends State<_AuthGate> {
  bool _inPasswordRecovery = false;

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<AuthState>(
      stream: widget.authRepository.authStateChanges,
      builder: (context, snapshot) {
        final authState = snapshot.data;
        if (authState?.event == AuthChangeEvent.passwordRecovery) {
          _inPasswordRecovery = true;
        } else if (authState?.event == AuthChangeEvent.signedOut) {
          _inPasswordRecovery = false;
        }

        final session =
            authState?.session ?? widget.authRepository.currentSession;

        if (_inPasswordRecovery && session != null) {
          return PasswordRecoveryScreen(
            authRepository: widget.authRepository,
            onCompleted: () {
              setState(() {
                _inPasswordRecovery = false;
              });
            },
          );
        }

        if (session == null) {
          return AuthScreen(authRepository: widget.authRepository);
        }

        final user = session.user;
        if (user.emailConfirmedAt == null) {
          return VerifyEmailScreen(
            authRepository: widget.authRepository,
            email: user.email ?? '',
          );
        }

        return HomeScreen(
          authRepository: widget.authRepository,
          session: session,
          themeController: widget.themeController,
        );
      },
    );
  }
}
