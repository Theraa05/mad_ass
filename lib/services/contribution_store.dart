// MYREPAIR_CONTRIBUTIONS_V1
import 'dart:async';

import 'package:flutter/foundation.dart';

import 'auth_service.dart';
import 'contribution_service.dart';
import 'report_store.dart';

class ContributionStore extends ChangeNotifier {
  ContributionStore({Future<ContributionSummary> Function(String)? fetch})
    : _fetch = fetch ?? ContributionService.load;

  static final instance = ContributionStore();

  final Future<ContributionSummary> Function(String) _fetch;

  ContributionSummary? summary;
  Object? error;
  bool loading = false;

  bool _initialized = false;
  bool _disposed = false;
  bool _again = false;

  int _generation = 0;
  String? _id;
  String _reportsKey = '';
  Timer? _timer;

  void initialize() {
    if (_initialized) return;

    _initialized = true;

    AuthService.account.addListener(_accountChanged);
    ReportStore.instance.addListener(_reportsChanged);

    _accountChanged();
  }

  void _accountChanged() {
    _generation++;
    _timer?.cancel();

    _again = false;
    loading = false;

    _id = AuthService.current?.role == UserRole.reporter
        ? AuthService.current?.id
        : null;

    summary = null;
    error = null;
    _reportsKey = '';

    notifyListeners();

    if (_id != null) {
      unawaited(refresh());
    }
  }

  void _reportsChanged() {
    if (_id == null || AuthService.current?.id != _id) {
      return;
    }

    final key = ReportStore.instance.all
        .map((report) => '${report.id}:${report.status.name}')
        .join('|');

    if (key == _reportsKey) return;

    _reportsKey = key;
    _timer?.cancel();

    _timer = Timer(const Duration(milliseconds: 150), () {
      unawaited(refresh());
    });
  }

  bool _current(int generation, String id) {
    return !_disposed &&
        generation == _generation &&
        _id == id &&
        AuthService.current?.id == id &&
        AuthService.current?.role == UserRole.reporter;
  }

  Future<void> refresh() async {
    final id = _id;
    final generation = _generation;

    if (id == null || !_current(generation, id)) return;

    if (loading) {
      _again = true;
      return;
    }

    do {
      _again = false;
      loading = true;
      error = null;

      notifyListeners();

      try {
        final result = await _fetch(id);

        if (!_current(generation, id)) return;

        if (result.userId != id) {
          throw const FormatException(
            'Contributions belong to another account.',
          );
        }

        summary = result;
      } catch (exception) {
        if (!_current(generation, id)) return;
        error = exception;
      }

      if (!_current(generation, id)) return;

      loading = false;
      notifyListeners();
    } while (_again && _current(generation, id));
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    _timer?.cancel();

    if (_initialized) {
      AuthService.account.removeListener(_accountChanged);
      ReportStore.instance.removeListener(_reportsChanged);
    }

    super.dispose();
  }
}
