import 'dart:io';

String once(String text, String old, String replacement) {
  if (RegExp(RegExp.escape(old)).allMatches(text).length != 1) {
    throw StateError('Expected exactly one: $old');
  }

  return text.replaceFirst(old, replacement);
}

String member(
    String text,
    String marker,
    String replacement,
    ) {
  if (RegExp(RegExp.escape(marker)).allMatches(text).length != 1) {
    throw StateError('Cannot locate $marker');
  }

  final start = text.indexOf(marker);
  final end = text.indexOf('\n  }', start);

  if (end < 0) {
    throw StateError('Cannot locate the end of $marker');
  }

  return text.replaceRange(start, end + 4, replacement);
}

int widgetEnd(String text, int start) {
  var depth = 0;
  String? quote;

  for (var i = text.indexOf('(', start); i < text.length; i++) {
    final c = text[i];

    if (quote != null) {
      if (c == r'\') {
        i++;
        continue;
      }

      if (c == quote) quote = null;
      continue;
    }

    if (c == "'" || c == '"') {
      quote = c;
      continue;
    }

    if (c == '(') depth++;
    if (c == ')' && --depth == 0) return i + 1;
  }

  throw StateError('Cannot locate widget end.');
}

String button(
    String text,
    String key,
    String replacement,
    ) {
  final position = text.indexOf("'$key'");

  if (position < 0) {
    throw StateError('Missing button $key');
  }

  final start = text.lastIndexOf(
    'FilledButton.icon(',
    position,
  );

  if (start < 0) {
    throw StateError('Missing FilledButton for $key');
  }

  return text.replaceRange(
    start,
    widgetEnd(text, start),
    replacement,
  );
}

void main() {
  if (!File('pubspec.yaml').existsSync() ||
      !File('lib/services/report_review_service.dart').existsSync()) {
    throw StateError(
      'Run in the project folder after creating report_review_service.dart.',
    );
  }

  const paths = [
    'lib/services/shared_reports.dart',
    'lib/services/report_store.dart',
    'lib/screens/management_report_screen.dart',
  ];

  final originals = {
    for (final p in paths) p: File(p).readAsStringSync(),
  };

  var feed = originals[paths[0]]!.replaceAll('\r\n', '\n');
  var store = originals[paths[1]]!.replaceAll('\r\n', '\n');
  var screen = originals[paths[2]]!.replaceAll('\r\n', '\n');

  feed = once(
    feed,
    '  final List<Report> _reports = [];',
    '''  final List<Report> _reports = [];
  final Map<String, Map<String, dynamic>> _rowsById = {};''',
  );

  feed = once(
    feed,
    '    _reports.clear();',
    '    _reports.clear();\n    _rowsById.clear();',
  );

  feed = once(
    feed,
    '  List<Report> get reports => List.unmodifiable(_reports);',
    '''  List<Report> get reports => List.unmodifiable(_reports);

  int? versionFor(String id) {
    final value = _rowsById[id]?['version'];
    return value is num && value >= 1 ? value.toInt() : null;
  }

  void acceptSavedReview(Map<String, dynamic> row) {
    final user = _user;

    if (user?.id == null || !_current(_generation, user!.id!)) {
      throw StateError(
        'Your account changed. Sign in again to view the review.',
      );
    }

    _apply([
      ..._rowsById.values.where((item) => item['id'] != row['id']),
      row,
    ], user);

    _saveCache(
      _rowsById.values.toList(),
      user.id!,
      _generation,
    );

    notifyListeners();
  }''',
  );

  feed = member(
    feed,
    '  void _apply(',
    '''  void _apply(
    List<Map<String, dynamic>> rows,
    AppUser user,
  ) {
    if (user.role != UserRole.management &&
        rows.any((row) => row['reporter_id'] != user.id)) {
      throw const FormatException(
        'Reports belong to another account.',
      );
    }

    final unique = <String, Map<String, dynamic>>{};

    for (final row in rows) {
      final id = row['id'] as String;
      final previous = _rowsById[id];

      final oldVersion =
          (previous?['version'] as num?)?.toInt() ?? 0;
      final newVersion =
          (row['version'] as num?)?.toInt() ?? 0;

      unique[id] = oldVersion > newVersion ? previous! : row;
    }

    final reports = unique.values
        .map(ReportSubmissionService.decodeReport)
        .toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));

    _rowsById
      ..clear()
      ..addAll(unique);

    _reports
      ..clear()
      ..addAll(reports);
  }''',
  );

  feed = once(
    feed,
    '_saveCache(rows, user.id!, generation);',
    '_saveCache(_rowsById.values.toList(), user.id!, generation);',
  );

  if (!store.contains("import 'dart:async';")) {
    store = "import 'dart:async';\n" + store;
  }

  store = once(
    store,
    "import 'shared_reports.dart';",
    "import 'shared_reports.dart';\n"
        "import 'report_review_service.dart';",
  );

  store = once(
    store,
    '  Report saveReview(',
    '''  Future<SavedReportReview> saveSharedReview(
    ReportReviewRequest request,
  ) async {
    final saved = await ReportReviewService.save(request);

    sharedReports.acceptSavedReview(saved.row);
    unawaited(sharedReports.refresh());

    return saved;
  }

  Report saveReview(''',
  );

  screen = once(
    screen,
    "import 'package:flutter/services.dart';",
    "import 'package:flutter/services.dart';\n"
        "import 'package:supabase_flutter/supabase_flutter.dart' as sb;\n"
        "import '../services/report_review_service.dart';",
  );

  screen = once(
    screen,
    '  bool _openingAssignment = false;',
    '''  bool _openingAssignment = false;
  bool _savingReview = false;
  int? _reviewVersion;
  ReportReviewRequest? _pendingReview;''',
  );

  final initStart =
  screen.indexOf('  void didChangeDependencies()');
  final initEnd = screen.indexOf('\n  }', initStart) + 4;

  if (initStart < 0 || initEnd < 4) {
    throw StateError('Missing review initialization.');
  }

  var init = screen.substring(initStart, initEnd);

  init = once(
    init,
    '    _minutes.text =',
    "    _reviewVersion = ReportStore.instance.sharedReports"
        ".versionFor(_id ?? '');\n\n    _minutes.text =",
  );

  screen = screen.replaceRange(initStart, initEnd, init);

  screen = member(
    screen,
    '  void _saveReview(',
    r'''  Future<void> _saveReview(Report report) async {
    if (_savingReview) return;

    final form = _form.currentState;
    if (form == null || !form.validate()) return;

    final store = ReportStore.instance;
    final priority = _priority.currentState!.value!;
    final minutes = int.parse(_minutes.text.trim());

    setState(() => _savingReview = true);

    try {
      if (store.usesSharedReports) {
        final userId = AuthService.current?.id;
        final version = _reviewVersion;

        if (userId == null || version == null) {
          throw StateError(
            'Refresh the report list and reopen this request before saving.',
          );
        }

        if (_pendingReview == null ||
            !_pendingReview!.matches(
              userId, report.id, priority, minutes, version,
            )) {
          _pendingReview = ReportReviewRequest(
            userId: userId,
            reportId: report.id,
            priority: priority,
            estimatedMinutes: minutes,
            expectedVersion: version,
          );
        }

        final saved =
            await store.saveSharedReview(_pendingReview!);

        if (!mounted) return;

        _reviewVersion = saved.version;
        _pendingReview = null;
      } else {
        store.saveReview(
          report.id,
          priority: priority,
          estimatedMinutes: minutes,
        );
      }

      if (mounted) {
        _showError(
          'Saved ${priority.label} priority and '
          '$minutes minutes for ${report.id}.',
        );
      }
    } on sb.PostgrestException catch (error) {
      if (error.code == 'PT409') {
        _pendingReview = null;
        await store.sharedReports.refresh();

        if (!mounted) return;

        final latest = store.byId(report.id);
        _reviewVersion =
            store.sharedReports.versionFor(report.id);

        if (latest != null) {
          _minutes.text =
              latest.estimatedMinutes?.toString() ?? '30';
          _priority.currentState
              ?.didChange(latest.coordinatorPriority);
        }

        _showError(
          'The report changed. Check the latest saved '
          'review before saving again.',
        );
      } else {
        if (error.code == '22023') _pendingReview = null;
        if (mounted) _showError(error.message);
      }
    } on StateError catch (error) {
      if (mounted) _showError(error.message.toString());
    } on ArgumentError catch (error) {
      if (mounted) _showError(error.message.toString());
    } catch (_) {
      if (mounted) {
        _showError(
          'Could not confirm the review save. '
          'Check your connection and retry Save Review.',
        );
      }
    } finally {
      if (mounted) {
        setState(() => _savingReview = false);
      }
    }
  }''',
  );

  screen = button(
    screen,
    'save-review',
    '''FilledButton.icon(
    key: const ValueKey('save-review'),
    onPressed: _savingReview
        ? null
        : () => _saveReview(report),
    icon: _savingReview
        ? const SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(strokeWidth: 2),
          )
        : const Icon(Icons.save_outlined),
    label: Text(
      _savingReview ? 'Saving review...' : 'Save Review',
    ),
  )''',
  );

  screen = button(
    screen,
    'assign-technician',
    '''FilledButton.icon(
    key: const ValueKey('assign-technician'),
    onPressed: _savingReview ||
            _openingAssignment ||
            ReportStore.instance.usesSharedReports
        ? null
        : () => _openAssignment(report),
    icon: const Icon(Icons.engineering_outlined),
    label: Text(
      _openingAssignment ? 'Opening...' : 'Assign Technician',
    ),
  )''',
  );

  final formKey = screen.indexOf('key: _form');
  final formStart = screen.lastIndexOf('Form(', formKey);

  if (formKey < 0 || formStart < 0) {
    throw StateError('Missing coordinator review form.');
  }

  final formEnd = widgetEnd(screen, formStart);
  final form = screen.substring(formStart, formEnd);

  screen = screen.replaceRange(
    formStart,
    formEnd,
    'AbsorbPointer(absorbing: _savingReview, child: $form)',
  );

  final footer = RegExp(
    r'(Text\(\s*)(report\.status\s*==\s*ReportStatus\.needsInfo\s*\?)',
  );

  if (footer.allMatches(screen).length != 1) {
    throw StateError('Missing assignment hint.');
  }

  screen = screen.replaceFirstMapped(
    footer,
        (m) =>
    "${m[1]}ReportStore.instance.usesSharedReports "
        "? 'Technician assignment is temporarily unavailable.' "
        ": ${m[2]}",
  );

  final updated = {
    paths[0]: feed,
    paths[1]: store,
    paths[2]: screen,
  };

  final backup = Directory.systemTemp.createTempSync(
    'myrepair-review-backup-',
  );

  for (final entry in originals.entries) {
    final name = entry.key.replaceAll('/', '_');

    File('${backup.path}/$name.bak')
        .writeAsStringSync(entry.value);
  }

  stdout.writeln('Backup: ${backup.path}');

  try {
    for (final entry in updated.entries) {
      File(entry.key).writeAsStringSync(entry.value);
    }
  } catch (_) {
    for (final entry in originals.entries) {
      File(entry.key).writeAsStringSync(entry.value);
    }
    rethrow;
  }

  stdout.writeln('Save Review is connected to Supabase.');
}