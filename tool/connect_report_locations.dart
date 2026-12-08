import 'dart:io';

final generatedFiles = <String, String>{
  'lib/services/report_location.dart': r'''
class ReportLocation {
  ReportLocation({
    required this.latitude,
    required this.longitude,
    required this.accuracyMetres,
    required DateTime capturedAt,
  }) : capturedAt = capturedAt.toUtc() {
    if (!latitude.isFinite ||
        latitude < -90 ||
        latitude > 90 ||
        !longitude.isFinite ||
        longitude < -180 ||
        longitude > 180 ||
        !accuracyMetres.isFinite ||
        accuracyMetres < 0 ||
        accuracyMetres > 1000000) {
      throw const FormatException(
        'The device returned an invalid location. Try again.',
      );
    }
  }

  final double latitude;
  final double longitude;
  final double accuracyMetres;
  final DateTime capturedAt;

  String get coordinates =>
      '${latitude.toStringAsFixed(6)}, '
      '${longitude.toStringAsFixed(6)}';

  Uri get mapsUri => Uri.https(
    'www.google.com',
    '/maps/search/',
    {
      'api': '1',
      'query': '$latitude,$longitude',
    },
  );

  Map<String, dynamic> get parameters => {
    'p_latitude': latitude,
    'p_longitude': longitude,
    'p_accuracy_m': accuracyMetres,
    'p_location_captured_at': capturedAt.toIso8601String(),
  };

  static ReportLocation? fromRow(Map<String, dynamic> row) {
    final values = [
      row['location_latitude'],
      row['location_longitude'],
      row['location_accuracy_m'],
      row['location_captured_at'],
    ];

    if (values.every((value) => value == null)) return null;

    if (values[0] is! num ||
        values[1] is! num ||
        values[2] is! num ||
        values[3] is! String) {
      throw const FormatException(
        'The saved location is incomplete.',
      );
    }

    return ReportLocation(
      latitude: (values[0] as num).toDouble(),
      longitude: (values[1] as num).toDouble(),
      accuracyMetres: (values[2] as num).toDouble(),
      capturedAt: DateTime.parse(values[3] as String),
    );
  }

  bool sameAs(ReportLocation? other) {
    return other != null &&
        latitude == other.latitude &&
        longitude == other.longitude &&
        accuracyMetres == other.accuracyMetres &&
        capturedAt == other.capturedAt;
  }
}
''',
  'lib/services/report_location_service.dart': r'''
import 'package:geolocator/geolocator.dart';

import 'auth_service.dart';
import 'backend_service.dart';
import 'report_location.dart';

class ReportLocationService {
  static void checkAccount(String id) {
    if (AuthService.current?.id != id ||
        BackendService.client.auth.currentUser?.id != id) {
      throw StateError(
        'Sign in with the correct account before continuing.',
      );
    }
  }

  static Future<ReportLocation> capture(String id) async {
    checkAccount(id);

    if (!await Geolocator.isLocationServiceEnabled()) {
      throw StateError(
        'Turn on device location, then try again.',
      );
    }

    var permission = await Geolocator.checkPermission();

    checkAccount(id);

    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
    }

    checkAccount(id);

    if (permission == LocationPermission.deniedForever) {
      throw StateError(
        'Location access is blocked. Enable it in app or '
        'browser permissions, then try again.',
      );
    }

    if (permission != LocationPermission.whileInUse &&
        permission != LocationPermission.always) {
      throw StateError(
        'Location permission was not granted. You can still '
        'enter building and room details.',
      );
    }

    final position = await Geolocator.getCurrentPosition(
      locationSettings: const LocationSettings(
        accuracy: LocationAccuracy.high,
        timeLimit: Duration(seconds: 25),
      ),
    );

    checkAccount(id);

    return ReportLocation(
      latitude: position.latitude,
      longitude: position.longitude,
      accuracyMetres: position.accuracy,
      capturedAt: position.timestamp,
    );
  }

  static Future<ReportLocation?> load({
    String? reportId,
    String? workOrderId,
  }) async {
    final id = AuthService.current?.id;

    if (id == null) {
      throw StateError('Sign in to view the saved location.');
    }

    checkAccount(id);

    final raw = await BackendService.client
        .rpc(
          'get_saved_report_location',
          params: {
            'p_report_id': reportId,
            'p_work_order_id': workOrderId,
          },
        )
        .timeout(const Duration(seconds: 25));

    checkAccount(id);

    final row = Map<String, dynamic>.from(raw as Map);

    if ((reportId != null && row['report_id'] != reportId) ||
        (workOrderId != null &&
            row['work_order_id'] != workOrderId)) {
      throw const FormatException(
        'The location belongs to a different report or work order.',
      );
    }

    return ReportLocation.fromRow(row);
  }
}
''',
  'lib/widgets/report_location_widgets.dart': r'''
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../services/auth_service.dart';
import '../services/report_location.dart';
import '../services/report_location_service.dart';
import '../services/report_store.dart';

Future<void> _openLocation(
  BuildContext context,
  ReportLocation point,
) async {
  try {
    final opened = await launchUrl(
      point.mapsUri,
      mode: LaunchMode.externalApplication,
    );

    if (!opened) {
      throw StateError('Could not open Maps.');
    }
  } catch (_) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Could not open Maps. Please try again.',
          ),
        ),
      );
    }
  }
}

class ReportLocationInput extends StatefulWidget {
  const ReportLocationInput({super.key});

  @override
  State<ReportLocationInput> createState() =>
      _ReportLocationInputState();
}

class _ReportLocationInputState
    extends State<ReportLocationInput> {
  late final ReportDraft _draft;
  Object? _token;
  String? _error;

  @override
  void initState() {
    super.initState();
    _draft = ReportStore.instance.draft;
  }

  @override
  void dispose() {
    if (identical(_draft.locationCaptureToken, _token)) {
      _draft.locationCaptureToken = null;
    }
    super.dispose();
  }

  Future<void> _capture() async {
    if (_draft.locationLoading ||
        _draft.pendingSubmission != null) {
      return;
    }

    final id = AuthService.current?.id;

    if (id == null) {
      setState(() {
        _error = 'Sign in before capturing a location.';
      });
      return;
    }

    final token = Object();
    _token = token;

    setState(() {
      _draft.locationCaptureToken = token;
      _error = null;
    });

    try {
      final point = await ReportLocationService.capture(id);

      if (mounted &&
          AuthService.current?.id == id &&
          identical(ReportStore.instance.draft, _draft) &&
          identical(_draft.locationCaptureToken, token) &&
          _draft.pendingSubmission == null) {
        setState(() {
          _draft.reportLocation = point;
        });
      }
    } on TimeoutException {
      if (mounted) {
        setState(() {
          _error =
              'Could not get a location in time. '
              'Move near a window or try again.';
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = error is StateError
              ? error.message
              : 'Could not get a location. '
                'Check device location and permissions.';
        });
      }
    } finally {
      if (identical(_draft.locationCaptureToken, token)) {
        _draft.locationCaptureToken = null;
      }

      if (mounted) setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final point = _draft.reportLocation;
    final locked = _draft.locationLoading ||
        _draft.pendingSubmission != null;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Report location',
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
            const Text(
              'Use this while you are near the affected equipment. '
              'Keep the building and room details accurate.',
            ),
            OutlinedButton.icon(
              onPressed: locked ? null : _capture,
              icon: const Icon(Icons.my_location),
              label: Text(
                _draft.locationLoading
                    ? 'Getting location…'
                    : point == null
                        ? 'Use Current Location'
                        : 'Capture Again',
              ),
            ),
            if (point != null) ...[
              Text(point.coordinates),
              Text(
                'Estimated accuracy: '
                '±${point.accuracyMetres.round()} m',
              ),
              Wrap(
                spacing: 8,
                children: [
                  TextButton.icon(
                    onPressed: () => _openLocation(
                      context,
                      point,
                    ),
                    icon: const Icon(Icons.map_outlined),
                    label: const Text('Open in Maps'),
                  ),
                  TextButton(
                    onPressed: locked
                        ? null
                        : () {
                            setState(() {
                              _draft.reportLocation = null;
                            });
                          },
                    child: const Text('Remove location'),
                  ),
                ],
              ),
            ],
            if (_error != null)
              Text(
                _error!,
                style: TextStyle(
                  color: Theme.of(context).colorScheme.error,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class SavedReportLocation extends StatefulWidget {
  const SavedReportLocation({
    super.key,
    this.reportId,
    this.workOrderId,
  }) : assert((reportId == null) != (workOrderId == null));

  final String? reportId;
  final String? workOrderId;

  @override
  State<SavedReportLocation> createState() =>
      _SavedReportLocationState();
}

class _SavedReportLocationState
    extends State<SavedReportLocation> {
  String? _userId;
  late Future<ReportLocation?> _future;

  void _load() {
    _userId = AuthService.current?.id;

    _future = _userId == null
        ? Future.value(null)
        : ReportLocationService.load(
            reportId: widget.reportId,
            workOrderId: widget.workOrderId,
          );
  }

  void _accountChanged() {
    if (mounted) setState(_load);
  }

  @override
  void initState() {
    super.initState();
    _load();
    AuthService.account.addListener(_accountChanged);
  }

  @override
  void didUpdateWidget(covariant SavedReportLocation old) {
    super.didUpdateWidget(old);

    if (old.reportId != widget.reportId ||
        old.workOrderId != widget.workOrderId) {
      _load();
    }
  }

  @override
  void dispose() {
    AuthService.account.removeListener(_accountChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_userId == null ||
        AuthService.current?.id != _userId) {
      return const SizedBox.shrink();
    }

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: FutureBuilder<ReportLocation?>(
          key: ValueKey(
            '$_userId/${widget.reportId}/${widget.workOrderId}',
          ),
          future: _future,
          builder: (context, snapshot) {
            if (snapshot.connectionState ==
                ConnectionState.waiting) {
              return const Text('Loading saved location…');
            }

            if (snapshot.hasError) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Could not load the saved location.',
                  ),
                  TextButton(
                    onPressed: () => setState(_load),
                    child: const Text('Retry'),
                  ),
                ],
              );
            }

            final point = snapshot.data;

            if (point == null) {
              return const Text(
                'No GPS location was attached. '
                'Use the building and room details.',
              );
            }

            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Captured report location',
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                  ),
                ),
                Text(point.coordinates),
                Text(
                  'Estimated accuracy: '
                  '±${point.accuracyMetres.round()} m',
                ),
                OutlinedButton.icon(
                  onPressed: () => _openLocation(
                    context,
                    point,
                  ),
                  icon: const Icon(Icons.map_outlined),
                  label: const Text('Open in Maps'),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
''',
  'lib/services/report_submission_service.dart': r'''
import 'package:uuid/uuid.dart';

import '../models/report.dart';
import 'backend_service.dart';
import 'report_location.dart';
import 'report_persistence.dart';
import 'report_photo_service.dart';

class ReportSubmissionRequest {
  ReportSubmissionRequest({
    required this.userId,
    required String category,
    required String equipmentId,
    required String building,
    required String room,
    required String description,
    required String impact,
    required Urgency urgency,
    this.photo,
    this.location,
  }) : parameters = _makeParameters(
         userId,
         category,
         equipmentId,
         building,
         room,
         description,
         impact,
         urgency,
         photo,
         location,
       );

  final String userId;
  final ReportPhoto? photo;
  final ReportLocation? location;
  final Map<String, dynamic> parameters;

  static Map<String, dynamic> _makeParameters(
    String userId,
    String category,
    String equipmentId,
    String building,
    String room,
    String description,
    String impact,
    Urgency urgency,
    ReportPhoto? photo,
    ReportLocation? location,
  ) {
    final requestId = const Uuid().v4();

    return Map.unmodifiable({
      'p_request_id': requestId,
      'p_category': category.trim(),
      'p_equipment_id': equipmentId.trim(),
      'p_building': building.trim(),
      'p_room': room.trim(),
      'p_description': description.trim(),
      'p_impact': impact.trim(),
      'p_urgency': urgency.name,
      ...?location?.parameters,
      'p_photo_path': photo == null
          ? null
          : '$userId/$requestId.${photo.extension}',
    });
  }
}

class ReportSubmissionService {
  static Future<Report> submit(
    ReportSubmissionRequest request,
  ) async {
    ReportPhotoService.checkAccount(request.userId);

    final parameters = request.parameters;

    for (final key in ['p_category', 'p_building', 'p_room']) {
      final text = parameters[key] as String;

      if (text.isEmpty || text.length > 100) {
        throw ArgumentError(
          'Return to the details page and check '
          'the category and location.',
        );
      }
    }

    final description = parameters['p_description'] as String;
    final impact = parameters['p_impact'] as String;

    if (description.isEmpty ||
        description.length > 2000 ||
        impact.isEmpty ||
        impact.length > 2000 ||
        (parameters['p_equipment_id'] as String).length > 100) {
      throw ArgumentError(
        'Use 1-2000 characters for the description and impact.',
      );
    }

    final photo = request.photo;

    if (photo != null) {
      await ReportPhotoService.upload(
        request.userId,
        parameters['p_photo_path'] as String,
        photo,
      );
    }

    ReportPhotoService.checkAccount(request.userId);

    final response = await BackendService.client
        .rpc('submit_report_with_location', params: parameters)
        .timeout(const Duration(seconds: 25));

    ReportPhotoService.checkAccount(request.userId);

    final row = Map<String, dynamic>.from(response as Map);
    final savedLocation = ReportLocation.fromRow(row);

    final wrongLocation = request.location == null
        ? savedLocation != null
        : !request.location!.sameAs(savedLocation);

    if (wrongLocation ||
        row['reporter_id'] != request.userId ||
        row['client_request_id'] != parameters['p_request_id'] ||
        row['initial_photo_path'] != parameters['p_photo_path'] ||
        row['has_photo'] != (photo != null)) {
      throw const FormatException(
        'The saved report does not match this submission.',
      );
    }

    return decodeReport(row);
  }

  static Report decodeReport(Map<String, dynamic> row) =>
      RepairSnapshotCodec.readReport({
        'id': row['id'],
        'category': row['category'],
        'equipmentId': row['equipment_id'],
        'building': row['building'],
        'room': row['room'],
        'description': row['description'],
        'impact': row['impact'],
        'urgency': row['urgency'],
        'hasPhoto': row['has_photo'],
        'reporterEmail': row['reporter_email'],
        'createdAt': row['created_at'],
        'status': row['status'],
        'managerNote': row['manager_note'],
        'updatedAt': row['updated_at'],
        'notifiedAt': row['notified_at'],
        'coordinatorPriority': row['coordinator_priority'],
        'estimatedMinutes': row['estimated_minutes'],
        'reviewedBy': row['reviewed_by'],
        'reviewedAt': row['reviewed_at'],
        'workOrderId': row['work_order_id'],
        'clarificationMessages': row['clarification_messages'],
        'repairFeedback': row['repair_feedback'],
      });
}
''',
};

const marker = '// MYREPAIR_LOCATION_V1';

String after(
    String source,
    String pattern,
    String code,
    ) {
  final matches = RegExp(pattern).allMatches(source).toList();

  if (matches.length != 1) {
    throw StateError(
      'Cannot find one code location: $pattern. '
          'No project files changed.',
    );
  }

  return source.substring(0, matches.single.end) +
      code +
      source.substring(matches.single.end);
}

String addImport(String source, String uri) {
  return source.contains("import '$uri';")
      ? source
      : "import '$uri';\n$source";
}

void main() {
  final paths = [
    'lib/services/report_store.dart',
    'lib/screens/issue_details_screen.dart',
    'lib/screens/impact_photos_screen.dart',
    'lib/screens/management_report_screen.dart',
    'lib/screens/reporter_report_details.dart',
    'lib/screens/shared_technician_work_order_screen.dart',
  ];

  final writes = <String, String>{};

  for (final path in paths) {
    if (!File(path).existsSync()) {
      throw StateError(
        'Missing $path. Run this from your Flutter project folder.',
      );
    }

    var source = File(path).readAsStringSync();

    if (source.contains(marker)) continue;

    if (path.endsWith('/report_store.dart')) {
      source = addImport(source, 'report_location.dart');

      source = after(
        source,
        r'class\s+ReportDraft\s*\{',
        '''
  ReportLocation? reportLocation;
  Object? locationCaptureToken;
  bool get locationLoading => locationCaptureToken != null;
''',
      );
    } else if (
    path.endsWith('/impact_photos_screen.dart')
    ) {
      source = after(
        source,
        r'\bReportSubmissionRequest\s*\(',
        '\n        location: ReportStore.instance.draft.reportLocation,',
      );
    } else {
      source = addImport(
        source,
        '../widgets/report_location_widgets.dart',
      );

      if (path.endsWith('/issue_details_screen.dart')) {
        source = after(
          source,
          r'void\s+_next\s*\(\s*\)\s*\{',
          '''
    if (ReportStore.instance.draft.locationLoading) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Wait for location capture to finish.'),
        ),
      );
      return;
    }
''',
        );

        source = after(
          source,
          r'\b(?:const\s+)?StepHeader\([^()]*\)\s*,',
          '\n            const ReportLocationInput(),',
        );
      } else if (
      path.endsWith('/management_report_screen.dart')
      ) {
        source = after(
          source,
          r'_ReportOverview\s*\(\s*report:\s*report\s*,?\s*\)\s*,',
          '\n                    SavedReportLocation(reportId: report.id),',
        );
      } else {
        final arguments =
        path.endsWith('/reporter_report_details.dart')
            ? 'reportId: report.id'
            : 'workOrderId: job.id';

        source = after(
          source,
          r'\bListView\s*\([\s\S]*?\bchildren:\s*\[',
          '\n              SavedReportLocation($arguments),',
        );
      }
    }

    writes[path] = '$marker\n$source';
  }

  const manifestPath =
      'android/app/src/main/AndroidManifest.xml';

  if (!File(manifestPath).existsSync()) {
    throw StateError(
      'Missing $manifestPath. No project files changed.',
    );
  }

  final manifest = File(manifestPath).readAsStringSync();
  var permissions = '';

  for (final name in [
    'INTERNET',
    'ACCESS_COARSE_LOCATION',
    'ACCESS_FINE_LOCATION',
  ]) {
    final pattern = RegExp(
      '<uses-permission\\b[^>]*android:name=["\']'
          'android\\.permission\\.$name["\']',
    );

    if (!pattern.hasMatch(manifest)) {
      permissions +=
      '\n    <uses-permission '
          'android:name="android.permission.$name" />';
    }
  }

  if (permissions.isNotEmpty) {
    writes[manifestPath] = after(
      manifest,
      r'<manifest\b[^>]*>',
      permissions,
    );
  }

  for (final entry in generatedFiles.entries) {
    if (!File(entry.key).existsSync() ||
        !File(entry.key).readAsStringSync().contains(marker)) {
      writes[entry.key] = '$marker\n${entry.value}';
    }
  }

  if (writes.isEmpty) {
    stdout.writeln('Report location is already connected.');
    return;
  }

  final staging = Directory.systemTemp.createTempSync(
    'myrepair-location-check-',
  );

  try {
    final staged = <String>[];

    for (final entry in writes.entries) {
      if (!entry.key.endsWith('.dart')) continue;

      final file = File('${staging.path}/${entry.key}');
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(entry.value);
      staged.add(file.path);
    }

    final check = Process.runSync(
      Platform.resolvedExecutable,
      ['format', '--output=none', ...staged],
    );

    if (check.exitCode != 0) {
      throw StateError(
        'The updated code could not be parsed. '
            'No project files changed.\n${check.stderr}',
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
    'myrepair-location-backup-',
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
    'Report location connected. Backup: ${backup.path}',
  );
}