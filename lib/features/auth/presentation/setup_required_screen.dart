import 'package:material_ui/material_ui.dart';

import '../../../core/config/env.dart';

class SetupRequiredScreen extends StatelessWidget {
  const SetupRequiredScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final hasSecretLeak = AppEnv.hasSecretKeyLeak;

    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          hasSecretLeak
                              ? Icons.gpp_bad_outlined
                              : Icons.settings_outlined,
                          color: hasSecretLeak
                              ? theme.colorScheme.error
                              : theme.colorScheme.primary,
                          size: 28,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            hasSecretLeak
                                ? 'Unsafe Key Detected in .env'
                                : 'Connect Your Supabase Project',
                            style: theme.textTheme.titleLarge,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    Text(
                      hasSecretLeak
                          ? 'Never put a service_role or sb_secret_ key inside Flutter .env. Replace SUPABASE_ANON_KEY with your public anon / publishable key.'
                          : 'Update chat_app/.env with your Supabase project credentials and apply the SQL migration before signing in:',
                      style: theme.textTheme.bodyMedium,
                    ),
                    const SizedBox(height: 16),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: theme.colorScheme.surfaceContainerHighest,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: const SelectableText(
                        'SUPABASE_URL=https://<project-ref>.supabase.co\n'
                        'SUPABASE_ANON_KEY=<your-anon-key>\n'
                        'AUTH_REDIRECT_URL=com.securechat.app://login-callback',
                        style: TextStyle(fontFamily: 'monospace', fontSize: 13),
                      ),
                    ),
                    const SizedBox(height: 16),
                    Text(
                      '1. Run migrations 0001 through 0011 in chat_app/supabase/migrations/ in Supabase SQL Editor.\n'
                      '2. Deploy Edge Functions (send-push, delete-account, get-turn-credentials) for push, account deletion, and calls.\n'
                      '3. Enable Email confirmations in Supabase Auth -> Providers -> Email.\n'
                      '4. Add your app redirect URL (http://localhost:* for Web, com.securechat.app://login-callback for Android) in Auth -> URL Configuration.\n'
                      '5. Restart the Flutter app.',
                      style: theme.textTheme.bodySmall,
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
