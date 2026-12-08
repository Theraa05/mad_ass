import 'dart:async';

import 'package:flutter/foundation.dart' show debugPrint, ValueNotifier;
import 'package:supabase_flutter/supabase_flutter.dart' as sb;

import 'backend_service.dart';

enum UserRole { reporter, management, technician }

class AppUser {
  final String email;
  final UserRole role;
  final String? id;
  final String? technicianId;
  final String? _name;

  const AppUser(
    this.email,
    this.role, {
    this.id,
    this.technicianId,
    String? displayName,
  }) : _name = displayName;

  String get displayName {
    final savedName = _name?.trim();
    if (savedName != null && savedName.isNotEmpty) {
      return savedName;
    }

    final name = email.split('@').first;
    if (name.isEmpty) return 'there';

    return name[0].toUpperCase() + name.substring(1);
  }

  factory AppUser.fromProfile(
    Map<String, dynamic> profile, {
    required String expectedId,
    required String expectedEmail,
  }) {
    final email = profile['email'];

    if (profile['id'] != expectedId ||
        email is! String ||
        email.trim().toLowerCase() != expectedEmail.trim().toLowerCase()) {
      throw StateError('Your account profile does not match your sign-in.');
    }

    final role = switch (profile['role']) {
      'reporter' => UserRole.reporter,
      'management' => UserRole.management,
      'technician' => UserRole.technician,
      _ => throw StateError(
        'Your account role is not recognised. '
        'Contact the coordinator.',
      ),
    };

    final rawTechnicianId = profile['technician_id'];
    String? technicianId;

    if (role == UserRole.technician) {
      if (rawTechnicianId is! String || rawTechnicianId.trim().isEmpty) {
        throw StateError('Your account is not linked to a technician.');
      }

      technicianId = rawTechnicianId.trim();
    } else if (rawTechnicianId != null) {
      throw StateError('Your account role and technician link do not match.');
    }

    final name = profile['display_name'];

    return AppUser(
      email.trim().toLowerCase(),
      role,
      id: expectedId,
      technicianId: technicianId,
      displayName: name is String ? name : null,
    );
  }
}

class AuthService {
  // UI session. Backend permissions use the Supabase session.
  static final account = ValueNotifier<AppUser?>(null);
  static AppUser? get current => account.value;
  static set current(AppUser? user) => account.value = user;

  static bool _backendReady = false;
  static bool _signingIn = false;
  static int _generation = 0;

  static Future<void>? _opening;
  static StreamSubscription<sb.AuthState>? _sessionEvents;

  static Future<void> initialize() async {
    if (_backendReady) return;

    final opening = _opening ??= _initializeBackend();

    try {
      await opening;
    } catch (_) {
      if (identical(_opening, opening)) {
        _opening = null;
      }
      rethrow;
    }
  }

  static Future<void> _initializeBackend() async {
    await BackendService.initialize();
    _backendReady = true;

    _sessionEvents ??= BackendService.client.auth.onAuthStateChange.listen(
      (state) {
        final user = current;

        if (state.event == sb.AuthChangeEvent.signedOut ||
            (user != null && state.session?.user.id != user.id)) {
          current = null;
        }
      },
      onError: (Object error, StackTrace stack) {
        debugPrint('Authentication session error: $error');
      },
    );
  }

  static Future<AppUser> signIn(
    String email, {
    required String password,
  }) async {
    if (_signingIn) {
      throw StateError('A sign-in is already running.');
    }

    if (password.isEmpty) {
      throw ArgumentError('Enter your password.');
    }

    _signingIn = true;
    final generation = ++_generation;
    current = null;

    String? authenticatedId;

    try {
      await initialize();

      if (generation != _generation) {
        throw StateError('Sign-in was cancelled. Please try again.');
      }

      if (BackendService.client.auth.currentSession != null) {
        await _clearBackendSession();
      }

      final result = await BackendService.client.auth.signInWithPassword(
        email: email.trim().toLowerCase(),
        password: password,
      );

      final signedIn = result.user;

      if (signedIn == null || signedIn.email == null) {
        throw StateError('Sign-in did not return an account.');
      }

      authenticatedId = signedIn.id;

      final profile = await BackendService.client
          .from('app_users')
          .select('id,email,display_name,role,technician_id')
          .eq('id', signedIn.id)
          .maybeSingle();

      if (profile == null) {
        throw StateError(
          'Your account has not been configured. '
          'Contact the coordinator.',
        );
      }

      final user = AppUser.fromProfile(
        profile,
        expectedId: signedIn.id,
        expectedEmail: signedIn.email!,
      );

      if (generation != _generation ||
          BackendService.client.auth.currentUser?.id != signedIn.id) {
        throw StateError('Sign-in was cancelled. Please try again.');
      }

      current = user;
      return user;
    } catch (_) {
      current = null;

      if (_backendReady &&
          authenticatedId != null &&
          BackendService.client.auth.currentUser?.id == authenticatedId) {
        try {
          await _clearBackendSession();
        } catch (error) {
          debugPrint('Sign-in cleanup failed: $error');
        }
      }

      rethrow;
    } finally {
      _signingIn = false;
    }
  }

  static Future<void> signOut() async {
    _generation++;
    current = null;

    if (_backendReady) {
      await _clearBackendSession();
    }
  }

  static Future<void> _clearBackendSession() async {
    try {
      await BackendService.client.auth.signOut(scope: sb.SignOutScope.local);
    } catch (error) {
      if (BackendService.client.auth.currentSession != null) {
        rethrow;
      }

      debugPrint(
        'Local sign-out completed; '
        'server notification failed: $error',
      );
    }
  }
}
