import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/config/env.dart';
import '../../../core/errors/app_failure.dart';
import '../domain/user_profile.dart';

class SignUpOutcome {
  const SignUpOutcome({
    required this.needsEmailVerification,
    required this.email,
  });

  final bool needsEmailVerification;
  final String email;
}

class AuthRepository {
  AuthRepository(this._client);

  final SupabaseClient _client;

  Stream<AuthState> get authStateChanges => _client.auth.onAuthStateChange;

  Session? get currentSession => _client.auth.currentSession;

  User? get currentUser => _client.auth.currentUser;

  Future<SignUpOutcome> signUp({
    required String email,
    required String password,
    required String username,
    required String displayName,
  }) async {
    final normalizedEmail = email.trim().toLowerCase();
    final normalizedUsername = username.trim().toLowerCase();
    final normalizedDisplay = displayName.trim();

    try {
      final response = await _client.auth.signUp(
        email: normalizedEmail,
        password: password,
        emailRedirectTo: AppEnv.authRedirectUrl,
        data: {
          'username': normalizedUsername,
          'display_name': normalizedDisplay,
        },
      );

      final user = response.user;
      if (user == null) {
        throw const AppFailure('Sign up failed. Please try again.');
      }

      // Supabase returns identities == [] if the email is already registered
      // when email confirmations are enabled.
      if (user.identities != null && user.identities!.isEmpty) {
        throw const AppFailure(
          'An account with this email already exists. Try logging in or resetting your password.',
        );
      }

      return SignUpOutcome(
        needsEmailVerification: response.session == null ||
            user.emailConfirmedAt == null,
        email: normalizedEmail,
      );
    } on AuthException catch (e) {
      throw AppFailure(e.message);
    } on AppFailure {
      rethrow;
    } catch (e) {
      throw AppFailure('Unexpected sign up error: $e');
    }
  }

  Future<void> signIn({
    required String email,
    required String password,
  }) async {
    try {
      await _client.auth.signInWithPassword(
        email: email.trim().toLowerCase(),
        password: password,
      );
    } on AuthException catch (e) {
      throw AppFailure(e.message);
    } catch (e) {
      throw AppFailure('Unexpected login error: $e');
    }
  }

  Future<void> resendVerificationEmail(String email) async {
    try {
      await _client.auth.resend(
        type: OtpType.signup,
        email: email.trim().toLowerCase(),
        emailRedirectTo: AppEnv.authRedirectUrl,
      );
    } on AuthException catch (e) {
      throw AppFailure(e.message);
    } catch (e) {
      throw AppFailure('Failed to resend verification email: $e');
    }
  }

  Future<void> sendPasswordResetEmail(String email) async {
    try {
      await _client.auth.resetPasswordForEmail(
        email.trim().toLowerCase(),
        redirectTo: AppEnv.authRedirectUrl,
      );
    } on AuthException catch (e) {
      throw AppFailure(e.message);
    } catch (e) {
      throw AppFailure('Failed to send reset email: $e');
    }
  }

  Future<void> updatePassword(String newPassword) async {
    try {
      await _client.auth.updateUser(
        UserAttributes(password: newPassword),
      );
    } on AuthException catch (e) {
      throw AppFailure(e.message);
    } catch (e) {
      throw AppFailure('Failed to update password: $e');
    }
  }

  Future<User?> refreshCurrentUser() async {
    try {
      await _client.auth.refreshSession();
      final response = await _client.auth.getUser();
      return response.user;
    } on AuthException catch (e) {
      throw AppFailure(e.message);
    } catch (e) {
      throw AppFailure('Failed to refresh session: $e');
    }
  }

  Future<UserProfile?> fetchOwnProfile() async {
    final user = _client.auth.currentUser;
    if (user == null) return null;

    try {
      final data = await _client
          .from('profiles')
          .select()
          .eq('id', user.id)
          .maybeSingle();

      if (data != null) {
        return UserProfile.fromMap(data);
      }

      // Fallback in case the user existed before the 0001 trigger was applied.
      final rawMeta = user.userMetadata ?? const <String, dynamic>{};
      final rawUsername =
          (rawMeta['username'] as String?)?.toLowerCase().trim() ?? '';
      final safeUsername = RegExp(r'^[a-z0-9_]{3,32}$').hasMatch(rawUsername)
          ? rawUsername
          : 'user_${user.id.replaceAll('-', '').substring(0, 12)}';
      final displayName =
          ((rawMeta['display_name'] as String?)?.trim().isNotEmpty ?? false)
              ? (rawMeta['display_name'] as String).trim()
              : safeUsername;

      final inserted = await _client
          .from('profiles')
          .upsert({
            'id': user.id,
            'username': safeUsername,
            'display_name': displayName,
          })
          .select()
          .single();

      return UserProfile.fromMap(inserted);
    } on PostgrestException catch (e) {
      throw AppFailure('Database error loading profile: ${e.message}');
    } catch (e) {
      throw AppFailure('Failed to load profile: $e');
    }
  }

  Future<void> signOut() async {
    try {
      await _client.auth.signOut();
    } on AuthException catch (e) {
      throw AppFailure(e.message);
    } catch (e) {
      throw AppFailure('Failed to sign out: $e');
    }
  }
}
