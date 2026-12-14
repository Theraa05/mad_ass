import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as sb;

import '../services/backend_service.dart';
import '../services/password_reset_service.dart';
import '../widgets/common.dart';

class ForgotPasswordScreen extends StatefulWidget {
  const ForgotPasswordScreen({
    super.key,
    this.initialEmail = '',
  });

  final String initialEmail;

  @override
  State<ForgotPasswordScreen> createState() =>
      _ForgotPasswordScreenState();
}

class _ForgotPasswordScreenState
    extends State<ForgotPasswordScreen> {
  late final _email = TextEditingController(
    text: widget.initialEmail,
  );

  final _code = TextEditingController();
  final _password = TextEditingController();
  final _confirm = TextEditingController();

  late final _service = PasswordResetService(
    sb.SupabaseClient(
      BackendService.projectUrl,
      BackendService.publishableKey,
      authOptions: const sb.AuthClientOptions(
        autoRefreshToken: false,
        authFlowType: sb.AuthFlowType.implicit,
      ),
    ),
  );

  Timer? _timer;

  bool _busy = false;
  bool _sent = false;
  bool _hide = true;

  int _seconds = 0;

  String? _error;

  @override
  void dispose() {
    _timer?.cancel();

    _email.dispose();
    _code.dispose();
    _password.dispose();
    _confirm.dispose();

    unawaited(_service.close());

    super.dispose();
  }

  void _cooldown() {
    _timer?.cancel();
    _seconds = 60;

    _timer = Timer.periodic(
      const Duration(seconds: 1),
      (timer) {
        if (!mounted) {
          timer.cancel();
          return;
        }

        setState(() => _seconds--);

        if (_seconds <= 0) {
          timer.cancel();
        }
      },
    );
  }

  String _message(Object error) => switch (error) {
    sb.AuthException e => e.message,
    ArgumentError e => '${e.message}',
    StateError e => e.message,
    _ => 'Could not connect. '
        'Check your connection and try again.',
  };

  Future<void> _send() async {
    if (_busy || _seconds > 0) {
      return;
    }

    setState(() {
      _busy = true;
      _error = null;
    });

    try {
      await _service.sendCode(_email.text);

      if (!mounted) {
        return;
      }

      setState(() {
        _sent = true;
        _code.clear();
        _cooldown();
      });
    } catch (error) {
      if (mounted) {
        setState(() => _error = _message(error));
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _reset() async {
    if (_busy) {
      return;
    }

    if (_password.text != _confirm.text) {
      setState(() {
        _error = 'The new passwords do not match.';
      });
      return;
    }

    final email = _service.email;

    setState(() {
      _busy = true;
      _error = null;
    });

    try {
      await _service.reset(
        _code.text,
        _password.text,
      );

      if (mounted) {
        Navigator.of(context).pop(email);
      }
    } catch (error) {
      if (mounted) {
        setState(() => _error = _message(error));
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_busy,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Reset password'),
          automaticallyImplyLeading: !_busy,
        ),
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              maxWidth: 560,
            ),
            child: ListView(
              padding: const EdgeInsets.all(24),
              children: [
                const Icon(Icons.lock_reset, size: 56),
                const SizedBox(height: 16),
                const Text(
                  'Get back into MYREPAIR',
                  style: TextStyle(
                    fontSize: 24,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 8),
                const Text(
                  'Enter your registered email. '
                  'We will send a code so you can '
                  'choose a new password.',
                ),
                const FieldLabel('Email address'),
                TextField(
                  controller: _email,
                  readOnly: _sent || _busy,
                  keyboardType: TextInputType.emailAddress,
                  autocorrect: false,
                  enableSuggestions: false,
                  decoration: const InputDecoration(
                    hintText: 'Your registered email',
                    prefixIcon: Icon(Icons.email_outlined),
                  ),
                ),
                const SizedBox(height: 16),
                if (!_sent)
                  FilledButton.icon(
                    onPressed: _busy || _seconds > 0
                        ? null
                        : _send,
                    icon: const Icon(Icons.mail_outline),
                    label: Text(
                      _busy
                          ? 'Sending…'
                          : _seconds > 0
                              ? 'Wait ${_seconds}s'
                              : 'Send reset code',
                    ),
                  )
                else ...[
                  const Text(
                    'If this email belongs to an account, '
                    'a reset code has been sent. '
                    'Check Inbox and Spam/Junk.',
                  ),
                  const FieldLabel('Email reset code'),
                  TextField(
                    controller: _code,
                    enabled: !_busy,
                    keyboardType: TextInputType.number,
                    maxLength: 10,
                    inputFormatters: [
                      FilteringTextInputFormatter.digitsOnly,
                    ],
                    decoration: const InputDecoration(
                      hintText: 'Enter the code from your email',
                    ),
                  ),
                  const FieldLabel('New password'),
                  TextField(
                    controller: _password,
                    enabled: !_busy,
                    obscureText: _hide,
                    autofillHints: const [
                      AutofillHints.newPassword,
                    ],
                    decoration: InputDecoration(
                      hintText: 'At least 8 characters',
                      suffixIcon: IconButton(
                        tooltip: _hide
                            ? 'Show passwords'
                            : 'Hide passwords',
                        onPressed: () {
                          setState(() => _hide = !_hide);
                        },
                        icon: Icon(
                          _hide
                              ? Icons.visibility_off_outlined
                              : Icons.visibility_outlined,
                        ),
                      ),
                    ),
                  ),
                  const FieldLabel('Confirm new password'),
                  TextField(
                    controller: _confirm,
                    enabled: !_busy,
                    obscureText: _hide,
                    autofillHints: const [
                      AutofillHints.newPassword,
                    ],
                    decoration: const InputDecoration(
                      hintText: 'Enter the new password again',
                    ),
                  ),
                  const SizedBox(height: 24),
                  FilledButton.icon(
                    onPressed: _busy ? null : _reset,
                    icon: const Icon(Icons.lock_reset),
                    label: Text(
                      _busy
                          ? 'Updating password…'
                          : 'Reset password',
                    ),
                  ),
                  TextButton(
                    onPressed: _busy || _seconds > 0
                        ? null
                        : _send,
                    child: Text(
                      _seconds > 0
                          ? 'Resend code in ${_seconds}s'
                          : 'Resend code',
                    ),
                  ),
                  TextButton(
                    onPressed: _busy
                        ? null
                        : () {
                            setState(() {
                              _sent = false;
                              _code.clear();
                              _password.clear();
                              _confirm.clear();
                              _error = null;
                            });
                          },
                    child: const Text('Use a different email'),
                  ),
                ],
                if (_busy)
                  const Padding(
                    padding: EdgeInsets.all(16),
                    child: Center(
                      child: CircularProgressIndicator(),
                    ),
                  ),
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 16),
                    child: Text(
                      _error!,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
