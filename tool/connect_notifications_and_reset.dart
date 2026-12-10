import 'dart:io';

String once(
    String source,
    RegExp pattern,
    String replacement,
    String label,
    ) {
  final matches = pattern.allMatches(source).toList();

  if (matches.length != 1) {
    throw StateError(
      'Cannot identify $label. No project files changed.',
    );
  }

  final match = matches.single;

  return source.replaceRange(
    match.start,
    match.end,
    replacement,
  );
}

String patchHome(String source) {
  if (source.contains('// MYREPAIR_NOTIFICATION_BELL_V1')) {
    return source;
  }

  source = once(
    source,
    RegExp(
      r'onPressed:\s*\(\)\s*\{\s*\}\s*,\s*'
      r'(?=icon:\s*const\s+Icon\(\s*'
      r'Icons\.notifications_none_rounded)',
    ),
    'onPressed: () => Navigator.of(context).push<void>('
        'MaterialPageRoute<void>('
        'builder: (_) => const NotificationsScreen())),\n',
    'the empty reporter notification callback',
  );

  return "// MYREPAIR_NOTIFICATION_BELL_V1\n"
      "import 'notifications_screen.dart';\n"
      "$source";
}

String patchSignIn(String source) {
  if (source.contains('// MYREPAIR_RECOVERY_BUTTON_V1')) {
    return source;
  }

  final label = RegExp(
    r"child:\s*const\s*Text\(\s*'Forgot password\?'\s*\)",
  );

  final matches = label.allMatches(source).toList();

  if (matches.length != 1) {
    throw StateError(
      'Cannot identify Forgot password. No files changed.',
    );
  }

  final end = matches.single.start;
  final start = source.lastIndexOf('onPressed:', end);

  if (start < 0 ||
      !source.substring(start, end).contains('ScaffoldMessenger')) {
    throw StateError(
      'Forgot password differs from the expected placeholder. '
          'No files changed.',
    );
  }

  source = source.replaceRange(
    start,
    end,
    'onPressed: _busy ? null : _forgotPassword,\n',
  );

  const method = r'''
  Future<void> _forgotPassword() async {
    if (_busy) {
      return;
    }

    FocusScope.of(context).unfocus();

    setState(() {
      _busy = true;
      _error = null;
    });

    try {
      final email = await Navigator.of(context).push<String>(
        MaterialPageRoute<String>(
          builder: (_) => ForgotPasswordScreen(
            initialEmail: _email.text.trim(),
          ),
        ),
      );

      if (!mounted || email == null) {
        return;
      }

      _email.text = email;
      _password.clear();

      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Password changed. Sign in with your new password.',
          ),
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

''';

  final build = RegExp(
    r'  @override\s+Widget build\(BuildContext context\) \{',
  );

  final found = build.allMatches(source).toList();

  if (found.length != 1) {
    throw StateError(
      'Cannot identify the sign-in build method. No files changed.',
    );
  }

  source = source.replaceRange(
    found.single.start,
    found.single.start,
    method,
  );

  return "// MYREPAIR_RECOVERY_BUTTON_V1\n"
      "import 'forgot_password_screen.dart';\n"
      "$source";
}

void main() {
  final home = File('lib/screens/home_screen.dart');
  final login = File('lib/screens/sign_in_screen.dart');

  for (final file in [
    home,
    login,
    File('lib/services/local_database.dart'),
    File('lib/services/backend_service.dart'),
  ]) {
    if (!file.existsSync()) {
      throw StateError(
        'Run this from your Flutter project folder. '
            'Missing ${file.path}. No files changed.',
      );
    }
  }

  final changes = <String, String>{
    ...payload,
    home.path: patchHome(home.readAsStringSync()),
    login.path: patchSignIn(login.readAsStringSync()),
  };

  final originals = <String, String?>{
    for (final path in changes.keys)
      path: File(path).existsSync()
          ? File(path).readAsStringSync()
          : null,
  };

  final changed = changes.entries.where((entry) {
    return originals[entry.key]
        ?.replaceAll('\r\n', '\n')
        .trim() !=
        entry.value.replaceAll('\r\n', '\n').trim();
  }).toList();

  if (changed.isEmpty) {
    print(
      'Notifications and password recovery are already connected.',
    );
    return;
  }

  final backup = Directory.systemTemp.createTempSync(
    'myrepair-notification-recovery-',
  );

  for (final entry in changed) {
    if (originals[entry.key] != null) {
      final copy = File('${backup.path}/${entry.key}');
      copy.parent.createSync(recursive: true);
      copy.writeAsStringSync(originals[entry.key]!);
    }
  }

  try {
    for (final entry in changed) {
      final file = File(entry.key);
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(entry.value);
    }
  } catch (_) {
    for (final entry in changed) {
      final original = originals[entry.key];
      final file = File(entry.key);

      if (original != null) {
        file.writeAsStringSync(original);
      } else if (file.existsSync()) {
        file.deleteSync();
      }
    }

    rethrow;
  }

  print('Notification screen and password recovery connected.');
  print('Backup: ${backup.path}');
  print(
    'Next: configure the Supabase Reset Password '
        'email template and Auth SMTP.',
  );
}

const payload = <String, String>{
  'lib/services/password_reset_service.dart': r'''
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
''',

  'lib/screens/forgot_password_screen.dart': r'''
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
''',

  'lib/screens/notifications_screen.dart': r'''
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';

import '../models/report.dart';
import '../services/auth_service.dart';
import '../services/local_database.dart';
import '../services/report_store.dart';
import '../services/shared_reports.dart';
import '../services/shared_work_orders.dart';
import 'reporter_report_details.dart';

class _Notice {
  const _Notice(
    this.reportId,
    this.title,
    this.detail,
    this.at,
  );

  final String reportId;
  final String title;
  final String detail;
  final DateTime? at;

  String get id => jsonEncode([
    reportId,
    title,
    detail,
    at?.toUtc().toIso8601String(),
  ]);
}

List<_Notice> _notices(
  ReportStore store,
  String email,
) {
  final items = <String, _Notice>{};

  for (final report in store.forReporter(email)) {
    final events = [
      ...store.timelineForReport(report.id),
    ];

    if (report.reviewedAt != null) {
      events.add(
        ReportTimelineEvent(
          title: 'Coordinator reviewed your report',
          detail: 'Priority: '
              '${report.coordinatorPriority?.label ?? 'Under review'}',
          at: report.reviewedAt,
        ),
      );
    }

    for (final feedback in report.repairFeedback) {
      if (feedback.reviewedAt != null) {
        events.add(
          ReportTimelineEvent(
            title: 'Coordinator reviewed your feedback',
            detail: feedback.comment,
            at: feedback.reviewedAt,
          ),
        );
      }
    }

    for (final event in events) {
      final item = _Notice(
        report.id,
        event.title,
        event.detail,
        event.at,
      );

      items[item.id] = item;
    }
  }

  final result = items.values.toList();

  result.sort((a, b) {
    final date = (b.at ?? DateTime(1970))
        .compareTo(a.at ?? DateTime(1970));

    return date == 0
        ? a.id.compareTo(b.id)
        : date;
  });

  return result.take(200).toList();
}

class NotificationsScreen extends StatefulWidget {
  const NotificationsScreen({super.key});

  @override
  State<NotificationsScreen> createState() =>
      _NotificationsScreenState();
}

class _NotificationsScreenState
    extends State<NotificationsScreen> {
  final _store = ReportStore.instance;
  final _owner = AuthService.current?.id;

  Set<String> _read = {};

  bool _loaded = false;
  bool _saving = false;
  bool _opening = false;
  bool _unreadOnly = false;

  String? _error;

  bool get _owns =>
      _owner != null &&
      AuthService.current?.id == _owner &&
      AuthService.current?.role == UserRole.reporter;

  String get _key =>
      'myrepair.notifications.read.v1.$_owner';

  @override
  void initState() {
    super.initState();

    unawaited(_loadRead());
    unawaited(_store.refreshSharedData());
  }

  Future<void> _loadRead() async {
    if (!_owns) {
      return;
    }

    try {
      final row = await LocalDatabase.instance.readRecord(
        _key,
      );

      final ids = row?['ids'];

      if (!mounted || !_owns) {
        return;
      }

      setState(() {
        _read = ids is List
            ? ids.whereType<String>().toSet()
            : <String>{};

        _loaded = true;
        _error = null;
      });
    } catch (_) {
      if (mounted && _owns) {
        setState(() {
          _error =
              'Could not load read status from this device. '
              'Tap Retry.';
        });
      }
    }
  }

  Future<void> _markRead(
    Iterable<String> ids,
  ) async {
    if (!_owns || !_loaded || _saving) {
      return;
    }

    final allowed = _notices(
      _store,
      AuthService.current!.email,
    ).map((event) => event.id).toSet();

    final next = {
      ..._read,
      ...ids,
    }.intersection(allowed);

    setState(() => _saving = true);

    try {
      await LocalDatabase.instance.writeRecord(
        _key,
        {'ids': next.toList()},
      );

      if (mounted && _owns) {
        setState(() {
          _read = next;
          _error = null;
        });
      }
    } catch (_) {
      if (mounted && _owns) {
        setState(() {
          _error =
              'Could not save read status on this device.';
        });
      }
    } finally {
      if (mounted) {
        setState(() => _saving = false);
      }
    }
  }

  Future<void> _open(_Notice item) async {
    if (_opening || !_owns) {
      return;
    }

    setState(() => _opening = true);

    try {
      await _markRead([item.id]);

      if (!mounted || !_owns) {
        return;
      }

      await Navigator.of(context).push<void>(
        MaterialPageRoute<void>(
          builder: (_) => ReporterReportDetailsScreen(
            reportId: item.reportId,
          ),
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _opening = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        _store,
        AuthService.account,
      ]),
      builder: (context, _) {
        if (!_owns) {
          return Scaffold(
            appBar: AppBar(
              title: const Text('Notifications'),
            ),
            body: const Center(
              child: Text(
                'Sign in with your reporter account.',
              ),
            ),
          );
        }

        final notices = _notices(
          _store,
          AuthService.current!.email,
        );

        final unread = notices
            .where((notice) => !_read.contains(notice.id))
            .length;

        final shown = _unreadOnly
            ? notices
                .where(
                  (notice) => !_read.contains(notice.id),
                )
                .toList()
            : notices;

        final loading =
            _store.sharedReports.status ==
                SharedReportsStatus.loading ||
            _store.sharedWorkOrders.status ==
                SharedWorkOrdersStatus.loading;

        final stale =
            _store.sharedReports.lastError != null ||
            _store.sharedWorkOrders.lastError != null ||
            _store.sharedReports.showingCache ||
            _store.sharedWorkOrders.showingCache;

        return Scaffold(
          appBar: AppBar(
            title: const Text('Notifications'),
            actions: [
              IconButton(
                tooltip: 'Refresh updates',
                onPressed: loading
                    ? null
                    : _store.refreshSharedData,
                icon: const Icon(Icons.refresh),
              ),
            ],
          ),
          body: Column(
            children: [
              if (loading)
                const LinearProgressIndicator(),
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 8,
                ),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  crossAxisAlignment:
                      WrapCrossAlignment.center,
                  children: [
                    ChoiceChip(
                      label: const Text('All'),
                      selected: !_unreadOnly,
                      onSelected: (_) {
                        setState(() {
                          _unreadOnly = false;
                        });
                      },
                    ),
                    ChoiceChip(
                      label: Text('Unread ($unread)'),
                      selected: _unreadOnly,
                      onSelected: (_) {
                        setState(() {
                          _unreadOnly = true;
                        });
                      },
                    ),
                    TextButton(
                      onPressed:
                          !_loaded ||
                              _saving ||
                              unread == 0
                          ? null
                          : () => _markRead(
                              notices.map(
                                (notice) => notice.id,
                              ),
                            ),
                      child: Text(
                        _saving ? 'Saving…' : 'Read all',
                      ),
                    ),
                  ],
                ),
              ),
              if (stale)
                const Padding(
                  padding: EdgeInsets.all(12),
                  child: Text(
                    'Showing available updates. '
                    'Refresh when your connection returns.',
                  ),
                ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(_error!),
                      ),
                      TextButton(
                        onPressed:
                            _saving ? null : _loadRead,
                        child: const Text('Retry'),
                      ),
                    ],
                  ),
                ),
              Expanded(
                child: shown.isEmpty
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Text(
                            loading
                                ? 'Loading your updates…'
                                : _unreadOnly
                                    ? 'You have read all available updates.'
                                    : 'No updates yet. Notifications appear '
                                        'as your reports progress.',
                          ),
                        ),
                      )
                    : ListView.separated(
                        padding: const EdgeInsets.all(16),
                        itemCount: shown.length,
                        separatorBuilder: (_, index) {
                          return const SizedBox(
                            height: 8,
                          );
                        },
                        itemBuilder: (context, index) {
                          final item = shown[index];
                          final isUnread =
                              !_read.contains(item.id);

                          final time = item.at?.toLocal();

                          final date = time == null
                              ? 'Time not recorded'
                              : '${MaterialLocalizations.of(context).formatShortDate(time)} '
                                  '${TimeOfDay.fromDateTime(time).format(context)}';

                          return Card(
                            child: ListTile(
                              isThreeLine: true,
                              leading: Icon(
                                isUnread
                                    ? Icons.notifications_active_outlined
                                    : Icons.notifications_none_outlined,
                                color: isUnread
                                    ? Theme.of(context)
                                        .colorScheme.primary
                                    : Colors.grey,
                              ),
                              title: Text(
                                '${item.reportId} · ${item.title}',
                                maxLines: 1,
                                overflow:
                                    TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontWeight: isUnread
                                      ? FontWeight.bold
                                      : FontWeight.normal,
                                ),
                              ),
                              subtitle: Text(
                                '${item.detail}\n$date',
                                maxLines: 2,
                                overflow:
                                    TextOverflow.ellipsis,
                              ),
                              trailing: const Icon(
                                Icons.chevron_right,
                              ),
                              onTap:
                                  _opening || _saving
                                  ? null
                                  : () => _open(item),
                            ),
                          );
                        },
                      ),
              ),
              const Padding(
                padding: EdgeInsets.all(12),
                child: Text(
                  'Latest 200 report updates. '
                  'Read status is saved on this device.',
                  style: TextStyle(fontSize: 11),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
''',
};