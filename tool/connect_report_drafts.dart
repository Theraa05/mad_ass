// MYREPAIR_DRAFT_INSTALLER_V2
import 'dart:io';

const marker = '// MYREPAIR_AUTOSAVE_V1';

String once(
    String source,
    RegExp pattern,
    String Function(Match) replace,
    String label,
    ) {
  final matches = pattern.allMatches(source).toList();

  if (matches.length != 1) {
    throw StateError(
      'Cannot identify $label. No project files changed.',
    );
  }

  return source.replaceRange(
    matches.single.start,
    matches.single.end,
    replace(matches.single),
  );
}

String addImport(String source, String line) =>
    source.contains(line) ? source : '$line\n$source';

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



String patchSubmission(String source) {
  if (source.contains(marker)) return source;

  source = once(
    source,
    RegExp(r'this\.location\s*,'),
        (m) => '${m[0]}\n    String? requestId,',
    'location constructor parameter',
  );

  source = once(
    source,
    RegExp(r'photo\s*,\s*location\s*,\s*\)'),
        (_) => 'photo, location, requestId, )',
    'submission parameter builder',
  );

  source = once(
    source,
    RegExp(r'ReportLocation\?\s+location\s*,\s*\)'),
        (_) => 'ReportLocation? location, String? restoredRequestId, )',
    'submission builder signature',
  );

  source = once(
    source,
    RegExp(r'final\s+requestId\s*=\s*const\s+Uuid\(\)\.v4\(\)\s*;'),
        (_) =>
    "final requestId = restoredRequestId ?? const Uuid().v4();\n"
        "    if (!RegExp(r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}"
    r"$').hasMatch(requestId)) {"
    '\n'
        "      throw ArgumentError('Invalid saved submission reference.');\n    }",
    'submission reference',
  );

  return '$marker\n$source';
}

String patchLocation(String source) => source;



void main() {
  final edits = <String, String>{...payload};

  final transforms = <String, String Function(String)>{
    'lib/services/report_store.dart': patchStore,
    'lib/services/report_submission_service.dart': patchSubmission,
    'lib/widgets/report_location_widgets.dart': patchLocation,
  };

  for (final entry in transforms.entries) {
    final file = File(entry.key);

    if (!file.existsSync()) {
      throw StateError(
        'Missing ${entry.key}. Run this from the Flutter project folder. '
            'No files changed.',
      );
    }

    edits[entry.key] = entry.value(file.readAsStringSync());
  }

  for (final path in [
    'lib/screens/issue_details_screen.dart',
    'lib/screens/impact_photos_screen.dart',
  ]) {
    if (!File(path).existsSync()) {
      throw StateError('Missing $path. No files changed.');
    }
  }

  final changed = edits.entries.where((entry) {
    final file = File(entry.key);

    return !file.existsSync() ||
        file.readAsStringSync().replaceAll('\r\n', '\n').trim() !=
            entry.value.replaceAll('\r\n', '\n').trim();
  }).toList();

  if (changed.isEmpty) {
    stdout.writeln('Report autosave is already connected.');
    return;
  }

  final backup = Directory.systemTemp.createTempSync('myrepair-autosave-');

  for (final entry in changed) {
    final file = File(entry.key);

    if (file.existsSync()) {
      final saved = File('${backup.path}/${entry.key}');
      saved.parent.createSync(recursive: true);
      file.copySync(saved.path);
    }
  }

  for (final entry in changed) {
    final file = File(entry.key);
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(entry.value);
  }

  stdout.writeln(
    'Report autosave connected. Backup: ${backup.path}',
  );
}

const payload = <String, String>{
  'lib/services/report_draft_autosave.dart': r'''// MYREPAIR_DRAFT_BACK_FIX_V1

import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as sb;
import 'package:uuid/uuid.dart';
import 'auth_service.dart';
import 'backend_service.dart';
import 'report_location.dart';
import 'report_photo_service.dart';
import 'report_store.dart';
import 'report_submission_service.dart';
import '../models/report.dart';

class ReportDraftAutosave extends ChangeNotifier {
  ReportDraftAutosave({
    this.delay = const Duration(milliseconds: 900),
    Future<dynamic> Function(String, Map<String, dynamic>)? rpc,
  }) : _rpc = rpc ?? _call {
    AuthService.account.addListener(_accountChanged);
  }

  static final instance = ReportDraftAutosave();
  final Duration delay;
  final Future<dynamic> Function(String, Map<String, dynamic>) _rpc;

  static Future<dynamic> _call(
    String name,
    Map<String, dynamic> args,
  ) async {
    final id = AuthService.current?.id;

    if (id == null ||
        BackendService.client.auth.currentUser?.id != id) {
      throw StateError('Sign in again to save your draft.');
    }

    final result = await BackendService.client
        .rpc(name, params: args)
        .timeout(const Duration(seconds: 45));

    if (AuthService.current?.id != id ||
        BackendService.client.auth.currentUser?.id != id) {
      throw StateError(
        'Your account changed. Open the report form again.',
      );
    }

    return result;
  }

  String? _owner, _id;
  DateTime? _expiresAt;
  ReportDraft? _draft;
  ReportPhoto? _savedPhoto;
  int _version = 0, _revision = 0, _generation = 0;
  Timer? _timer;
  Future<void>? _opening;
  Future<bool>? _saving;
  _DraftSave? _retry;
  bool _disposed = false;

  bool loading = false;
  bool loaded = false;
  bool dirty = false;
  bool completed = false;
  bool conflict = false;

  String? loadError, saveError;

  bool get saving => _saving != null;

  bool get staleLocation {
    final point = _draft?.reportLocation;

    return _draft?.pendingSubmission == null &&
        point != null &&
        DateTime.now().toUtc().difference(point.capturedAt) >
            const Duration(hours: 24);
  }

  bool get ready => loaded && _owns(_generation);

  String get message =>
      saveError ??
      (dirty || saving
          ? 'Saving draft…'
          : _version > 0
          ? 'Draft saved. Unfinished drafts expire after 7 days.'
          : 'Your changes will save automatically.');

  bool _owns(int generation) =>
      !_disposed &&
      generation == _generation &&
      _owner != null &&
      AuthService.current?.id == _owner &&
      AuthService.current?.role == UserRole.reporter &&
      identical(ReportStore.instance.draft, _draft);

  void _accountChanged() {
    _expiresAt = null;
    ReportStore.instance.resetDraft();
    _generation++;
    _timer?.cancel();
    _timer = null;
    _opening = null;
    _saving = null;
    _owner = null;
    _draft = null;
    _id = null;
    _savedPhoto = null;
    _retry = null;
    _version = 0;
    _revision = 0;
    loading = false;
    loaded = false;
    dirty = false;
    completed = false;
    loadError = null;
    saveError = null;
    conflict = false;
    notifyListeners();
  }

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



  Future<void> _load(int generation) async {
    try {
      final raw = await _rpc('load_my_report_draft', {});

      if (!_owns(generation)) return;

      if (raw != null) {
        final row = Map<String, dynamic>.from(raw as Map);
        _expiresAt = DateTime.tryParse(row['expires_at'] as String? ?? '')?.toUtc();
        final data = Map<String, dynamic>.from(row['content'] as Map);
        final draft = _draft!;

        _id = row['draft_id'] as String;
        _version = (row['version'] as num).toInt();
        draft.category = data['category'] as String;
        draft.equipmentId = data['equipment_id'] as String;
        draft.building = data['building'] as String;
        draft.room = data['room'] as String;
        draft.description = data['description'] as String;
        draft.autosaveImpact = data['impact'] as String;
        draft.autosaveUrgency =
            Urgency.values.byName(data['urgency'] as String);

        draft.reportLocation = data['location'] == null
            ? null
            : ReportLocation.fromRow(
                Map<String, dynamic>.from(data['location'] as Map),
              );

        draft.autosavePhoto = row['photo_base64'] == null
            ? null
            : ReportPhoto.fromBytes(
                base64Decode(row['photo_base64'] as String),
                row['photo_name'] as String,
              );

        _savedPhoto = draft.autosavePhoto;
        final pending = data['pending_request_id'] as String?;

        draft.pendingSubmission = pending == null
            ? null
            : ReportSubmissionRequest(
                userId: _owner!,
                requestId: pending,
                category: draft.category,
                equipmentId: draft.equipmentId,
                building: draft.building,
                room: draft.room,
                description: draft.description,
                impact: draft.autosaveImpact,
                urgency: draft.autosaveUrgency,
                photo: draft.autosavePhoto,
                location: draft.reportLocation,
              );
      }

      loaded = true;
      // MYREPAIR_DRAFT_MODEL_LOCATION_V1
      final watchedDraft = _draft!;
      watchedDraft.onLocationChanged = () {
        if (identical(_draft, watchedDraft)) changed();
      };
    } catch (error) {
      if (_owns(generation)) {
        loadError = _error(
          error,
          'Could not load your draft. Check your connection and retry.',
        );
      }
    } finally {
      if (_owns(generation)) {
        loading = false;
        notifyListeners();
      }
    }
  }

  void changed() {
    if (!ready || completed || _draft!.pendingSubmission != null) return;
    _changed();
  }

  void _changed() {
    _revision++;
    dirty = true;
    if (!conflict) saveError = null;
    _timer?.cancel();
    _timer = Timer(delay, () => unawaited(flush()));
    notifyListeners();
  }

  Future<bool> beforeSubmit(ReportSubmissionRequest request) async {
    if (!ready || request.userId != _owner) return false;
    if (completed) return true;

    _draft!.pendingSubmission = request;
    _changed();
    return flush();
  }

  _DraftSave _capture() {
    final draft = _draft!;
    final pending = draft.pendingSubmission;
    final p = pending?.parameters;
    final point = pending?.location ?? draft.reportLocation;
    final photo = pending?.photo ?? draft.autosavePhoto;

    final action = identical(photo, _savedPhoto)
        ? 'keep'
        : photo == null
        ? 'remove'
        : 'replace';

    return _DraftSave(_revision, photo, {
      'p_draft_id': _id,
      'p_save_id': const Uuid().v4(),
      'p_expected_version': _version,
      'p_content': {
        'category': p?['p_category'] ?? draft.category,
        'equipment_id': p?['p_equipment_id'] ?? draft.equipmentId,
        'building': p?['p_building'] ?? draft.building,
        'room': p?['p_room'] ?? draft.room,
        'description': p?['p_description'] ?? draft.description,
        'impact': p?['p_impact'] ?? draft.autosaveImpact,
        'urgency': p?['p_urgency'] ?? draft.autosaveUrgency.name,
        'pending_request_id': p?['p_request_id'],
        'location': point == null
            ? null
            : {
                'location_latitude': point.latitude,
                'location_longitude': point.longitude,
                'location_accuracy_m': point.accuracyMetres,
                'location_captured_at': point.capturedAt.toIso8601String(),
              },
      },
      'p_photo_action': action,
      'p_photo_name': action == 'replace' ? photo!.name : null,
      'p_photo_base64':
          action == 'replace' ? base64Encode(photo!.bytes) : null,
    });
  }

  Future<bool> flush() async {
    _timer?.cancel();
    _timer = null;

    if (!ready) return false;
    if (completed) return true;

    final current = _saving;

    if (current != null) {
      final ok = await current;
      if (!ok || !ready) return false;
      if (dirty && saveError == null) return flush();
      return ok;
    }

    if (!dirty) return true;

    final task = _save(_generation);
    _saving = task;
    notifyListeners();

    try {
      return await task;
    } finally {
      if (identical(_saving, task)) {
        _saving = null;
        notifyListeners();
      }
    }
  }

  Future<bool> _save(int generation) async {
    while (dirty && _owns(generation) && !completed) {
      final operation = _retry ??= _capture();

      try {
        final raw = await _rpc(
          'save_my_report_draft',
          operation.parameters,
        );

        if (!_owns(generation)) return false;

        final result = Map<String, dynamic>.from(raw as Map);

        if (result['submitted_report_id'] != null) {
          completed = true;
          dirty = false;
          _retry = null;
          notifyListeners();
          return true;
        }

        if (result['draft_id'] != _id ||
            result['last_save_id'] != operation.parameters['p_save_id']) {
          throw const FormatException(
            'The draft save could not be confirmed. Retry the save.',
          );
        }

        _version = (result['version'] as num).toInt();
        _expiresAt = DateTime.tryParse(result['expires_at'] as String? ?? '')?.toUtc();
        _savedPhoto = operation.photo;
        _retry = null;
        dirty = _revision != operation.revision;
        saveError = null;
        conflict = false;
        notifyListeners();
      } catch (error) {
        if (_owns(generation)) {
          conflict =
              error is sb.PostgrestException && error.code == 'PT409';

          saveError = _error(
            error,
            'Draft not saved. Check your connection and tap Retry.',
          );

          notifyListeners();
        }

        return false;
      }
    }

    return _owns(generation);
  }

  void submitted() {
    _timer?.cancel();
    _timer = null;
    completed = true;
    dirty = false;
    _retry = null;
    _savedPhoto = null;
    _draft = null;
    loaded = false;
    notifyListeners();
  }

  static String _error(Object error, String fallback) => switch (error) {
    sb.PostgrestException e => e.message,
    sb.AuthException _ => 'Sign in again to save your draft.',
    StateError e => e.message,
    FormatException e => e.message,
    _ => fallback,
  };

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    _timer?.cancel();
    AuthService.account.removeListener(_accountChanged);
    super.dispose();
  }
}

class _DraftSave {
  const _DraftSave(this.revision, this.photo, this.parameters);

  final int revision;
  final ReportPhoto? photo;
  final Map<String, dynamic> parameters;
}
''',

  'lib/widgets/report_draft_widgets.dart': r'''// MYREPAIR_DRAFT_BACK_FIX_V1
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
''',

  'lib/screens/issue_details_screen.dart': r'''
import 'package:flutter/material.dart';
import '../data/categories.dart';
import '../routes.dart';
import '../services/report_draft_autosave.dart';
import '../services/report_store.dart';
import '../widgets/category_grid.dart';
import '../widgets/common.dart';
import '../widgets/report_draft_widgets.dart';
import '../widgets/report_location_widgets.dart';

class IssueDetailsScreen extends StatelessWidget {
  const IssueDetailsScreen({super.key});

  @override
  Widget build(BuildContext context) =>
      const ReportDraftGate(child: _IssueDetailsForm());
}

class _IssueDetailsForm extends StatefulWidget {
  const _IssueDetailsForm();

  @override
  State<_IssueDetailsForm> createState() => _IssueDetailsFormState();
}

class _IssueDetailsFormState extends State<_IssueDetailsForm> {
  static const buildings = ['Block A', 'Block B', 'Block C', 'Block D'];
  static const rooms = ['201H', '202H', '203H'];

  final draft = ReportStore.instance.draft;

  late String building =
      buildings.contains(draft.building) ? draft.building : buildings.first;
  late String room = rooms.contains(draft.room) ? draft.room : rooms.first;
  late int category = initialCategory();

  late final equipment = TextEditingController(text: draft.equipmentId);
  late final description = TextEditingController(text: draft.description);

  bool get locked => draft.pendingSubmission != null;

  int initialCategory() {
    final index =
        repairCategories.indexWhere((c) => c.label == draft.category);
    return index < 0 ? 0 : index;
  }

  @override
  void dispose() {
    equipment.dispose();
    description.dispose();
    super.dispose();
  }

  void changed([String? value]) {
    if (locked || !identical(ReportStore.instance.draft, draft)) return;

    draft.category = repairCategories[category].label;
    draft.building = building;
    draft.room = room;
    draft.equipmentId = equipment.text;
    draft.description = description.text;

    ReportDraftAutosave.instance.changed();
  }

  void next() {
    if (draft.locationLoading) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Wait for location capture to finish.'),
        ),
      );
      return;
    }

    if (ReportDraftAutosave.instance.staleLocation) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'This saved GPS location is over 24 hours old. '
            'Capture it again or remove it.',
          ),
        ),
      );
      return;
    }

    if (!locked &&
        (equipment.text.trim().isEmpty ||
            description.text.trim().isEmpty)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Please fill in the equipment ID and description.',
          ),
        ),
      );
      return;
    }

    if (!locked) changed();
    Navigator.pushNamed(context, AppRoutes.impact);
  }

  Widget dropdown(
    IconData icon,
    String value,
    List<String> items,
    ValueChanged<String> update,
  ) =>
      DropdownButtonFormField<String>(
        initialValue: value,
        isExpanded: true,
        decoration: InputDecoration(
          prefixIcon: Icon(icon, size: 20),
        ),
        items: items
            .map((v) => DropdownMenuItem(value: v, child: Text(v)))
            .toList(),
        onChanged: locked
            ? null
            : (v) {
                if (v != null) {
                  setState(() => update(v));
                  changed();
                }
              },
      );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        leading: const BackButton(),
        title: const Text('Report an Issue'),
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
          children: [
            const StepHeader(
              step: 1,
              total: 2,
              title: 'Issue details',
            ),
            const ReportDraftStatus(),
            const ReportLocationInput(),
            const FieldLabel('Building *'),
            dropdown(
              Icons.apartment_rounded,
              building,
              buildings,
              (v) => building = v,
            ),
            const FieldLabel('Room / Area *'),
            dropdown(
              Icons.meeting_room_outlined,
              room,
              rooms,
              (v) => room = v,
            ),
            const FieldLabel('Category *'),
            IgnorePointer(
              ignoring: locked,
              child: CategoryGrid(
                selected: category,
                onSelected: (i) {
                  setState(() => category = i);
                  changed();
                },
              ),
            ),
            const FieldLabel('Equipment ID *'),
            TextField(
              controller: equipment,
              readOnly: locked,
              maxLength: 100,
              onChanged: changed,
              decoration: const InputDecoration(
                hintText: 'AC-D203H-101',
                prefixIcon: Icon(Icons.qr_code_2_rounded, size: 20),
              ),
            ),
            const FieldLabel('Description *'),
            TextField(
              controller: description,
              readOnly: locked,
              maxLines: 4,
              maxLength: 2000,
              onChanged: changed,
              decoration: const InputDecoration(
                hintText: 'Describe the equipment problem.',
              ),
            ),
            if (locked)
              const Text(
                'A submission is awaiting confirmation. '
                'Continue to retry the same submission.',
              ),
            const SizedBox(height: 24),
            FilledButton.icon(
              onPressed: next,
              icon: const Icon(Icons.arrow_forward_rounded),
              label: const Text('Continue'),
            ),
          ],
        ),
      ),
    );
  }
}
''',

  'lib/screens/impact_photos_screen.dart': r'''
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as sb;
import '../models/report.dart';
import '../routes.dart';
import '../services/auth_service.dart';
import '../services/report_draft_autosave.dart';
import '../services/report_photo_service.dart';
import '../services/report_store.dart';
import '../services/report_submission_service.dart';
import '../theme/app_theme.dart';
import '../widgets/common.dart';
import '../widgets/report_draft_widgets.dart';

class ImpactPhotosScreen extends StatelessWidget {
  const ImpactPhotosScreen({super.key});

  @override
  Widget build(BuildContext context) =>
      const ReportDraftGate(child: _ImpactPhotosForm());
}

class _ImpactPhotosForm extends StatefulWidget {
  const _ImpactPhotosForm();

  @override
  State<_ImpactPhotosForm> createState() => _ImpactPhotosFormState();
}

class _ImpactPhotosFormState extends State<_ImpactPhotosForm> {
  final store = ReportStore.instance;
  final save = ReportDraftAutosave.instance;

  late final draft = store.draft;
  late final impact = TextEditingController(text: draft.autosaveImpact);
  late int urgency = draft.autosaveUrgency.index;
  late ReportPhoto? photo = draft.autosavePhoto;
  late Uint8List? preview = photo?.bytes;
  late ReportSubmissionRequest? request = draft.pendingSubmission;

  bool submitting = false;
  bool picking = false;
  bool photoReady = false;
  String? error;

  bool get locked => submitting || request != null;

  static const levels = [
    ('Low', Icons.sentiment_satisfied_alt_rounded),
    ('Medium', Icons.sentiment_neutral_rounded),
    ('High', Icons.warning_amber_rounded),
  ];

  @override
  void initState() {
    super.initState();
    impact.addListener(changed);
  }

  @override
  void dispose() {
    impact.removeListener(changed);
    impact.dispose();
    super.dispose();
  }

  void changed() {
    if (locked || !identical(store.draft, draft)) return;

    draft.autosaveImpact = impact.text;
    draft.autosaveUrgency = Urgency.values[urgency];
    draft.autosavePhoto = photo;
    save.changed();
  }

  Future<void> pickPhoto() async {
    if (locked || picking) return;

    setState(() {
      picking = true;
      error = null;
    });

    try {
      final file = await openFile(
        acceptedTypeGroups: const [
          XTypeGroup(
            label: 'JPEG or PNG',
            extensions: ['jpg', 'jpeg', 'png'],
            mimeTypes: ['image/jpeg', 'image/png'],
            uniformTypeIdentifiers: ['public.jpeg', 'public.png'],
          ),
        ],
      );

      if (file == null || !mounted) return;

      if (await file.length() > ReportPhoto.maxBytes) {
        throw ArgumentError('Choose a photo smaller than 5 MB.');
      }

      final selected = ReportPhoto.fromBytes(
        await file.readAsBytes(),
        file.name,
      );

      final bytes = selected.bytes;

      final codec = await ui.instantiateImageCodec(
        bytes,
        targetWidth: 1600,
        allowUpscaling: false,
      );

      try {
        final frame = await codec.getNextFrame();
        frame.image.dispose();
      } finally {
        codec.dispose();
      }

      if (!mounted || !identical(store.draft, draft)) return;

      setState(() {
        photo = selected;
        preview = bytes;
        photoReady = false;
      });

      changed();
    } on ArgumentError catch (e) {
      if (mounted) setState(() => error = '${e.message}');
    } catch (_) {
      if (mounted) {
        setState(() => error = 'Choose another JPEG or PNG photo.');
      }
    } finally {
      if (mounted) setState(() => picking = false);
    }
  }

  void previewResult(ReportPhoto current, bool ready) {
    if (photoReady == ready) return;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          identical(photo, current) &&
          photoReady != ready) {
        setState(() => photoReady = ready);
      }
    });
  }

  void unlock() {
    draft.pendingSubmission = null;
    request = null;
    save.changed();
  }

  Future<void> submit() async {
    if (submitting || picking || (photo != null && !photoReady)) return;

    final userId = AuthService.current?.id;

    if (userId == null) {
      setState(() => error = 'Sign in before submitting.');
      return;
    }

    if (request == null && save.staleLocation) {
      setState(() {
        error = 'Go back to Issue details and capture the GPS '
            'location again or remove it.';
      });
      return;
    }

    if (request == null &&
        (impact.text.trim().isEmpty ||
            impact.text.trim().length > 2000)) {
      setState(() {
        error = 'Describe the impact using 1-2000 characters.';
      });
      return;
    }

    changed();

    setState(() {
      submitting = true;
      error = null;
    });

    try {
      request ??= ReportSubmissionRequest(
        userId: userId,
        category: draft.category,
        equipmentId: draft.equipmentId,
        building: draft.building,
        room: draft.room,
        description: draft.description,
        impact: impact.text.trim(),
        urgency: Urgency.values[urgency],
        photo: photo,
        location: draft.reportLocation,
      );

      if (!await save.beforeSubmit(request!)) {
        if (mounted) {
          setState(() {
            error = save.saveError ??
                'Save the draft before retrying submission.';
          });
        }
        return;
      }

      final report = await store.submitShared(request!);
      save.submitted();

      if (!mounted) return;

      Navigator.pushNamedAndRemoveUntil(
        context,
        AppRoutes.submitted,
        (route) => route.isFirst,
        arguments: report,
      );
    } on ArgumentError catch (e) {
      if (mounted) {
        setState(() {
          unlock();
          error = '${e.message}';
        });
      }
    } catch (e, stack) {
      debugPrint(
        'MYREPAIR submission failed (${e.runtimeType}): $e',
      );
      debugPrintStack(stackTrace: stack);

      if (!mounted) return;

      setState(() {
        if (e is sb.PostgrestException && e.code == '22023') {
          unlock();
        }

        error = switch (e) {
          sb.StorageException x => 'Photo upload: ${x.message}',
          sb.PostgrestException x =>
            'Saving report (${x.code}): ${x.message}',
          sb.AuthException _ => 'Sign in again before submitting.',
          StateError x => x.message,
          FormatException x => x.message,
          _ =>
            'Could not confirm the submission. Retry the same submission.',
        };
      });
    } finally {
      if (mounted) setState(() => submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final selectedPhoto = photo;
    final selectedPreview = preview;

    return PopScope(
      canPop: !submitting,
      child: Scaffold(
        appBar: AppBar(
          leading:
              submitting ? const SizedBox.shrink() : const BackButton(),
          title: const Text('Report an Issue'),
        ),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
            children: [
              const StepHeader(
                step: 2,
                total: 2,
                title: 'Impact and photos',
              ),
              const ReportDraftStatus(),
              AppCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      draft.equipmentId,
                      style: const TextStyle(
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    Text(
                      '${draft.category} · ${draft.building} '
                      'Room ${draft.room}',
                    ),
                  ],
                ),
              ),
              const FieldLabel('How urgent is it?'),
              Wrap(
                spacing: 8,
                children: [
                  for (var i = 0; i < levels.length; i++)
                    ChoiceChip(
                      avatar: Icon(levels[i].$2, size: 18),
                      label: Text(levels[i].$1),
                      selected: urgency == i,
                      selectedColor: TarumtColors.primaryTint,
                      onSelected: locked
                          ? null
                          : (_) {
                              setState(() => urgency = i);
                              changed();
                            },
                    ),
                ],
              ),
              const FieldLabel('How does it affect the space? *'),
              TextField(
                controller: impact,
                readOnly: locked,
                maxLines: 3,
                maxLength: 2000,
                decoration: const InputDecoration(
                  hintText:
                      'Describe how the problem affects this space.',
                ),
              ),
              const FieldLabel('Photo attachments'),
              OutlinedButton.icon(
                onPressed: locked || picking ? null : pickPhoto,
                icon: const Icon(Icons.add_a_photo_outlined),
                label: Text(
                  picking
                      ? 'Opening photo…'
                      : photo == null
                      ? 'Add photo'
                      : 'Replace photo',
                ),
              ),
              if (selectedPhoto != null && selectedPreview != null) ...[
                const SizedBox(height: 10),
                ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: Image.memory(
                    selectedPreview,
                    cacheWidth: 1600,
                    height: 220,
                    width: double.infinity,
                    fit: BoxFit.contain,
                    frameBuilder: (context, child, frame, sync) {
                      if (frame != null || sync) {
                        previewResult(selectedPhoto, true);
                      }
                      return child;
                    },
                    errorBuilder: (context, e, stack) {
                      previewResult(selectedPhoto, false);
                      return const Text(
                        'Choose another image; this preview could not '
                        'be displayed.',
                      );
                    },
                  ),
                ),
                Text(
                  selectedPhoto.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                TextButton.icon(
                  onPressed: locked || picking
                      ? null
                      : () {
                          setState(() {
                            photo = null;
                            preview = null;
                            photoReady = false;
                          });
                          changed();
                        },
                  icon: const Icon(Icons.delete_outline),
                  label: const Text('Remove photo'),
                ),
              ],
              const Text(
                'Optional · JPEG or PNG · up to 5 MB',
                style: TextStyle(
                  fontSize: 12,
                  color: TarumtColors.muted,
                ),
              ),
              if (error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 16),
                  child: Text(
                    error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
              const SizedBox(height: 24),
              FilledButton.icon(
                onPressed: submitting ||
                        picking ||
                        (photo != null && !photoReady)
                    ? null
                    : submit,
                icon: submitting
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                        ),
                      )
                    : const Icon(Icons.send_rounded),
                label: Text(
                  submitting
                      ? 'Submitting report…'
                      : request == null
                      ? 'Submit Report'
                      : 'Retry submission',
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
''',
};