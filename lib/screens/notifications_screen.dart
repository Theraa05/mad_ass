import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';

import '../models/report.dart';
import '../services/auth_service.dart';
import '../services/local_database.dart';
import '../services/report_store.dart';
import '../services/shared_reports.dart';
import '../services/shared_work_orders.dart';
import 'reporter_report_details.dart';

class _Notice {
  const _Notice(
    this.reportId,
    this.title,
    this.detail,
    this.at,
  );

  final String reportId;
  final String title;
  final String detail;
  final DateTime? at;

  String get id => jsonEncode([
    reportId,
    title,
    detail,
    at?.toUtc().toIso8601String(),
  ]);
}

List<_Notice> _notices(
  ReportStore store,
  String email,
) {
  final items = <String, _Notice>{};

  for (final report in store.forReporter(email)) {
    final events = [
      ...store.timelineForReport(report.id),
    ];

    if (report.reviewedAt != null) {
      events.add(
        ReportTimelineEvent(
          title: 'Coordinator reviewed your report',
          detail: 'Priority: '
              '${report.coordinatorPriority?.label ?? 'Under review'}',
          at: report.reviewedAt,
        ),
      );
    }

    for (final feedback in report.repairFeedback) {
      if (feedback.reviewedAt != null) {
        events.add(
          ReportTimelineEvent(
            title: 'Coordinator reviewed your feedback',
            detail: feedback.comment,
            at: feedback.reviewedAt,
          ),
        );
      }
    }

    for (final event in events) {
      final item = _Notice(
        report.id,
        event.title,
        event.detail,
        event.at,
      );

      items[item.id] = item;
    }
  }

  final result = items.values.toList();

  result.sort((a, b) {
    final date = (b.at ?? DateTime(1970))
        .compareTo(a.at ?? DateTime(1970));

    return date == 0
        ? a.id.compareTo(b.id)
        : date;
  });

  return result.take(200).toList();
}

class NotificationsScreen extends StatefulWidget {
  const NotificationsScreen({super.key});

  @override
  State<NotificationsScreen> createState() =>
      _NotificationsScreenState();
}

class _NotificationsScreenState
    extends State<NotificationsScreen> {
  final _store = ReportStore.instance;
  final _owner = AuthService.current?.id;

  Set<String> _read = {};

  bool _loaded = false;
  bool _saving = false;
  bool _opening = false;
  bool _unreadOnly = false;

  String? _error;

  bool get _owns =>
      _owner != null &&
      AuthService.current?.id == _owner &&
      AuthService.current?.role == UserRole.reporter;

  String get _key =>
      'myrepair.notifications.read.v1.$_owner';

  @override
  void initState() {
    super.initState();

    unawaited(_loadRead());
    unawaited(_store.refreshSharedData());
  }

  Future<void> _loadRead() async {
    if (!_owns) {
      return;
    }

    try {
      final row = await LocalDatabase.instance.readRecord(
        _key,
      );

      final ids = row?['ids'];

      if (!mounted || !_owns) {
        return;
      }

      setState(() {
        _read = ids is List
            ? ids.whereType<String>().toSet()
            : <String>{};

        _loaded = true;
        _error = null;
      });
    } catch (_) {
      if (mounted && _owns) {
        setState(() {
          _error =
              'Could not load read status from this device. '
              'Tap Retry.';
        });
      }
    }
  }

  Future<void> _markRead(
    Iterable<String> ids,
  ) async {
    if (!_owns || !_loaded || _saving) {
      return;
    }

    final allowed = _notices(
      _store,
      AuthService.current!.email,
    ).map((event) => event.id).toSet();

    final next = {
      ..._read,
      ...ids,
    }.intersection(allowed);

    setState(() => _saving = true);

    try {
      await LocalDatabase.instance.writeRecord(
        _key,
        {'ids': next.toList()},
      );

      if (mounted && _owns) {
        setState(() {
          _read = next;
          _error = null;
        });
      }
    } catch (_) {
      if (mounted && _owns) {
        setState(() {
          _error =
              'Could not save read status on this device.';
        });
      }
    } finally {
      if (mounted) {
        setState(() => _saving = false);
      }
    }
  }

  Future<void> _open(_Notice item) async {
    if (_opening || !_owns) {
      return;
    }

    setState(() => _opening = true);

    try {
      await _markRead([item.id]);

      if (!mounted || !_owns) {
        return;
      }

      await Navigator.of(context).push<void>(
        MaterialPageRoute<void>(
          builder: (_) => ReporterReportDetailsScreen(
            reportId: item.reportId,
          ),
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _opening = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        _store,
        AuthService.account,
      ]),
      builder: (context, _) {
        if (!_owns) {
          return Scaffold(
            appBar: AppBar(
              title: const Text('Notifications'),
            ),
            body: const Center(
              child: Text(
                'Sign in with your reporter account.',
              ),
            ),
          );
        }

        final notices = _notices(
          _store,
          AuthService.current!.email,
        );

        final unread = notices
            .where((notice) => !_read.contains(notice.id))
            .length;

        final shown = _unreadOnly
            ? notices
                .where(
                  (notice) => !_read.contains(notice.id),
                )
                .toList()
            : notices;

        final loading =
            _store.sharedReports.status ==
                SharedReportsStatus.loading ||
            _store.sharedWorkOrders.status ==
                SharedWorkOrdersStatus.loading;

        final stale =
            _store.sharedReports.lastError != null ||
            _store.sharedWorkOrders.lastError != null ||
            _store.sharedReports.showingCache ||
            _store.sharedWorkOrders.showingCache;

        return Scaffold(
          appBar: AppBar(
            title: const Text('Notifications'),
            actions: [
              IconButton(
                tooltip: 'Refresh updates',
                onPressed: loading
                    ? null
                    : _store.refreshSharedData,
                icon: const Icon(Icons.refresh),
              ),
            ],
          ),
          body: Column(
            children: [
              if (loading)
                const LinearProgressIndicator(),
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 8,
                ),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  crossAxisAlignment:
                      WrapCrossAlignment.center,
                  children: [
                    ChoiceChip(
                      label: const Text('All'),
                      selected: !_unreadOnly,
                      onSelected: (_) {
                        setState(() {
                          _unreadOnly = false;
                        });
                      },
                    ),
                    ChoiceChip(
                      label: Text('Unread ($unread)'),
                      selected: _unreadOnly,
                      onSelected: (_) {
                        setState(() {
                          _unreadOnly = true;
                        });
                      },
                    ),
                    TextButton(
                      onPressed:
                          !_loaded ||
                              _saving ||
                              unread == 0
                          ? null
                          : () => _markRead(
                              notices.map(
                                (notice) => notice.id,
                              ),
                            ),
                      child: Text(
                        _saving ? 'Saving…' : 'Read all',
                      ),
                    ),
                  ],
                ),
              ),
              if (stale)
                const Padding(
                  padding: EdgeInsets.all(12),
                  child: Text(
                    'Showing available updates. '
                    'Refresh when your connection returns.',
                  ),
                ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(_error!),
                      ),
                      TextButton(
                        onPressed:
                            _saving ? null : _loadRead,
                        child: const Text('Retry'),
                      ),
                    ],
                  ),
                ),
              Expanded(
                child: shown.isEmpty
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Text(
                            loading
                                ? 'Loading your updates…'
                                : _unreadOnly
                                    ? 'You have read all available updates.'
                                    : 'No updates yet. Notifications appear '
                                        'as your reports progress.',
                          ),
                        ),
                      )
                    : ListView.separated(
                        padding: const EdgeInsets.all(16),
                        itemCount: shown.length,
                        separatorBuilder: (_, index) {
                          return const SizedBox(
                            height: 8,
                          );
                        },
                        itemBuilder: (context, index) {
                          final item = shown[index];
                          final isUnread =
                              !_read.contains(item.id);

                          final time = item.at?.toLocal();

                          final date = time == null
                              ? 'Time not recorded'
                              : '${MaterialLocalizations.of(context).formatShortDate(time)} '
                                  '${TimeOfDay.fromDateTime(time).format(context)}';

                          return Card(
                            child: ListTile(
                              isThreeLine: true,
                              leading: Icon(
                                isUnread
                                    ? Icons.notifications_active_outlined
                                    : Icons.notifications_none_outlined,
                                color: isUnread
                                    ? Theme.of(context)
                                        .colorScheme.primary
                                    : Colors.grey,
                              ),
                              title: Text(
                                '${item.reportId} · ${item.title}',
                                maxLines: 1,
                                overflow:
                                    TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontWeight: isUnread
                                      ? FontWeight.bold
                                      : FontWeight.normal,
                                ),
                              ),
                              subtitle: Text(
                                '${item.detail}\n$date',
                                maxLines: 2,
                                overflow:
                                    TextOverflow.ellipsis,
                              ),
                              trailing: const Icon(
                                Icons.chevron_right,
                              ),
                              onTap:
                                  _opening || _saving
                                  ? null
                                  : () => _open(item),
                            ),
                          );
                        },
                      ),
              ),
              const Padding(
                padding: EdgeInsets.all(12),
                child: Text(
                  'Latest 200 report updates. '
                  'Read status is saved on this device.',
                  style: TextStyle(fontSize: 11),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
