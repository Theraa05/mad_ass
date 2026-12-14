import 'package:supabase_flutter/supabase_flutter.dart' as sb;

/// Uses an isolated client so recovery never signs the main app in.
class PasswordResetService {
  PasswordResetService(this.client);

  final sb.SupabaseClient client;

  String? email;
  String? _verifiedId;

  bool _busy = false;
  bool _disposed = false;

  Future<T> _run<T>(Future<T> Function() action) async {
    if (_disposed) {
      throw StateError('Open password recovery again.');
    }

    if (_busy) {
      throw StateError('Wait for the current request.');
    }

    _busy = true;

    try {
      return await action();
    } finally {
      _busy = false;
    }
  }

  Future<void> sendCode(String input) => _run(() async {
    final address = input.trim().toLowerCase();

    if (!RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$')
        .hasMatch(address)) {
      throw ArgumentError(
        'Enter your registered email address.',
      );
    }

    await client.auth.signOut(
      scope: sb.SignOutScope.local,
    );

    email = null;
    _verifiedId = null;

    await client.auth.resetPasswordForEmail(address);

    email = address;
  });

  Future<void> reset(
    String code,
    String password,
  ) => _run(() async {
    final address = email;

    if (address == null) {
      throw StateError('Request a reset code first.');
    }

    if (!RegExp(r'^\d{6,10}$').hasMatch(code.trim())) {
      throw ArgumentError(
        'Enter the numeric code from your reset email.',
      );
    }

    if (password.length < 8) {
      throw ArgumentError(
        'Use at least 8 characters for your new password.',
      );
    }

    if (_verifiedId == null) {
      final result = await client.auth.verifyOTP(
        email: address,
        token: code.trim(),
        type: sb.OtpType.recovery,
      );

      final user = result.user;

      if (user == null ||
          result.session?.user.id != user.id ||
          user.email?.toLowerCase() != address ||
          client.auth.currentUser?.id != user.id) {
        throw StateError(
          'The reset code could not be verified. '
          'Request a new code.',
        );
      }

      _verifiedId = user.id;
    }

    final id = _verifiedId!;

    if (client.auth.currentUser?.id != id ||
        client.auth.currentUser?.email?.toLowerCase() !=
            address) {
      _verifiedId = null;

      throw StateError(
        'Your recovery session changed. Request a new code.',
      );
    }

    final result = await client.auth.updateUser(
      sb.UserAttributes(password: password),
    );

    if (result.user?.id != id ||
        client.auth.currentUser?.id != id) {
      throw StateError(
        'Could not confirm the change. '
        'Try signing in with the new password.',
      );
    }

    email = null;
    _verifiedId = null;

    try {
      await client.auth.signOut(
        scope: sb.SignOutScope.local,
      );
    } catch (_) {}
  });

  Future<void> close() async {
    if (_disposed) {
      return;
    }

    _disposed = true;

    try {
      await client.auth.signOut(
        scope: sb.SignOutScope.local,
      );
    } catch (_) {}

    await client.dispose();
  }
}
