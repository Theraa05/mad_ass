import 'dart:io';

const installerMarker = '// MYREPAIR_DRAFT_INSTALLER_V2';
const backMarker = '// MYREPAIR_DRAFT_BACK_FIX_V1';
const locationMarker = '// MYREPAIR_DRAFT_MODEL_LOCATION_V1';

String once(
    String source,
    RegExp pattern,
    String Function(Match) replace,
    String label,
    ) {
  final matches = pattern.allMatches(source).toList();

  if (matches.length != 1) {
    throw StateError(
      'Cannot identify $label. The installer was not changed.',
    );
  }

  return source.replaceRange(
    matches.single.start,
    matches.single.end,
    replace(matches.single),
  );
}

String embedded(
    String source,
    String path,
    String Function(String) transform,
    ) {
  final pattern = RegExp(
    "(['\"]${RegExp.escape(path)}['\"]\\s*:\\s*r''')"
        "([\\s\\S]*?)(''')",
  );

  return once(
    source,
    pattern,
        (match) =>
    '${match[1]}${transform(match[2]!)}${match[3]}',
    path,
  );
}

String repairService(String source) {
  if (!source.contains(backMarker)) {
    source = once(
      source,
      RegExp(r'String\?\s+_owner\s*,\s*_id\s*;'),
          (match) => '${match[0]}\n  DateTime? _expiresAt;',
      'draft fields',
    );

    source = once(
      source,
      RegExp(r'void\s+_accountChanged\s*\(\)\s*\{'),
          (match) => '${match[0]}\n    _expiresAt = null;',
      'account reset',
    );

    source = once(
      source,
      RegExp(
        r'Future<void>\s+open\s*\([\s\S]*?'
        r'(?=\n\s*Future<void>\s+_load\s*\()',
      ),
          (_) => newOpen,
      'draft opening',
    );

    source = once(
      source,
      RegExp(
        r'final\s+row\s*=\s*Map<String,\s*dynamic>'
        r'\.from\(raw\s+as\s+Map\)\s*;',
      ),
          (match) =>
      "${match[0]}\n"
          "        _expiresAt = DateTime.tryParse("
          "row['expires_at'] as String? ?? '')?.toUtc();",
      'loaded expiry',
    );

    source = once(
      source,
      RegExp(
        r"_version\s*=\s*\(result\['version'\]\s+as\s+num\)"
        r"\.toInt\(\)\s*;",
      ),
          (match) =>
      "${match[0]}\n"
          "        _expiresAt = DateTime.tryParse("
          "result['expires_at'] as String? ?? '')?.toUtc();",
      'saved expiry',
    );

    source = '$backMarker\n$source';
  }

  if (!source.contains(locationMarker)) {
    source = once(
      source,
      RegExp(r'\bloaded\s*=\s*true\s*;'),
          (match) =>
      '${match[0]}\n'
          '      $locationMarker\n'
          '      final watchedDraft = _draft!;\n'
          '      watchedDraft.onLocationChanged = () {\n'
          '        if (identical(_draft, watchedDraft)) changed();\n'
          '      };',
      'location autosave binding',
    );
  }

  return source;
}

String repairDetails(String source) {
  final pattern = RegExp(
    r'(?:const\s+)?ReportLocationInput\('
    r'\s*onChanged\s*:\s*changed\s*,?\s*\)',
  );

  if (pattern.hasMatch(source)) {
    return once(
      source,
      pattern,
          (_) => 'const ReportLocationInput()',
      'location input',
    );
  }

  if (RegExp(
    r'const\s+ReportLocationInput\(\s*\)',
  ).hasMatch(source)) {
    return source;
  }

  throw StateError(
    'Cannot identify the location input. '
        'The installer was not changed.',
  );
}

void main() {
  final file = File('tool/connect_report_drafts.dart');

  if (!file.existsSync()) {
    throw StateError(
      'Keep your existing tool/connect_report_drafts.dart '
          'and run this from the project folder.',
    );
  }

  final original = file.readAsStringSync();
  var updated = original;

  if (!updated.contains(installerMarker)) {
    updated = once(
      updated,
      RegExp(
        r'String\s+patchStore\s*\([\s\S]*?'
        r'(?=\n\s*String\s+patchSubmission\s*\()',
      ),
          (_) => newPatchStore,
      'draft model patch',
    );

    updated = once(
      updated,
      RegExp(
        r'String\s+patchLocation\s*\([\s\S]*?'
        r'(?=\n\s*void\s+main\s*\()',
      ),
          (_) => 'String patchLocation(String source) => source;\n\n',
      'location widget patch',
    );

    updated = embedded(
      updated,
      'lib/services/report_draft_autosave.dart',
      repairService,
    );

    updated = embedded(
      updated,
      'lib/screens/issue_details_screen.dart',
      repairDetails,
    );

    updated = embedded(
      updated,
      'lib/widgets/report_draft_widgets.dart',
          (_) => widgetCode,
    );

    updated = '$installerMarker\n$updated';

    final backup = Directory.systemTemp.createTempSync(
      'myrepair-draft-installer-',
    );

    File(
      '${backup.path}/connect_report_drafts.dart',
    ).writeAsStringSync(original);

    file.writeAsStringSync(updated);

    stdout.writeln('Installer updated. Backup: ${backup.path}');
  }

  stdout.writeln('Connecting report autosave…');

  final result = Process.runSync(
    Platform.resolvedExecutable,
    ['run', file.path],
  );

  stdout.write(result.stdout);
  stderr.write(result.stderr);

  if (result.exitCode != 0) {
    file.writeAsStringSync(original);
    exitCode = result.exitCode;
    return;
  }

  stdout.writeln(
    'Draft setup finished. Fully restart the Flutter app.',
  );
}

const newPatchStore = r"""
String patchStore(String source) {
  if (!source.contains(marker)) {
    source = addImport(
      source,
      "import 'report_photo_service.dart';",
    );

    source = once(
      source,
      RegExp(r'class\s+ReportDraft\s*\{'),
      (match) => '${match[0]}\n'
          "  String autosaveImpact = '';\n"
          '  Urgency autosaveUrgency = Urgency.medium;\n'
          '  ReportPhoto? autosavePhoto;\n',
      'ReportDraft class',
    );

    source = '$marker\n$source';
  }

  if (!source.contains('// MYREPAIR_DRAFT_MODEL_LOCATION_V1')) {
    source = once(
      source,
      RegExp(
        r'ReportLocation\?\s+reportLocation\s*'
        r'(?:=\s*null\s*)?;',
      ),
      (_) => r'''
  // MYREPAIR_DRAFT_MODEL_LOCATION_V1
  ReportLocation? _reportLocation;
  void Function()? onLocationChanged;

  ReportLocation? get reportLocation => _reportLocation;

  set reportLocation(ReportLocation? value) {
    if (identical(_reportLocation, value)) return;
    _reportLocation = value;
    onLocationChanged?.call();
  }
''',
      'draft GPS property',
    );
  }

  return source;
}

""";

const newOpen = r'''
  Future<void> open({bool reload = false}) async {
    final sameReporter = _owner != null &&
        AuthService.current?.id == _owner &&
        AuthService.current?.role == UserRole.reporter;

    if (loading &&
        sameReporter &&
        _draft != null &&
        !reload &&
        _opening != null) {
      ReportStore.instance.draft = _draft!;
      return _opening!;
    }

    if (loaded &&
        sameReporter &&
        _draft != null &&
        !reload &&
        !conflict &&
        !completed) {
      final expired = _expiresAt != null &&
          !DateTime.now().toUtc().isBefore(_expiresAt!);

      if (!expired || dirty || saving) {
        ReportStore.instance.draft = _draft!;

        if (dirty && _saving == null && saveError == null) {
          unawaited(flush());
        }

        return;
      }

      ReportStore.instance.resetDraft();
      loaded = false;
    }

    if (ready && !reload && !conflict) return;
    if (_opening != null) return _opening!;

    final user = AuthService.current;

    if (user?.id == null || user?.role != UserRole.reporter) {
      loadError = 'Sign in with a reporter account.';
      notifyListeners();
      return;
    }

    if (reload || conflict) {
      ReportStore.instance.resetDraft();
    }

    _generation++;
    final generation = _generation;

    _timer?.cancel();
    _owner = user!.id;
    _draft = ReportStore.instance.draft;
    _id = const Uuid().v4();
    _version = 0;
    _revision = 0;
    _retry = null;
    _savedPhoto = null;
    _expiresAt = null;

    loaded = false;
    loading = true;
    dirty = false;
    completed = false;
    conflict = false;
    saveError = null;
    loadError = null;

    notifyListeners();

    final task = _load(generation);
    _opening = task;

    try {
      await task;
    } finally {
      if (identical(_opening, task)) {
        _opening = null;
      }
    }
  }

''';

const widgetCode = r'''
// MYREPAIR_DRAFT_BACK_FIX_V1
import 'dart:async';
import 'package:flutter/material.dart';
import '../services/report_draft_autosave.dart';

class ReportDraftGate extends StatefulWidget {
  const ReportDraftGate({
    super.key,
    required this.child,
  });

  final Widget child;

  @override
  State<ReportDraftGate> createState() => _ReportDraftGateState();
}

class _ReportDraftGateState extends State<ReportDraftGate>
    with WidgetsBindingObserver {
  final save = ReportDraftAutosave.instance;
  bool leaving = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(save.open());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      unawaited(save.flush());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(save.flush());
    super.dispose();
  }

  Future<void> saveAndLeave(Object? result) async {
    if (leaving) return;

    final route = ModalRoute.of(context);

    setState(() => leaving = true);

    final ok = await save.flush();

    if (!mounted) return;

    setState(() => leaving = false);

    if (!ok) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            save.saveError ??
                'The draft is not saved yet. '
                    'Retry the draft save before leaving.',
          ),
        ),
      );
      return;
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          route != null &&
          route.isCurrent &&
          ModalRoute.of(context) == route) {
        unawaited(Navigator.of(context).maybePop(result));
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: save,
      builder: (context, _) {
        if (save.ready) {
          return PopScope<Object?>(
            canPop: !leaving && !save.dirty && !save.saving,
            onPopInvokedWithResult: (didPop, result) {
              if (!didPop &&
                  !leaving &&
                  (save.dirty || save.saving)) {
                unawaited(saveAndLeave(result));
              }
            },
            child: Stack(
              fit: StackFit.expand,
              children: [
                AbsorbPointer(
                  absorbing: leaving,
                  child: widget.child,
                ),
                if (leaving)
                  const Positioned.fill(
                    child: ColoredBox(
                      color: Color(0x44000000),
                      child: Center(
                        child: CircularProgressIndicator(),
                      ),
                    ),
                  ),
              ],
            ),
          );
        }

        return Scaffold(
          appBar: AppBar(
            title: const Text('Report an Issue'),
          ),
          body: Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: save.loading
                  ? const CircularProgressIndicator()
                  : Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          save.loadError ??
                              'Open the report form again to continue.',
                        ),
                        const SizedBox(height: 12),
                        OutlinedButton(
                          onPressed: () => save.open(reload: true),
                          child: const Text('Retry loading draft'),
                        ),
                      ],
                    ),
            ),
          ),
        );
      },
    );
  }
}

class ReportDraftStatus extends StatelessWidget {
  const ReportDraftStatus({super.key});

  @override
  Widget build(BuildContext context) {
    final save = ReportDraftAutosave.instance;

    return ListenableBuilder(
      listenable: save,
      builder: (context, _) {
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                save.message,
                style: TextStyle(
                  fontSize: 12,
                  color: save.saveError == null
                      ? Theme.of(context).colorScheme.onSurfaceVariant
                      : Theme.of(context).colorScheme.error,
                ),
              ),
              if (save.saveError != null)
                TextButton(
                  onPressed: save.saving
                      ? null
                      : () => save.conflict
                          ? save.open(reload: true)
                          : save.flush(),
                  child: Text(
                    save.conflict
                        ? 'Reload saved draft'
                        : 'Retry draft save',
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}
''';