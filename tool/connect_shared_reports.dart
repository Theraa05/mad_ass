import 'dart:io';

String replaceChecked(
    String text,
    String old,
    String replacement, [
      int count = 1,
    ]) {
  if (RegExp(RegExp.escape(old)).allMatches(text).length != count) {
    throw StateError(
      'Expected $count occurrence(s) of: $old',
    );
  }

  return text.replaceAll(old, replacement);
}

String replaceMember(
    String text,
    String marker,
    String replacement,
    ) {
  if (RegExp(RegExp.escape(marker)).allMatches(text).length != 1) {
    throw StateError(
      'Could not locate exactly one $marker',
    );
  }

  final start = text.indexOf(marker);
  final end = text.indexOf('\n  }', start);

  if (end == -1) {
    throw StateError('Could not locate the end of $marker');
  }

  return text.replaceRange(start, end + 4, replacement);
}

void main() {
  if (!File('pubspec.yaml').existsSync() ||
      !File('lib/services/shared_reports.dart').existsSync() ||
      !File('lib/widgets/report_data_status.dart').existsSync()) {
    throw StateError(
      'Run from the project folder after creating both new files.',
    );
  }

  final originals = <String, String>{};

  for (final path in [
    'lib/services/auth_service.dart',
    'lib/services/report_store.dart',
    'lib/main.dart',
  ]) {
    originals[path] = File(path).readAsStringSync();
  }

  var auth = originals['lib/services/auth_service.dart']!
      .replaceAll('\r\n', '\n');
  var store = originals['lib/services/report_store.dart']!
      .replaceAll('\r\n', '\n');
  var app = originals['lib/main.dart']!
      .replaceAll('\r\n', '\n');

  auth = replaceChecked(
    auth,
    'show debugPrint;',
    'show debugPrint, ValueNotifier;',
  );

  auth = replaceChecked(
    auth,
    '  static AppUser? current;',
    '''  static final account = ValueNotifier<AppUser?>(null);
  static AppUser? get current => account.value;
  static set current(AppUser? user) => account.value = user;''',
  );

  store = replaceChecked(
    store,
    "import 'report_submission_service.dart';",
    "import 'report_submission_service.dart';\n"
        "import 'shared_reports.dart';",
  );

  store = replaceChecked(
    store,
    '  static final ReportStore instance = ReportStore._();',
    '''  static final ReportStore instance = ReportStore._();

  final sharedReports = SharedReports();
  bool _watchingSharedReports = false;
  bool get usesSharedReports => AuthService.current?.id != null;''',
  );

  store = replaceMember(
    store,
    '  Future<void> initializeLocalStorage()',
    '''  Future<void> initializeLocalStorage() async {
    await persistence.initialize();

    if (!_watchingSharedReports) {
      _watchingSharedReports = true;
      AuthService.account.addListener(resetDraft);
      sharedReports.addListener(_sharedReportsChanged);
      sharedReports.initialize();
    }

    super.notifyListeners();
  }

  void _sharedReportsChanged() {
    super.notifyListeners();
  }

  void _requireLocalWrite() {
    if (usesSharedReports) {
      throw StateError(
        'Shared reports can currently be submitted and viewed. '
        'This action will be available after its backend is connected.',
      );
    }
  }''',
  );

  store = replaceMember(
    store,
    '  Future<Report> submitShared(',
    '''  Future<Report> submitShared(ReportSubmissionRequest request) async {
    final submittedDraft = draft;

    final report = await ReportSubmissionService.submit(request);
    await sharedReports.refresh();

    if (AuthService.current?.id != request.userId) {
      throw StateError('The report was saved. Sign in again to view it.');
    }

    if (identical(draft, submittedDraft)) resetDraft();

    return report;
  }''',
  );

  store = replaceMember(
    store,
    '  List<Report> get all',
    '''  List<Report> get all {
    if (AuthService.current == null) return [];

    final reports = usesSharedReports
        ? [...sharedReports.reports]
        : [..._reports];

    reports.sort((a, b) => b.createdAt.compareTo(a.createdAt));

    return reports;
  }''',
  );

  store = replaceChecked(
    store,
    'for (final report in _reports) {',
    'for (final report in all) {',
    3,
  );

  store = replaceChecked(
    store,
    '  List<WorkOrder> get workOrders {',
    '''  List<WorkOrder> get workOrders {
    if (usesSharedReports || AuthService.current == null) return const [];''',
  );

  store = replaceChecked(
    store,
    'for (final order in _workOrders) {',
    'for (final order in workOrders) {',
  );

  store = replaceChecked(
    store,
    'return _workOrders.where((order) {',
    'return workOrders.where((order) {',
  );

  store = replaceChecked(
    store,
    'final orders = _workOrders.where((order) {',
    'final orders = workOrders.where((order) {',
  );

  for (final marker in [
    '  Report submit({',
    '  void updateStatus(',
    '  void markNotified(',
    '  void _requireCoordinator(',
    '  void submitClarificationReply(',
    '  RepairFeedback submitRepairFeedback(',
    '  void _requireAssignedTechnician(',
  ]) {
    final start = store.indexOf(marker);

    if (start == -1) {
      throw StateError('Missing method: $marker');
    }

    final body = RegExp(r'\)\s*\{')
        .firstMatch(store.substring(start));

    if (body == null) {
      throw StateError('Missing method body: $marker');
    }

    final position = start + body.end;

    store = store.replaceRange(
      position,
      position,
      '\n    _requireLocalWrite();',
    );
  }

  app = replaceChecked(
    app,
    "import 'services/report_persistence.dart';",
    "import 'widgets/report_data_status.dart';",
  );

  final appStart =
  app.indexOf('class MyRepairApp extends StatelessWidget {');

  if (appStart == -1 ||
      RegExp(r'^class ', multiLine: true)
          .allMatches(app.substring(appStart))
          .length !=
          1) {
    throw StateError(
      'Unexpected main.dart layout. No files have been changed.',
    );
  }

  app = app.substring(0, appStart) +
      '''class MyRepairApp extends StatelessWidget {
  const MyRepairApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'MYREPAIR',
      debugShowCheckedModeBanner: false,
      theme: buildAppTheme(),
      initialRoute: AppRoutes.signIn,
      routes: AppRoutes.table,
      builder: (context, child) => ReportDataStatus(
        child: child ?? const SizedBox.shrink(),
      ),
    );
  }
}
''';

  final backup = Directory.systemTemp.createTempSync(
    'myrepair-shared-backup-',
  );

  final updated = {
    'lib/services/auth_service.dart': auth,
    'lib/services/report_store.dart': store,
    'lib/main.dart': app,
  };

  for (final entry in originals.entries) {
    final name = entry.key.replaceAll('/', '_');

    File('${backup.path}/$name.bak')
        .writeAsStringSync(entry.value);
  }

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

  stdout.writeln(
    'Connected shared report lists. Backup: ${backup.path}',
  );
}