// MYREPAIR_DRAFT_BACK_FIX_V1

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
