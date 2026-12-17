import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:chat_app/app.dart';
import 'package:chat_app/features/auth/data/auth_repository.dart';
import 'package:chat_app/features/auth/domain/user_profile.dart';
import 'package:chat_app/features/auth/presentation/auth_screen.dart';
import 'package:chat_app/features/profile/data/profile_repository.dart';
import 'package:chat_app/features/profile/presentation/edit_profile_screen.dart';
import 'package:chat_app/features/profile/presentation/user_search_screen.dart';

class _FakeAuthRepository implements AuthRepository {
  @override
  Stream<AuthState> get authStateChanges => const Stream.empty();

  @override
  Session? get currentSession => null;

  @override
  User? get currentUser => null;

  @override
  Future<UserProfile?> fetchOwnProfile() async => null;

  @override
  Future<User?> refreshCurrentUser() async => null;

  @override
  Future<void> resendVerificationEmail(String email) async {}

  @override
  Future<void> sendPasswordResetEmail(String email) async {}

  @override
  Future<void> signIn({required String email, required String password}) async {}

  @override
  Future<void> signOut() async {}

  @override
  Future<SignUpOutcome> signUp({
    required String email,
    required String password,
    required String username,
    required String displayName,
  }) async =>
      SignUpOutcome(needsEmailVerification: true, email: email);

  @override
  Future<void> updatePassword(String newPassword) async {}
}

class _FakeProfileRepository implements ProfileRepository {
  _FakeProfileRepository({
    this.ownId = 'user-1',
    List<UserProfile>? searchPool,
  }) : _searchPool = searchPool ?? const [];

  final String ownId;
  final List<UserProfile> _searchPool;
  UserProfile? lastSaved;

  @override
  String? get currentUserId => ownId;

  @override
  Future<UserProfile?> fetchOwnProfile() async => null;

  @override
  Future<bool> isUsernameAvailable(String rawUsername) async {
    return ProfileRepository.normalizeUsername(rawUsername) != 'taken_user';
  }

  @override
  Future<UserProfile> removeAvatar({String? currentAvatarPath}) async {
    throw UnimplementedError();
  }

  @override
  Future<String?> resolveAvatarUrl(String? avatarPath) async => null;

  @override
  Future<List<UserProfile>> searchByUsername(
    String rawQuery, {
    int limit = 25,
  }) async {
    final q = ProfileRepository.normalizeUsername(rawQuery);
    return _searchPool
        .where((p) => p.username.contains(q))
        .take(limit)
        .toList();
  }

  @override
  Future<UserProfile> updateProfile({
    required String username,
    required String displayName,
    required String bio,
  }) async {
    final updated = UserProfile(
      id: ownId,
      username: ProfileRepository.normalizeUsername(username),
      displayName: displayName.trim(),
      bio: bio.trim(),
      createdAt: DateTime.utc(2026, 1, 1),
    );
    lastSaved = updated;
    return updated;
  }

  @override
  Future<UserProfile> uploadAvatar({
    required Uint8List bytes,
    required String filename,
    String? previousAvatarPath,
  }) async {
    throw UnimplementedError();
  }
}

void main() {
  test('ProfileRepository.normalizeUsername strips @ and lowercases', () {
    expect(ProfileRepository.normalizeUsername('  @Alice_99 '), 'alice_99');
    expect(ProfileRepository.usernameRegex.hasMatch('alice_99'), isTrue);
    expect(ProfileRepository.usernameRegex.hasMatch('ab'), isFalse);
  });

  testWidgets('Shows setup instructions when Supabase .env is not configured',
      (WidgetTester tester) async {
    await tester.pumpWidget(const SecureChatApp());
    expect(find.text('Connect Your Supabase Project'), findsOneWidget);
  });

  testWidgets('AuthScreen switches between Log In, Sign Up, and Reset modes',
      (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: AuthScreen(authRepository: _FakeAuthRepository()),
      ),
    );

    expect(find.text('Log In'), findsWidgets);
    expect(find.text('Forgot password?'), findsOneWidget);

    await tester.tap(find.text('Sign Up'));
    await tester.pumpAndSettle();
    expect(find.text('Username'), findsOneWidget);
    expect(find.text('Display Name'), findsOneWidget);
    expect(find.text('Confirm Password'), findsOneWidget);

    await tester.tap(find.text('Reset'));
    await tester.pumpAndSettle();
    expect(find.text('Send Reset Link'), findsOneWidget);
  });

  testWidgets('EditProfileScreen validates and saves updated profile fields',
      (WidgetTester tester) async {
    final repo = _FakeProfileRepository();
    final initial = UserProfile(
      id: 'user-1',
      username: 'alice_01',
      displayName: 'Alice',
      bio: 'Hello world',
      createdAt: DateTime.utc(2026, 1, 1),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: EditProfileScreen(
          profileRepository: repo,
          initialProfile: initial,
        ),
      ),
    );

    await tester.enterText(
      find.widgetWithText(TextFormField, 'alice_01'),
      'alice_updated',
    );
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Alice'),
      'Alice Wonder',
    );
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Hello world'),
      'Security researcher',
    );
    await tester.pump(const Duration(milliseconds: 400));

    await tester.tap(find.text('Save Changes'));
    await tester.pumpAndSettle();

    expect(repo.lastSaved?.username, 'alice_updated');
    expect(repo.lastSaved?.displayName, 'Alice Wonder');
    expect(repo.lastSaved?.bio, 'Security researcher');
  });

  testWidgets('UserSearchScreen searches by username after debounce',
      (WidgetTester tester) async {
    final repo = _FakeProfileRepository(
      ownId: 'user-1',
      searchPool: [
        UserProfile(
          id: 'user-1',
          username: 'alice',
          displayName: 'Alice',
          bio: 'Me',
          createdAt: DateTime.utc(2026, 1, 1),
        ),
        UserProfile(
          id: 'user-2',
          username: 'bob_sec',
          displayName: 'Bob',
          bio: 'E2EE fan',
          createdAt: DateTime.utc(2026, 1, 1),
        ),
      ],
    );

    await tester.pumpWidget(
      MaterialApp(
        home: UserSearchScreen(profileRepository: repo),
      ),
    );

    await tester.enterText(find.byType(TextField), '@bob');
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();

    expect(find.text('Bob'), findsOneWidget);
    expect(find.text('@bob_sec'), findsOneWidget);
    expect(find.text('E2EE fan'), findsOneWidget);
  });
}
