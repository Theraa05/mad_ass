import 'dart:io';

final generatedFiles = <String, String>{
  'lib/services/contribution_service.dart': r'''
import 'auth_service.dart';
import 'backend_service.dart';

class ContributionAward {
  const ContributionAward(
    this.reportId,
    this.category,
    this.location,
    this.earnedAt,
  );

  final String reportId;
  final String category;
  final String location;
  final DateTime earnedAt;
}

class ContributionSummary {
  ContributionSummary._(
    this.userId,
    this.points,
    List<ContributionAward> awards,
  ) : awards = List.unmodifiable(awards);

  final String userId;
  final int points;
  final List<ContributionAward> awards;

  int get verifiedReports => awards.length;

  static const badges = [
    ('Rookie', 10),
    ('Helper', 30),
    ('Champion', 100),
  ];

  (String, int)? get nextBadge {
    for (final badge in badges) {
      if (points < badge.$2) return badge;
    }
    return null;
  }

  factory ContributionSummary.fromJson(
    Map<String, dynamic> row,
    String expectedId,
  ) {
    final points = row['points'];
    final count = row['verified_reports'];
    final raw = row['awards'];

    if (row['user_id'] != expectedId ||
        points is! int ||
        points < 0 ||
        count is! int ||
        count < 0 ||
        raw is! List ||
        raw.length != count ||
        points != count * 10) {
      throw const FormatException(
        'The contribution totals do not match this account.',
      );
    }

    final ids = <String>{};
    final awards = <ContributionAward>[];

    for (final value in raw) {
      final award = Map<String, dynamic>.from(value as Map);
      final id = award['report_id'];

      if (id is! String ||
          id.isEmpty ||
          !ids.add(id) ||
          award['reporter_id'] != expectedId ||
          award['points'] != 10 ||
          award['work_order_id'] is! String ||
          award['category'] is! String ||
          award['location'] is! String) {
        throw const FormatException(
          'Invalid contribution history.',
        );
      }

      awards.add(
        ContributionAward(
          id,
          award['category'] as String,
          award['location'] as String,
          DateTime.parse(
            award['earned_at'] as String,
          ).toUtc(),
        ),
      );
    }

    return ContributionSummary._(
      expectedId,
      points,
      awards,
    );
  }
}

class ContributionService {
  static void _check(String id) {
    if (AuthService.current?.id != id ||
        AuthService.current?.role != UserRole.reporter ||
        BackendService.client.auth.currentUser?.id != id) {
      throw StateError(
        'Sign in as the reporter to view contributions.',
      );
    }
  }

  static Future<ContributionSummary> load(String id) async {
    _check(id);

    final raw = await BackendService.client
        .rpc('my_report_contributions')
        .timeout(const Duration(seconds: 25));

    _check(id);

    return ContributionSummary.fromJson(
      Map<String, dynamic>.from(raw as Map),
      id,
    );
  }
}
''',
  'lib/services/contribution_store.dart': r'''
import 'dart:async';

import 'package:flutter/foundation.dart';

import 'auth_service.dart';
import 'contribution_service.dart';
import 'report_store.dart';

class ContributionStore extends ChangeNotifier {
  ContributionStore({
    Future<ContributionSummary> Function(String)? fetch,
  }) : _fetch = fetch ?? ContributionService.load;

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

    _timer = Timer(
      const Duration(milliseconds: 150),
      () {
        unawaited(refresh());
      },
    );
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
''',
  'lib/widgets/contribution_points.dart': r'''
import 'package:flutter/material.dart';

import '../routes.dart';
import '../services/contribution_store.dart';
import 'common.dart';

class ContributionPointsLabel extends StatefulWidget {
  const ContributionPointsLabel({super.key});

  @override
  State<ContributionPointsLabel> createState() =>
      _ContributionPointsLabelState();
}

class _ContributionPointsLabelState
    extends State<ContributionPointsLabel> {
  final _store = ContributionStore.instance;

  @override
  void initState() {
    super.initState();
    _store.initialize();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _store,
      builder: (context, _) {
        return Text(
          _store.summary == null
              ? '— pts'
              : '${_store.summary!.points} pts',
          style: const TextStyle(
            color: Colors.white,
            fontWeight: FontWeight.w700,
            fontSize: 12,
          ),
        );
      },
    );
  }
}

class ContributionMenuRow extends StatefulWidget {
  const ContributionMenuRow({super.key});

  @override
  State<ContributionMenuRow> createState() =>
      _ContributionMenuRowState();
}

class _ContributionMenuRowState
    extends State<ContributionMenuRow> {
  final _store = ContributionStore.instance;

  @override
  void initState() {
    super.initState();
    _store.initialize();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _store,
      builder: (context, _) {
        return MenuRow(
          Icons.star_outline_rounded,
          'My Contributions',
          subtitle: _store.summary == null
              ? 'View points and badges'
              : '${_store.summary!.points} points',
          onTap: () {
            Navigator.pushNamed(
              context,
              AppRoutes.contributions,
            );
          },
        );
      },
    );
  }
}
''',
  'lib/screens/contributions_screen.dart': r'''
import 'package:flutter/material.dart';

import '../services/auth_service.dart';
import '../services/contribution_service.dart';
import '../services/contribution_store.dart';

class ContributionsScreen extends StatefulWidget {
  const ContributionsScreen({super.key});

  @override
  State<ContributionsScreen> createState() =>
      _ContributionsScreenState();
}

class _ContributionsScreenState
    extends State<ContributionsScreen> {
  final _store = ContributionStore.instance;

  @override
  void initState() {
    super.initState();
    _store.initialize();
  }

  Widget _card(Widget child) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: child,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('My Contributions'),
        actions: [
          ListenableBuilder(
            listenable: _store,
            builder: (context, _) {
              return IconButton(
                tooltip: 'Refresh contributions',
                onPressed:
                    _store.loading ? null : _store.refresh,
                icon: const Icon(Icons.refresh_rounded),
              );
            },
          ),
        ],
      ),
      body: ListenableBuilder(
        listenable: _store,
        builder: (context, _) {
          if (AuthService.current?.role != UserRole.reporter) {
            return const Center(
              child: Text('Reporter access is required.'),
            );
          }

          final data = _store.summary;

          if (data == null && _store.loading) {
            return const Center(
              child: CircularProgressIndicator(),
            );
          }

          return Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 850),
              child: RefreshIndicator(
                onRefresh: _store.refresh,
                child: ListView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: const EdgeInsets.all(16),
                  children: [
                    if (_store.error != null)
                      _card(
                        Column(
                          crossAxisAlignment:
                              CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'Could not refresh contributions. '
                              'Please try again.',
                            ),
                            TextButton(
                              onPressed: _store.loading
                                  ? null
                                  : _store.refresh,
                              child: const Text('Retry'),
                            ),
                          ],
                        ),
                      ),

                    if (data != null) ...[
                      if (_store.loading)
                        const LinearProgressIndicator(),

                      _card(
                        Column(
                          children: [
                            const Icon(
                              Icons.star_rounded,
                              size: 44,
                              color: Colors.amber,
                            ),
                            Text(
                              '${data.points}',
                              style: Theme.of(context)
                                  .textTheme.displayMedium,
                            ),
                            Text(
                              'points · ${data.verifiedReports} '
                              'verified '
                              '${data.verifiedReports == 1 ? 'report' : 'reports'}',
                            ),
                            const SizedBox(height: 8),
                            const Text(
                              'Earn 10 points once for each report '
                              'approved by the coordinator.',
                            ),
                          ],
                        ),
                      ),

                      const SizedBox(height: 16),

                      const Text(
                        'Badges',
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 18,
                        ),
                      ),

                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final badge
                              in ContributionSummary.badges)
                            Chip(
                              avatar: Icon(
                                data.points >= badge.$2
                                    ? Icons.verified_rounded
                                    : Icons.lock_outline_rounded,
                              ),
                              label: Text(
                                '${badge.$1} · ${badge.$2} pts',
                              ),
                            ),
                        ],
                      ),

                      _card(
                        data.nextBadge == null
                            ? const Text('All badges earned!')
                            : Column(
                                crossAxisAlignment:
                                    CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'Next badge: '
                                    '${data.nextBadge!.$1}',
                                  ),
                                  Text(
                                    '${data.points} / '
                                    '${data.nextBadge!.$2} points',
                                  ),
                                  const SizedBox(height: 8),
                                  LinearProgressIndicator(
                                    value: (
                                      data.points /
                                      data.nextBadge!.$2
                                    ).clamp(0.0, 1.0).toDouble(),
                                  ),
                                ],
                              ),
                      ),

                      const SizedBox(height: 16),

                      const Text(
                        'Contribution history',
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 18,
                        ),
                      ),

                      if (data.awards.isEmpty)
                        _card(
                          const Text(
                            'No verified contributions yet. '
                            'Points appear after a coordinator '
                            'approves a repair for your report.',
                          ),
                        ),

                      for (final award in data.awards)
                        _card(
                          ListTile(
                            contentPadding: EdgeInsets.zero,
                            leading: const Icon(
                              Icons.verified_rounded,
                            ),
                            title: Text(award.reportId),
                            subtitle: Text(
                              '${award.category}\n'
                              '${award.location}\n'
                              '${MaterialLocalizations.of(context).formatMediumDate(award.earnedAt.toUtc().add(const Duration(hours: 8)))}',
                            ),
                            trailing: const Text(
                              '+10 pts',
                              style: TextStyle(
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}
''',
};

const marker = '// MYREPAIR_CONTRIBUTIONS_V1';

String once(
    String source,
    RegExp pattern,
    String replacement,
    ) {
  final matches = pattern.allMatches(source).toList();

  if (matches.length == 1) {
    return source.replaceRange(
      matches.single.start,
      matches.single.end,
      replacement,
    );
  }

  if (replacement == 'const ContributionMenuRow()') {
    final candidates = <List<int>>[];

    for (final call
    in RegExp(r'\bMenuRow\s*\(').allMatches(source)) {
      final opening = source.indexOf('(', call.start);
      final commas = <int>[];

      var depth = 0;
      var blockComment = 0;
      var end = -1;
      var lineComment = false;
      String? quote;

      for (var i = opening; i < source.length; i++) {
        final c = source[i];
        final next =
        i + 1 < source.length ? source[i + 1] : '';

        if (lineComment) {
          if (c == '\n' || c == '\r') {
            lineComment = false;
          }
          continue;
        }

        if (blockComment > 0) {
          if (c == '/' && next == '*') {
            blockComment++;
            i++;
          } else if (c == '*' && next == '/') {
            blockComment--;
            i++;
          }
          continue;
        }

        if (quote != null) {
          if (c == '\\') {
            i++;
            continue;
          }
          if (c == quote) quote = null;
          continue;
        }

        if (c == '/' && next == '/') {
          lineComment = true;
          i++;
          continue;
        }

        if (c == '/' && next == '*') {
          blockComment = 1;
          i++;
          continue;
        }

        if (c == "'" || c == '"') {
          quote = c;
          continue;
        }

        if (c == '(') depth++;

        if (c == ',' && depth == 1) {
          commas.add(i);
        }

        if (c == ')') {
          depth--;

          if (depth == 0) {
            end = i + 1;
            break;
          }
        }
      }

      if (end < 0) {
        throw StateError(
          'Cannot read a complete MenuRow. '
              'No project files changed.',
        );
      }

      if (commas.isEmpty) continue;

      final labelEnd =
      commas.length > 1 ? commas[1] : end - 1;

      final label = source.substring(
        commas.first + 1,
        labelEnd,
      );

      final isContributions = RegExp(
        r'''^\s*(['"])My\s+Contributions\1\s*$''',
        caseSensitive: false,
      ).hasMatch(label);

      if (!isContributions) continue;

      var start = call.start;

      final constant = RegExp(r'\bconst\s*$').firstMatch(
        source.substring(0, start),
      );

      if (constant != null) {
        start = constant.start;
      }

      candidates.add([start, end]);
    }

    if (candidates.length == 1) {
      return source.replaceRange(
        candidates.single[0],
        candidates.single[1],
        replacement,
      );
    }
  }

  throw StateError(
    'Cannot identify one points widget: ${pattern.pattern}. '
        'No project files changed.',
  );
}

void main() {
  const homePath = 'lib/screens/home_screen.dart';

  if (!File(homePath).existsSync()) {
    throw StateError(
      'Missing $homePath. '
          'Run this command from your Flutter project folder.',
    );
  }

  final writes = <String, String>{};
  var home = File(homePath).readAsStringSync();

  if (!home.contains(marker)) {
    home = once(
      home,
      RegExp(
        r"Text\(\s*'2 pts'\s*,\s*style:\s*(?:const\s+)?TextStyle\([^()]*\)\s*,?\s*\)",
      ),
      'ContributionPointsLabel()',
    );

    home = once(
      home,
      RegExp(
        r"MenuRow\(\s*Icons\.star_outline_rounded\s*,\s*'My Contributions'\s*,\s*"
        r"subtitle:\s*'2 points'\s*,\s*onTap:\s*\(\)\s*=>\s*"
        r"Navigator\.pushNamed\(\s*context\s*,\s*AppRoutes\.contributions\s*,?\s*\)\s*,?\s*\)",
      ),
      'const ContributionMenuRow()',
    );

    home =
    "import '../widgets/contribution_points.dart';\n$home";

    writes[homePath] = '$marker\n$home';
  }

  for (final entry in generatedFiles.entries) {
    if (!File(entry.key).existsSync() ||
        !File(entry.key).readAsStringSync().contains(marker)) {
      writes[entry.key] = '$marker\n${entry.value}';
    }
  }

  if (writes.isEmpty) {
    stdout.writeln(
      'Contribution points are already connected.',
    );
    return;
  }

  final staging = Directory.systemTemp.createTempSync(
    'myrepair-points-check-',
  );

  try {
    final staged = <String>[];

    for (final entry in writes.entries) {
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
        'The updated Dart code could not be parsed. '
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
    'myrepair-points-backup-',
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
    'Contribution points connected. Backup: ${backup.path}',
  );
}