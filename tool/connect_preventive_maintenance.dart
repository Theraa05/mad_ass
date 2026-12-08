import 'dart:io';

final generatedFiles = <String, String>{
  'lib/services/work_order_report_link.dart': r'''
import '../models/work_order.dart';

bool matchesWorkOrderReport(
  Map<String, dynamic> order,
  Map<String, dynamic> report,
) {
  if (order['report_id'] == null) {
    return report.isEmpty &&
        order['reporter_id'] == null &&
        order['source_report_id'] is String &&
        order['preventive_task'] is Map;
  }

  return order['preventive_task'] == null &&
      report['id'] == order['report_id'] &&
      report['work_order_id'] == order['id'] &&
      report['reporter_id'] == order['reporter_id'] &&
      report['assigned_technician_id'] == order['technician_id'];
}

PreventiveTask? decodePreventiveTask(Map<String, dynamic> row) {
  final raw = row['preventive_task'];

  if (raw == null) {
    if (row['report_id'] is! String) {
      throw const FormatException('Missing work order source.');
    }
    return null;
  }

  if (raw is! Map ||
      row['report_id'] != null ||
      row['reporter_id'] != null ||
      raw['sourceReportId'] != row['source_report_id'] ||
      raw['sourceReportId'] is! String) {
    throw const FormatException(
      'Invalid preventive work order source.',
    );
  }

  return PreventiveTask(
    sourceReportId: raw['sourceReportId'] as String,
    equipmentId: raw['equipmentId'] as String,
    category: raw['category'] as String,
    building: raw['building'] as String,
    room: raw['room'] as String,
    task: raw['task'] as String,
  );
}
''',
  'lib/services/preventive_service.dart': r'''
import 'package:uuid/uuid.dart';

import '../models/work_order.dart';
import 'auth_service.dart';
import 'backend_service.dart';
import 'work_order_service.dart';

class PreventiveRequest {
  PreventiveRequest({
    required this.userId,
    required this.sourceReportId,
    required this.technicianId,
    required this.start,
    required this.minutes,
    required String task,
  }) : task = task.trim(),
       requestId = const Uuid().v4() {
    if (this.task.isEmpty ||
        this.task.length > 500 ||
        sourceReportId.isEmpty ||
        technicianId.isEmpty ||
        minutes < 15 ||
        minutes > 240 ||
        minutes % 15 != 0) {
      throw ArgumentError(
        'Select equipment and a technician, enter a task, '
        'and use 15–240 minutes.',
      );
    }
  }

  final String userId;
  final String sourceReportId;
  final String technicianId;
  final String task;
  final String requestId;
  final DateTime start;
  final int minutes;

  Map<String, dynamic> get parameters => {
    'p_request_id': requestId,
    'p_source_report_id': sourceReportId,
    'p_task': task,
    'p_technician_id': technicianId,
    'p_start': start.toUtc().toIso8601String(),
    'p_minutes': minutes,
  };
}

class PreventiveService {
  static void _check(String uid) {
    if (AuthService.current?.id != uid ||
        AuthService.current?.role != UserRole.management ||
        BackendService.client.auth.currentUser?.id != uid) {
      throw StateError(
        'Sign in as management before planning maintenance.',
      );
    }
  }

  static Future<List<Technician>> technicians() async {
    final uid = AuthService.current?.id;

    if (uid == null) {
      throw StateError('Sign in as management.');
    }

    _check(uid);

    final rows = await BackendService.client
        .from('technicians')
        .select('id,name,email,specialties')
        .order('name')
        .timeout(const Duration(seconds: 25));

    _check(uid);

    return [
      for (final t in rows)
        Technician(
          t['id'] as String,
          t['name'] as String,
          t['email'] as String,
          (t['specialties'] as List).cast<String>(),
        ),
    ];
  }

  static Future<Map<String, dynamic>> create(
    PreventiveRequest request,
  ) async {
    _check(request.userId);

    final raw = await BackendService.client
        .rpc('create_preventive_job', params: request.parameters)
        .timeout(const Duration(seconds: 30));

    _check(request.userId);

    final result = Map<String, dynamic>.from(raw as Map);
    final row = Map<String, dynamic>.from(
      result['work_order'] as Map,
    );

    final order = WorkOrderService.decodeOrder(row);

    if (result['request_id'] != request.requestId ||
        result['report'] != null ||
        !order.isPreventive ||
        row['reporter_id'] != null ||
        row['assigned_by_id'] != request.userId ||
        order.preventiveTask!.sourceReportId !=
            request.sourceReportId ||
        order.preventiveTask!.task != request.task ||
        order.technicianId != request.technicianId ||
        order.priority.name != 'low' ||
        order.estimatedMinutes != request.minutes ||
        row['version'] is! num ||
        (row['version'] as num) < 1) {
      throw const FormatException(
        'Could not confirm this planned job. '
        'Retry the same request.',
      );
    }

    return row;
  }
}
''',
  'lib/screens/planned_maintenance_screen.dart': r'''
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/report.dart';
import '../models/work_order.dart';
import '../services/auth_service.dart';
import '../services/preventive_service.dart';
import '../services/report_store.dart';
import 'management_schedule_screen.dart';

class PlannedMaintenanceScreen extends StatefulWidget {
  const PlannedMaintenanceScreen({super.key});

  @override
  State<PlannedMaintenanceScreen> createState() =>
      _PlannedMaintenanceScreenState();
}

class _PlannedMaintenanceScreenState
    extends State<PlannedMaintenanceScreen> {
  final _store = ReportStore.instance;
  final _task = TextEditingController();

  List<Technician> _staff = [];

  String? _sourceId;
  String? _technicianId;
  String? _error;

  int _duration = 30;
  int _minute = 540;

  late DateTime _date;

  bool _busy = false;
  bool _loading = false;

  PreventiveRequest? _pending;

  bool get _locked => _busy || _pending != null;

  DateTime get _today {
    final now = DateTime.now()
        .toUtc()
        .add(const Duration(hours: 8));

    return DateTime(now.year, now.month, now.day);
  }

  List<int> get _starts => [
    for (var m = 540; m + _duration <= 780; m += 15) m,
    for (var m = 840; m + _duration <= 1020; m += 15) m,
  ];

  String _clock(int m) {
    final hour = (m ~/ 60).toString().padLeft(2, '0');
    final minute = (m % 60).toString().padLeft(2, '0');
    return '$hour:$minute';
  }

  String _message(Object error) {
    if (error is PostgrestException) return error.message;
    if (error is StateError) return error.message;
    if (error is ArgumentError) return '${error.message}';
    return '$error';
  }

  @override
  void initState() {
    super.initState();

    _date = _today.add(const Duration(days: 1));

    while (_date.weekday > 5) {
      _date = _date.add(const Duration(days: 1));
    }

    _loadStaff();
  }

  @override
  void dispose() {
    _task.dispose();
    super.dispose();
  }

  Future<void> _loadStaff() async {
    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      final staff = await PreventiveService.technicians();

      if (mounted) {
        setState(() {
          _staff = staff;
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = _message(error);
        });
      }
    } finally {
      if (mounted) {
        setState(() {
          _loading = false;
        });
      }
    }
  }

  Future<void> _chooseDate() async {
    final today = _today;

    var initial = _date.isBefore(today) ? today : _date;

    while (initial.weekday > 5) {
      initial = initial.add(const Duration(days: 1));
    }

    final date = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: today,
      lastDate: today.add(const Duration(days: 365)),
      selectableDayPredicate: (day) => day.weekday <= 5,
    );

    if (date != null && mounted) {
      setState(() {
        _date = date;
      });
    }
  }

  Future<void> _create() async {
    if (_busy) return;

    try {
      if (_pending == null) {
        final uid = AuthService.current?.id;

        if (uid == null ||
            _sourceId == null ||
            _technicianId == null) {
          throw StateError(
            'Select equipment and a matching technician.',
          );
        }

        _pending = PreventiveRequest(
          userId: uid,
          sourceReportId: _sourceId!,
          technicianId: _technicianId!,
          task: _task.text,
          minutes: _duration,
          start: DateTime.utc(
            _date.year,
            _date.month,
            _date.day,
            _minute ~/ 60,
            _minute % 60,
          ).subtract(const Duration(hours: 8)),
        );
      }
    } catch (error) {
      setState(() {
        _error = _message(error);
      });
      return;
    }

    setState(() {
      _busy = true;
      _error = null;
    });

    try {
      final row = await PreventiveService.create(_pending!);

      _store.sharedWorkOrders.acceptRows([row]);
      unawaited(_store.refreshSharedData());

      if (!mounted) return;

      setState(() {
        _pending = null;
        _busy = false;
      });

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '${row['id']} planned maintenance created.',
          ),
        ),
      );

      Navigator.of(context).pushReplacement<void, void>(
        MaterialPageRoute<void>(
          builder: (_) => ManagementScheduleScreen(
            initialDate: _date,
          ),
        ),
      );
    } on PostgrestException catch (error) {
      final code = error.code ?? '';

      if (mounted) {
        setState(() {
          _error = error.message;

          if (code.startsWith('PT4') ||
              code.startsWith('22') ||
              code == '42501' ||
              code == '23505' ||
              code == 'PGRST202') {
            _pending = null;
          }
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _error =
              'Could not confirm this job. Tap Retry Create '
              'to check the same request.\n'
              '${_message(error)}';
        });
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_locked,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Planned Maintenance'),
        ),
        body: ListenableBuilder(
          listenable: _store,
          builder: (context, _) {
            if (AuthService.current?.role !=
                UserRole.management) {
              return const Center(
                child: Text('Coordinator access is required.'),
              );
            }

            final assets = <String, Report>{};

            for (final report in _store.all) {
              if (report.equipmentId.trim().isNotEmpty) {
                assets.putIfAbsent(
                  report.equipmentId.trim().toLowerCase(),
                  () => report,
                );
              }
            }

            final source = _store.byId(_sourceId);

            if (source != null) {
              assets[
                source.equipmentId.trim().toLowerCase()
              ] = source;
            }

            final staff = _staff.where((technician) {
              return source != null &&
                  technician.supports(source.category);
            }).toList();

            return Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 850),
                child: ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    const Card(
                      child: Padding(
                        padding: EdgeInsets.all(16),
                        child: Text(
                          'Plan an inspection or service before '
                          'equipment breaks down. Routine jobs use '
                          'Low priority. All times are Malaysia time.',
                        ),
                      ),
                    ),

                    const SizedBox(height: 16),

                    DropdownButtonFormField<String>(
                      initialValue: _sourceId,
                      isExpanded: true,
                      decoration: const InputDecoration(
                        labelText: 'Equipment *',
                      ),
                      items: [
                        for (final report in assets.values)
                          DropdownMenuItem<String>(
                            value: report.id,
                            child: Text(
                              '${report.equipmentId} · '
                              '${report.location}',
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                      ],
                      onChanged: _locked
                          ? null
                          : (value) {
                              setState(() {
                                _sourceId = value;
                                _technicianId = null;
                              });
                            },
                    ),

                    const SizedBox(height: 16),

                    TextField(
                      controller: _task,
                      readOnly: _locked,
                      minLines: 3,
                      maxLines: 5,
                      maxLength: 500,
                      decoration: const InputDecoration(
                        labelText: 'Maintenance task *',
                        hintText:
                            'Inspect cooling and clean filters.',
                      ),
                    ),

                    OutlinedButton.icon(
                      onPressed: _locked ? null : _chooseDate,
                      icon: const Icon(
                        Icons.calendar_today_outlined,
                      ),
                      label: Text(
                        MaterialLocalizations.of(context)
                            .formatMediumDate(_date),
                      ),
                    ),

                    const SizedBox(height: 16),

                    DropdownButtonFormField<int>(
                      initialValue: _duration,
                      decoration: const InputDecoration(
                        labelText: 'Duration',
                      ),
                      items: [
                        for (var minutes = 15;
                            minutes <= 240;
                            minutes += 15)
                          DropdownMenuItem<int>(
                            value: minutes,
                            child: Text('$minutes minutes'),
                          ),
                      ],
                      onChanged: _locked
                          ? null
                          : (value) {
                              if (value == null) return;

                              setState(() {
                                _duration = value;

                                if (!_starts.contains(_minute)) {
                                  _minute = _starts.first;
                                }
                              });
                            },
                    ),

                    const SizedBox(height: 16),

                    DropdownButtonFormField<int>(
                      key: ValueKey(
                        'time-$_duration-$_minute',
                      ),
                      initialValue: _minute,
                      decoration: const InputDecoration(
                        labelText: 'Start time',
                      ),
                      items: [
                        for (final minute in _starts)
                          DropdownMenuItem<int>(
                            value: minute,
                            child: Text(_clock(minute)),
                          ),
                      ],
                      onChanged: _locked
                          ? null
                          : (value) {
                              if (value == null) return;

                              setState(() {
                                _minute = value;
                              });
                            },
                    ),

                    Text(
                      'Ends at ${_clock(_minute + _duration)}. '
                      'The whole task must fit before lunch or closing.',
                    ),

                    const SizedBox(height: 16),

                    if (_loading)
                      const Center(
                        child: CircularProgressIndicator(),
                      )
                    else
                      DropdownButtonFormField<String>(
                        key: ValueKey('tech-$_sourceId'),
                        initialValue: _technicianId,
                        isExpanded: true,
                        decoration: const InputDecoration(
                          labelText: 'Technician *',
                        ),
                        items: [
                          for (final technician in staff)
                            DropdownMenuItem<String>(
                              value: technician.id,
                              child: Text(
                                '${technician.name} · '
                                '${technician.email}',
                              ),
                            ),
                        ],
                        onChanged: _locked
                            ? null
                            : (value) {
                                setState(() {
                                  _technicianId = value;
                                });
                              },
                      ),

                    if (!_loading && _staff.isEmpty)
                      TextButton(
                        onPressed:
                            _locked ? null : _loadStaff,
                        child: const Text('Reload technicians'),
                      ),

                    const SizedBox(height: 16),

                    const Text(
                      'Existing technician and equipment bookings '
                      'are checked when the job is created.',
                    ),

                    if (_error != null)
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          vertical: 12,
                        ),
                        child: Text(
                          _error!,
                          style: TextStyle(
                            color: Theme.of(context)
                                .colorScheme.error,
                          ),
                        ),
                      ),

                    const SizedBox(height: 16),

                    FilledButton.icon(
                      onPressed:
                          _busy || _loading ? null : _create,
                      icon: const Icon(
                        Icons.event_available_outlined,
                      ),
                      label: Text(
                        _busy
                            ? 'Creating…'
                            : _pending != null
                                ? 'Retry Create'
                                : 'Create Planned Job',
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
''',
};

const marker = '// MYREPAIR_PREVENTIVE_V1';

String once(
    String source,
    RegExp pattern,
    String replacement,
    ) {
  final matches = pattern.allMatches(source).toList();

  if (matches.length != 1) {
    throw StateError(
      'Cannot identify one code location: '
          '${pattern.pattern}. No project files changed.',
    );
  }

  return source.replaceRange(
    matches.single.start,
    matches.single.end,
    replacement,
  );
}

String addImport(String source, String uri) {
  return source.contains("import '$uri';")
      ? source
      : "import '$uri';\n$source";
}

void main() {
  final paths = [
    'lib/services/work_order_service.dart',
    'lib/services/technician_progress_service.dart',
    'lib/services/repair_completion_service.dart',
    'lib/services/repair_inspection_service.dart',
    'lib/services/reschedule_service.dart',
    'lib/services/report_store.dart',
    'lib/screens/adjust_schedule_screen.dart',
    'lib/screens/shared_technician_work_order_screen.dart',
  ];

  final writes = <String, String>{};

  for (final path in paths) {
    if (!File(path).existsSync()) {
      throw StateError(
        'Missing project file: $path. '
            'No project files changed.',
      );
    }

    var source = File(path).readAsStringSync();

    if (source.contains(marker)) continue;

    if (path.endsWith('/work_order_service.dart')) {
      source = addImport(
        source,
        'work_order_report_link.dart',
      );

      final start = RegExp(
        r'static\s+WorkOrder\s+decodeOrder\b',
      ).firstMatch(source);

      if (start == null) {
        throw StateError(
          'Cannot find decodeOrder. '
              'No project files changed.',
        );
      }

      source = source.substring(0, start.start) +
          once(
            source.substring(start.start),
            RegExp(
              r"reportId:\s*row\['report_id'\]\s+as\s+String\s*,",
            ),
            "reportId: row['report_id'] as String?,\n"
                "      preventiveTask: decodePreventiveTask(row),",
          );
    } else if (
    path.endsWith('/report_store.dart') ||
        path.endsWith('/adjust_schedule_screen.dart')
    ) {
      final prefix =
      path.endsWith('/report_store.dart') ? '' : '_store.';

      final pattern = RegExp(
        '${RegExp.escape(prefix)}'
            'sharedReports\\.acceptSavedReview\\('
            '\\s*saved\\.reportRow\\s*,?\\s*\\);',
      );

      if (!pattern.hasMatch(source)) {
        throw StateError(
          'Cannot find the saved report update in $path. '
              'No project files changed.',
        );
      }

      source = source.replaceAllMapped(
        pattern,
            (match) =>
        'if (saved.reportRow.isNotEmpty) ${match[0]}',
      );
    } else if (
    path.endsWith('/shared_technician_work_order_screen.dart')
    ) {
      for (final field in [
        'equipmentId',
        'location',
        'description',
      ]) {
        final target = 'report?.$field';

        if (!source.contains(target)) {
          throw StateError(
            'Cannot find $target in the technician screen. '
                'No project files changed.',
          );
        }

        final replacement = field == 'description'
            ? 'job.preventiveTask?.task ?? $target'
            : 'job.preventiveTask?.$field ?? $target';

        if (!source.contains(replacement)) {
          source = source.replaceAll(target, replacement);
        }
      }

      final caption = RegExp(
        r"Text\(\s*'Linked report: \$\{job\.reportId\}'\s*,?\s*\)",
      );

      source = source.replaceAll(
        caption,
        r"Text(job.isPreventive ? 'Preventive maintenance' : 'Linked report: ${job.reportId}')",
      );

      source = source.replaceAll(
        RegExp(
          r"const\s+SectionTitle\(\s*'Report description'\s*,?\s*\)",
        ),
        "SectionTitle(job.isPreventive "
            "? 'Maintenance task' : 'Report description')",
      );
    } else {
      source = addImport(
        source,
        'work_order_report_link.dart',
      );

      source = once(
        source,
        RegExp(
          r"Map<String,\s*dynamic>\.from\(\s*result\['report'\]\s+as\s+Map\s*,?\s*\)",
        ),
        "Map<String, dynamic>.from("
            "(result['report'] ?? const {}) as Map)",
      );

      source = once(
        source,
        RegExp(
          r"report\['id'\]\s*!=\s*order\['report_id'\]\s*\|\|\s*"
          r"report\['work_order_id'\]\s*!=\s*order\['id'\]\s*\|\|\s*"
          r"report\['reporter_id'\]\s*!=\s*order\['reporter_id'\]\s*\|\|\s*"
          r"report\['assigned_technician_id'\]\s*!=\s*(?:request\.technicianId|order\['technician_id'\])",
        ),
        '!matchesWorkOrderReport(order, report)',
      );

      if (path.endsWith('/reschedule_service.dart')) {
        source = once(
          source,
          RegExp(
            r"\(row\['report_version'\]\s+as\s+int\)\s*<\s*1",
          ),
          "(row['report_version'] as int) < "
              "(row['preventive'] == true ? 0 : 1)",
        );

        source = once(
          source,
          RegExp(
            r"row\['report_id'\]\s+is!\s+String",
          ),
          "(row['report_id'] is! String && "
              "row['preventive'] != true)",
        );

        final version = RegExp(
          r"report\['version'\]\s+is!\s+num\s*\|\|\s*"
          r"\(report\['version'\]\s+as\s+num\)\s*<\s*"
          r"\(plan\['report_version'\]\s+as\s+int\)\s*\+\s*1",
        );

        final match = version.firstMatch(source);

        if (match == null) {
          throw StateError(
            'Cannot identify reschedule versions. '
                'No project files changed.',
          );
        }

        source = once(
          source,
          version,
          '(report.isNotEmpty && (${match[0]}))',
        );
      }
    }

    writes[path] = '$marker\n$source';
  }

  for (final entry in generatedFiles.entries) {
    if (!File(entry.key).existsSync() ||
        !File(entry.key).readAsStringSync().contains(marker)) {
      writes[entry.key] = '$marker\n${entry.value}';
    }
  }

  if (writes.isEmpty) {
    stdout.writeln(
      'Preventive maintenance is already connected.',
    );
    return;
  }

  final staging = Directory.systemTemp.createTempSync(
    'myrepair-preventive-check-',
  );

  try {
    final staged = <String>[];

    for (final entry in writes.entries) {
      final file = File('${staging.path}/${entry.key}');

      file.parent.createSync(recursive: true);
      file.writeAsStringSync(entry.value);
      staged.add(file.path);
    }

    final result = Process.runSync(
      Platform.resolvedExecutable,
      ['format', '--output=none', ...staged],
    );

    if (result.exitCode != 0) {
      throw StateError(
        'The updated code could not be parsed. '
            'No project files changed.\n${result.stderr}',
      );
    }
  } finally {
    staging.deleteSync(recursive: true);
  }

  final originals = <String, String?>{
    for (final path in writes.keys)
      path: File(path).existsSync()
          ? File(path).readAsStringSync()
          : null,
  };

  final backup = Directory.systemTemp.createTempSync(
    'myrepair-preventive-backup-',
  );

  for (final entry in originals.entries) {
    if (entry.value == null) continue;

    final file = File('${backup.path}/${entry.key}');
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(entry.value!);
  }

  try {
    for (final entry in writes.entries) {
      final file = File(entry.key);
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(entry.value);
    }
  } catch (_) {
    for (final entry in originals.entries) {
      final file = File(entry.key);

      if (entry.value == null) {
        if (file.existsSync()) file.deleteSync();
      } else {
        file.writeAsStringSync(entry.value!);
      }
    }
    rethrow;
  }

  stdout.writeln(
    'Preventive maintenance connected. Backup: ${backup.path}',
  );
}