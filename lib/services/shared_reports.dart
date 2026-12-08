import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as sb;

import '../models/report.dart';
import 'auth_service.dart';
import 'backend_service.dart';
import 'local_database.dart';
import 'report_submission_service.dart';

enum SharedReportsStatus { inactive, loading, ready, failed }

class SharedReports extends ChangeNotifier {
  SharedReports({
    Future<List<Map<String, dynamic>>> Function()? fetchRows,
    Future<Map<String, Object?>?> Function(String)? readCache,
    Future<void> Function(String, Map<String, Object?>)? writeCache,
    this.liveUpdates = true,
  }) : _fetchRows = fetchRows ?? _fetchAll,
       _readCache = readCache ?? LocalDatabase.instance.readRecord,
       _writeCache = writeCache ?? LocalDatabase.instance.writeRecord;

  final Future<List<Map<String, dynamic>>> Function() _fetchRows;
  final Future<Map<String, Object?>?> Function(String) _readCache;
  final Future<void> Function(String, Map<String, Object?>) _writeCache;
  final bool liveUpdates;

  final List<Report> _reports = [];
  final Map<String, Map<String, dynamic>> _rowsById = {};

  AppUser? _user;
  sb.RealtimeChannel? _channel;
  Future<void>? _refreshing;
  Future<void> _saveTail = Future<void>.value();

  int _generation = 0;
  bool _watching = false;
  bool _refreshAgain = false;
  bool _disposed = false;

  SharedReportsStatus status = SharedReportsStatus.inactive;
  Object? lastError;
  Object? cacheError;
  bool showingCache = false;

  List<Report> get reports => List.unmodifiable(_reports);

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

    _saveCache(_rowsById.values.toList(), user.id!, _generation);

    notifyListeners();
  }

  void initialize() {
    if (_watching) return;

    _watching = true;
    AuthService.account.addListener(_accountChanged);
    _accountChanged();
  }

  void _accountChanged() {
    unawaited(openFor(AuthService.current));
  }

  bool _current(int generation, String userId) {
    return !_disposed &&
        generation == _generation &&
        _user?.id == userId &&
        AuthService.current?.id == userId;
  }

  Future<void> openFor(AppUser? user) async {
    final generation = ++_generation;
    final oldChannel = _channel;

    _channel = null;
    _user = user?.id == null ? null : user;
    _refreshing = null;
    _refreshAgain = false;
    _reports.clear();
    _rowsById.clear();

    lastError = null;
    cacheError = null;
    showingCache = false;

    status = _user == null
        ? SharedReportsStatus.inactive
        : SharedReportsStatus.loading;

    notifyListeners();

    if (oldChannel != null) {
      try {
        await BackendService.client.removeChannel(oldChannel);
      } catch (error) {
        debugPrint('Report subscription cleanup: $error');
      }
    }

    final userId = user?.id;
    if (userId == null || !_current(generation, userId)) return;

    try {
      final cache = await _readCache(_key(userId));
      if (!_current(generation, userId)) return;

      if (cache != null) {
        if (cache['schemaVersion'] != 1 || cache['userId'] != userId) {
          throw const FormatException('Invalid report cache.');
        }

        final rows = (cache['rows'] as List)
            .map((row) => Map<String, dynamic>.from(row as Map))
            .toList();

        _apply(rows, user!);
        showingCache = true;
        notifyListeners();
      }
    } catch (error) {
      if (!_current(generation, userId)) return;

      cacheError = error;
      debugPrint('Report cache read failed: $error');
    }

    if (!_current(generation, userId)) return;

    if (liveUpdates) {
      try {
        _channel = BackendService.client
            .channel('reports:$userId:$generation')
            .onPostgresChanges(
              event: sb.PostgresChangeEvent.all,
              schema: 'public',
              table: 'reports',
              callback: (_) {
                if (_current(generation, userId)) {
                  unawaited(refresh());
                }
              },
            )
            .subscribe((state, error) {
              if (!_current(generation, userId)) return;

              if (state == sb.RealtimeSubscribeStatus.subscribed) {
                unawaited(refresh());
              } else if (state == sb.RealtimeSubscribeStatus.channelError ||
                  state == sb.RealtimeSubscribeStatus.timedOut) {
                lastError = error ?? StateError('Live updates disconnected.');
                status = SharedReportsStatus.failed;
                notifyListeners();
              }
            });
      } catch (error) {
        debugPrint('Live report subscription failed: $error');
      }
    }

    await refresh();
  }

  Future<void> refresh() async {
    final user = _user;
    final generation = _generation;

    if (user?.id == null || !_current(generation, user!.id!)) {
      return;
    }

    final existing = _refreshing;

    if (existing != null) {
      _refreshAgain = true;
      await existing;
      return;
    }

    final task = _load(user, generation);
    _refreshing = task;

    try {
      await task;
    } finally {
      if (identical(_refreshing, task)) {
        _refreshing = null;
      }
    }
  }

  Future<void> _load(AppUser user, int generation) async {
    do {
      _refreshAgain = false;
      status = SharedReportsStatus.loading;
      notifyListeners();

      try {
        final rows = await _fetchRows();
        if (!_current(generation, user.id!)) return;

        _apply(rows, user);
        showingCache = false;
        lastError = null;
        status = SharedReportsStatus.ready;

        _saveCache(_rowsById.values.toList(), user.id!, generation);
      } catch (error) {
        if (!_current(generation, user.id!)) return;

        lastError = error;
        status = SharedReportsStatus.failed;
        debugPrint('Shared report refresh failed: $error');
      }

      notifyListeners();
    } while (_refreshAgain && _current(generation, user.id!));
  }

  void _apply(List<Map<String, dynamic>> rows, AppUser user) {
    if (user.role != UserRole.management &&
        rows.any(
          (row) =>
              row['reporter_id'] != user.id &&
              !(user.role == UserRole.technician &&
                  user.technicianId != null &&
                  row['assigned_technician_id'] == user.technicianId),
        )) {
      throw const FormatException('Reports belong to another account.');
    }

    final unique = <String, Map<String, dynamic>>{};

    for (final row in rows) {
      final id = row['id'] as String;
      final previous = _rowsById[id];

      final oldVersion = (previous?['version'] as num?)?.toInt() ?? 0;
      final newVersion = (row['version'] as num?)?.toInt() ?? 0;

      unique[id] = oldVersion > newVersion ? previous! : row;
    }

    final reports =
        unique.values.map(ReportSubmissionService.decodeReport).toList()
          ..sort((a, b) => b.createdAt.compareTo(a.createdAt));

    _rowsById
      ..clear()
      ..addAll(unique);

    _reports
      ..clear()
      ..addAll(reports);
  }

  void _saveCache(
    List<Map<String, dynamic>> rows,
    String userId,
    int generation,
  ) {
    final saved = <String, Object?>{
      'schemaVersion': 1,
      'userId': userId,
      'rows': rows,
    };

    _saveTail = _saveTail.then((_) async {
      try {
        await _writeCache(_key(userId), saved);

        if (_current(generation, userId)) {
          cacheError = null;
          notifyListeners();
        }
      } catch (error) {
        if (_current(generation, userId)) {
          cacheError = error;
          debugPrint('Report cache save failed: $error');
          notifyListeners();
        }
      }
    });
  }

  static String _key(String userId) {
    return 'myrepair_shared_reports_v1_$userId';
  }

  static Future<List<Map<String, dynamic>>> _fetchAll() async {
    final rows = <Map<String, dynamic>>[];
    const size = 500;

    for (var offset = 0; ; offset += size) {
      final page = await BackendService.client
          .from('reports')
          .select()
          .order('created_at', ascending: false)
          .order('id')
          .range(offset, offset + size - 1)
          .timeout(const Duration(seconds: 20));

      rows.addAll(page);

      if (page.length < size) return rows;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;

    if (_watching) {
      AuthService.account.removeListener(_accountChanged);
    }

    final channel = _channel;

    if (channel != null) {
      unawaited(
        BackendService.client
            .removeChannel(channel)
            .then<void>(
              (_) {},
              onError: (Object error) {
                debugPrint('Report cleanup: $error');
              },
            ),
      );
    }

    super.dispose();
  }
}
