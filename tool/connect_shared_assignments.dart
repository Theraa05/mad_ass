import 'dart:io';

String once(
    String text,
    String old,
    String replacement,
    ) {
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

String oncePattern(
    String text,
    String pattern,
    String replacement,
    ) {
  final expression = RegExp(pattern);

  if (expression.allMatches(text).length != 1) {
    throw StateError(
      'Cannot match the expected project code: $pattern',
    );
  }

  return text.replaceFirst(expression, replacement);
}

void main() {
  for (final path in [
    'pubspec.yaml',
    'lib/services/work_order_service.dart',
    'lib/services/shared_work_orders.dart',
    'lib/screens/shared_assignment_screen.dart',
  ]) {
    if (!File(path).existsSync()) {
      throw StateError(
        'Create $path before running this tool.',
      );
    }
  }

  const paths = [
    'lib/services/report_store.dart',
    'lib/services/shared_reports.dart',
    'lib/screens/management_report_screen.dart',
    'lib/widgets/report_data_status.dart',
    'lib/screens/assign_technician_screen.dart',
  ];

  final originals = {
    for (final path in paths)
      path: File(path).readAsStringSync(),
  };

  var store = originals[paths[0]]!.replaceAll('\r\n', '\n');
  var feed = originals[paths[1]]!.replaceAll('\r\n', '\n');
  var screen = originals[paths[2]]!.replaceAll('\r\n', '\n');
  var banner = originals[paths[3]]!.replaceAll('\r\n', '\n');

  var assignmentScreen =
  originals[paths[4]]!.replaceAll('\r\n', '\n');

  if (store.contains('final sharedWorkOrders =')) {
    throw StateError(
      'Shared assignments are already connected.',
    );
  }

  store = once(
    store,
    "import 'shared_reports.dart';",
    "import 'shared_reports.dart';\n"
        "import 'shared_work_orders.dart';\n"
        "import 'work_order_service.dart';",
  );

  store = once(
    store,
    '  final sharedReports = SharedReports();',
    '  final sharedReports = SharedReports();\n'
        '  final sharedWorkOrders = SharedWorkOrders();',
  );

  store = once(
    store,
    '      sharedReports.initialize();',
    '''      sharedReports.initialize();
      sharedWorkOrders.addListener(_sharedReportsChanged);
      sharedWorkOrders.initialize();''',
  );

  store = once(
    store,
    '  Future<SavedReportReview> saveSharedReview(',
    '''  Future<void> refreshSharedData() async {
    await Future.wait([
      sharedReports.refresh(),
      sharedWorkOrders.refresh(),
    ]);
  }

  Future<SharedAssignmentPlan> previewSharedAssignments({
    required String technicianId,
    required Set<String> reportIds,
    required DateTime fromDate,
  }) {
    return WorkOrderService.preview(
      technicianId: technicianId,
      reportIds: reportIds,
      fromDate: fromDate,
    );
  }

  Future<List<WorkOrder>> confirmSharedAssignments(
    SharedAssignmentPlan plan,
  ) async {
    final saved = await WorkOrderService.confirm(plan);

    sharedWorkOrders.acceptRows(saved.orderRows);

    for (final row in saved.reportRows) {
      sharedReports.acceptSavedReview(row);
    }

    unawaited(refreshSharedData());

    return List<WorkOrder>.unmodifiable(saved.orders);
  }

  Future<SavedReportReview> saveSharedReview(''',
  );

  store = member(
    store,
    '  List<WorkOrder> get workOrders {',
    '''  List<WorkOrder> get workOrders {
    if (AuthService.current == null) return const [];

    return usesSharedReports
        ? sharedWorkOrders.orders
        : List<WorkOrder>.unmodifiable(_workOrders);
  }''',
  );

  feed = member(
    feed,
    '  void _apply(',
    '''  void _apply(List<Map<String, dynamic>> rows, AppUser user) {
    if (user.role != UserRole.management &&
        rows.any((row) =>
          row['reporter_id'] != user.id &&
          !(user.role == UserRole.technician &&
            user.technicianId != null &&
            row['assigned_technician_id'] == user.technicianId))) {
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

  screen = oncePattern(
    screen,
    r'\|\|\s*ReportStore\.instance\.usesSharedReports',
    '',
  );

  screen = oncePattern(
    screen,
    r"ReportStore\.instance\.usesSharedReports\s*\?\s*'Technician assignment is temporarily unavailable\.'\s*:\s*",
    '',
  );

  screen = once(
    screen,
    r"'${report.workOrderId} created for ${report.id}.'",
    r"'${ReportStore.instance.byId(report.id)?.workOrderId ?? 'Work order'} created for ${report.id}.'",
  );

  assignmentScreen = once(
    assignmentScreen,
    "import '../widgets/common.dart';",
    "import '../widgets/common.dart';\n"
        "import 'shared_assignment_screen.dart';",
  );

  final assignmentBuild = assignmentScreen.indexOf(
    '  Widget build(BuildContext context) {',
  );

  if (assignmentBuild < 0) {
    throw StateError(
      'Cannot find the assignment screen builder.',
    );
  }

  final scaffold = assignmentScreen.indexOf(
    '    return Scaffold(',
    assignmentBuild,
  );

  if (scaffold < 0) {
    throw StateError(
      'Cannot find the assignment screen Scaffold.',
    );
  }

  assignmentScreen = assignmentScreen.replaceRange(
    scaffold,
    scaffold,
    "    if (_store.usesSharedReports) {\n"
        "      return SharedAssignmentScreen(\n"
        "        reportId: _reportId ?? '',\n"
        "      );\n"
        "    }\n",
  );

  banner = once(
    banner,
    "import '../services/shared_reports.dart';",
    "import '../services/shared_reports.dart';\n"
        "import '../services/shared_work_orders.dart';",
  );

  banner = once(
    banner,
    '    final shared = store.sharedReports;',
    '    final shared = store.sharedReports;\n'
        '    final workOrders = store.sharedWorkOrders;',
  );

  banner = once(
    banner,
    '        shared,',
    '        shared,\n        workOrders,',
  );

  final statusStart = banner.indexOf(
    '        final loading =',
  );

  if (statusStart < 0) {
    throw StateError(
      'Cannot find the shared-data loading status.',
    );
  }

  final statusEnd = banner.indexOf(
    '        final colors =',
    statusStart,
  );

  if (statusEnd < 0) {
    throw StateError(
      'Cannot find the shared-data banner colors.',
    );
  }

  banner = banner.replaceRange(
    statusStart,
    statusEnd,
    '''        final loading = onlineData
            ? shared.status == SharedReportsStatus.loading ||
              workOrders.status == SharedWorkOrdersStatus.loading
            : local == DeviceSaveStatus.saving;

        final failed = onlineData
            ? shared.status == SharedReportsStatus.failed ||
              workOrders.status == SharedWorkOrdersStatus.failed ||
              shared.cacheError != null ||
              workOrders.cacheError != null
            : local == DeviceSaveStatus.failed;

        final message = onlineData
            ? shared.status == SharedReportsStatus.failed ||
              workOrders.status == SharedWorkOrdersStatus.failed
                ? 'Could not refresh shared data. Showing the last available records.'
                : loading
                    ? 'Loading shared reports and work orders...'
                    : shared.cacheError != null ||
                      workOrders.cacheError != null
                        ? 'Shared data loaded. Could not save a device copy.'
                        : 'Shared reports and work orders loaded'
            : failed
                ? 'Changes are not saved on this device.'
                : loading
                    ? 'Saving on this device...'
                    : 'Saved on this device';

''',
  );

  banner = once(
    banner,
    "tooltip: 'Refresh shared reports',",
    "tooltip: 'Refresh shared data',",
  );

  banner = oncePattern(
    banner,
    r'\bshared\s*\.\s*refresh\b',
    'store.refreshSharedData',
  );

  final updates = {
    paths[0]: store,
    paths[1]: feed,
    paths[2]: screen,
    paths[3]: banner,
    paths[4]: assignmentScreen,
  };

  final backup = Directory.systemTemp.createTempSync(
    'myrepair-assignment-backup-',
  );

  for (final entry in originals.entries) {
    final backupName = entry.key.replaceAll('/', '_');

    File('${backup.path}/$backupName.bak')
        .writeAsStringSync(entry.value);
  }

  try {
    for (final entry in updates.entries) {
      File(entry.key).writeAsStringSync(entry.value);
    }
  } catch (_) {
    for (final entry in originals.entries) {
      File(entry.key).writeAsStringSync(entry.value);
    }

    rethrow;
  }

  stdout.writeln(
    'Shared assignment and work-order reading connected. '
        'Backup: ${backup.path}',
  );
}