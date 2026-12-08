import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as sb;

import '../models/report.dart';
import '../models/work_order.dart';
import '../services/auth_service.dart';
import '../services/report_store.dart';
import '../services/work_order_service.dart';
import '../widgets/common.dart';

DateTime _campusTime(DateTime value) {
  return value.toUtc().add(const Duration(hours: 8));
}

DateTime _campusDay() {
  final now = _campusTime(DateTime.now());
  return DateTime(now.year, now.month, now.day);
}

String _blockLabel(BuildContext context, RepairBlock block) {
  final start = _campusTime(block.start);
  final end = _campusTime(block.end);
  final formats = MaterialLocalizations.of(context);

  String time(DateTime value) {
    return formats.formatTimeOfDay(
      TimeOfDay.fromDateTime(value),
      alwaysUse24HourFormat: true,
    );
  }

  return '${formatDate(start)} · ${time(start)}–${time(end)}';
}

class SharedAssignmentScreen extends StatefulWidget {
  const SharedAssignmentScreen({super.key, required this.reportId});

  final String reportId;

  @override
  State<SharedAssignmentScreen> createState() {
    return _SharedAssignmentScreenState();
  }
}

class _SharedAssignmentScreenState extends State<SharedAssignmentScreen> {
  final _store = ReportStore.instance;
  final _selected = <String>{};

  late final String? _userId;

  String? _technicianId;
  DateTime _date = _campusDay();
  SharedAssignmentPlan? _plan;

  bool _busy = false;
  bool _uncertain = false;
  String? _message;

  @override
  void initState() {
    super.initState();
    _userId = AuthService.current?.id;
    _selected.add(widget.reportId);
  }

  Future<void> _chooseDate() async {
    final today = _campusDay();

    final next = await showDatePicker(
      context: context,
      initialDate: _date.isBefore(today) ? today : _date,
      firstDate: today,
      lastDate: today.add(const Duration(days: 30)),
    );

    if (next != null && mounted) {
      setState(() => _date = next);
    }
  }

  String _error(Object error) {
    return switch (error) {
      sb.PostgrestException e => e.message,
      StateError e => e.message.toString(),
      ArgumentError e => e.message.toString(),
      _ => 'The connection was interrupted. Check your connection and retry.',
    };
  }

  Future<void> _preview() async {
    if (_busy || _uncertain) return;

    if (_technicianId == null) {
      setState(() {
        _message = 'Select a technician first.';
      });
      return;
    }

    setState(() {
      _busy = true;
      _message = null;
    });

    try {
      final plan = await _store.previewSharedAssignments(
        technicianId: _technicianId!,
        reportIds: Set.of(_selected),
        fromDate: _date,
      );

      if (mounted) {
        setState(() => _plan = plan);
      }
    } catch (error) {
      if (mounted) {
        setState(() => _message = _error(error));
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _confirm() async {
    final plan = _plan;

    if (_busy || plan == null) return;

    setState(() {
      _busy = true;
      _uncertain = true;
      _message = null;
    });

    try {
      final orders = await _store.confirmSharedAssignments(plan);

      if (!mounted) return;

      setState(() {
        _uncertain = false;
        _busy = false;
      });

      await showDialog<void>(
        context: context,
        builder: (dialogContext) {
          return AlertDialog(
            title: const Text('Assignment confirmed'),
            content: Text(
              orders
                  .map((order) => '${order.id} · ${order.reportId} assigned')
                  .join('\n'),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('OK'),
              ),
            ],
          );
        },
      );

      if (mounted) {
        Navigator.pop(context, true);
      }
    } catch (error) {
      if (!mounted) return;

      final rejected =
          error is sb.PostgrestException &&
          {'PT409', '22023', '42501', 'PT404'}.contains(error.code);

      setState(() {
        _uncertain = !rejected;
        _message = rejected
            ? _error(error)
            : 'The confirmation result could not be checked. '
                  'Tap Retry confirmation to retrieve it.';
      });

      if (rejected) {
        await _store.refreshSharedData();
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Widget _orderCard(BuildContext context, WorkOrder order) {
    final technician = _store.technicianById(order.technicianId);

    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(order.id, style: Theme.of(context).textTheme.titleLarge),
          Text('Report: ${order.reportId}'),
          Text(
            'Technician: '
            '${technician?.name ?? order.technicianId}',
          ),
          Text(
            'Priority: ${order.priority.label} · '
            '${order.estimatedMinutes} minutes',
          ),
          for (final block in order.blocks) Text(_blockLabel(context, block)),
        ],
      ),
    );
  }

  List<Widget> _form(Report report) {
    final technicians =
        campusTechnicians
            .where((technician) => technician.supports(report.category))
            .toList()
          ..sort((a, b) {
            final workload = _store
                .openJobs(a.id)
                .compareTo(_store.openJobs(b.id));

            return workload == 0 ? a.name.compareTo(b.name) : workload;
          });

    final selected = _store.technicianById(_technicianId ?? '');

    final ready = selected == null
        ? <Report>[]
        : _store.readyForTechnician(selected);

    return [
      const SectionTitle('Select Technician'),
      if (technicians.isEmpty)
        const Text('No matching technician is available.'),
      for (final technician in technicians)
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: AppCard(
            onTap: () {
              setState(() {
                _technicianId = technician.id;

                final eligible = _store
                    .readyForTechnician(technician)
                    .map((item) => item.id)
                    .toSet();

                _selected.removeWhere((id) => !eligible.contains(id));

                _selected.add(report.id);
              });
            },
            child: Row(
              children: [
                Icon(
                  _technicianId == technician.id
                      ? Icons.radio_button_checked
                      : Icons.radio_button_unchecked,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        technician.name,
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                      Text(
                        '${technician.specialties.join(', ')} · '
                        '${_store.openJobs(technician.id)} open jobs',
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      const SectionTitle('Schedule from'),
      OutlinedButton.icon(
        onPressed: _chooseDate,
        icon: const Icon(Icons.calendar_today_outlined),
        label: Text(formatDate(_date)),
      ),
      const Text(
        'Malaysia time · Weekdays 09:00–17:00. '
        'Lunch 13:00–14:00.',
      ),
      if (selected != null) ...[
        const SectionTitle('Requests to schedule'),
        const Text(
          'Select up to 20 reviewed requests. '
          'The current request is included.',
        ),
        for (final item in ready)
          CheckboxListTile(
            value: _selected.contains(item.id),
            title: Text('${item.id} · ${item.category}'),
            subtitle: Text(
              '${item.coordinatorPriority!.label} · '
              '${item.estimatedMinutes} minutes',
            ),
            onChanged:
                item.id == report.id ||
                    (!_selected.contains(item.id) && _selected.length >= 20)
                ? null
                : (value) {
                    setState(() {
                      if (value == true) {
                        _selected.add(item.id);
                      } else {
                        _selected.remove(item.id);
                      }
                    });
                  },
          ),
      ],
      const SizedBox(height: 20),
      FilledButton.icon(
        onPressed: _preview,
        icon: const Icon(Icons.schedule),
        label: const Text('Preview Schedule'),
      ),
    ];
  }

  List<Widget> _previewWidgets(
    BuildContext context,
    SharedAssignmentPlan preview,
  ) {
    final technician = _store.technicianById(preview.plan.technicianId);

    return [
      const SectionTitle('Proposed timetable'),
      Text(
        'Technician: '
        '${technician?.name ?? preview.plan.technicianId}',
      ),
      const Text(
        'Malaysia time · High → Medium → Low. '
        'Equal priority uses FIFO.',
      ),
      const SizedBox(height: 12),
      for (final assignment in preview.plan.assignments)
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: AppCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${assignment.reportId} · '
                  '${assignment.priority.label}',
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                Text(_store.byId(assignment.reportId)?.location ?? ''),
                Text('${assignment.estimatedMinutes} working minutes'),
                for (final block in assignment.blocks)
                  Text(_blockLabel(context, block)),
              ],
            ),
          ),
        ),
      OutlinedButton.icon(
        onPressed: _uncertain
            ? null
            : () {
                setState(() {
                  _plan = null;
                  _message = null;
                });
              },
        icon: const Icon(Icons.edit_outlined),
        label: const Text('Edit choices / refresh preview'),
      ),
      const SizedBox(height: 12),
      FilledButton.icon(
        onPressed: _confirm,
        icon: const Icon(Icons.check_circle_outline),
        label: Text(
          _uncertain ? 'Retry confirmation' : 'Confirm Schedule & Assign',
        ),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_busy,
      child: Scaffold(
        appBar: AppBar(
          title: Text(_plan == null ? 'Assign Technician' : 'Repair Schedule'),
        ),
        body: ListenableBuilder(
          listenable: _store,
          builder: (context, _) {
            final user = AuthService.current;

            if (user?.id != _userId || user?.role != UserRole.management) {
              return const Center(
                child: Text('Coordinator access is required.'),
              );
            }

            final report = _store.byId(widget.reportId);

            if (report == null) {
              return const Center(
                child: Text('Report not found. Refresh the report list.'),
              );
            }

            final existingId = report.workOrderId;
            final existing = _store.workOrderById(existingId ?? '');

            final plan = _plan;

            return Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 850),
                child: AbsorbPointer(
                  absorbing: _busy,
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
                    children: [
                      AppCard(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              report.id,
                              style: Theme.of(context).textTheme.titleLarge,
                            ),
                            Text(
                              '${report.category} · '
                              '${report.location}',
                            ),
                            Text(
                              '${report.coordinatorPriority?.label ?? 'Priority not set'} · '
                              '${report.estimatedMinutes ?? 0} minutes',
                            ),
                          ],
                        ),
                      ),
                      if (_message != null)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 16),
                          child: Text(
                            _message!,
                            style: TextStyle(
                              color: Theme.of(context).colorScheme.error,
                            ),
                          ),
                        ),
                      if (_busy)
                        const Padding(
                          padding: EdgeInsets.all(16),
                          child: Center(child: CircularProgressIndicator()),
                        ),
                      if (plan != null)
                        ..._previewWidgets(context, plan)
                      else if (existing != null) ...[
                        const SectionTitle('Assigned work order'),
                        _orderCard(context, existing),
                      ] else if (existingId != null) ...[
                        const Text(
                          'The assigned work order has not loaded yet.',
                        ),
                        TextButton.icon(
                          onPressed: _store.refreshSharedData,
                          icon: const Icon(Icons.refresh),
                          label: const Text('Reload work order'),
                        ),
                      ] else if (report.status != ReportStatus.underReview ||
                          report.reviewedAt == null) ...[
                        const SizedBox(height: 16),
                        const Text(
                          'Save the review and finish clarification '
                          'before assigning.',
                        ),
                      ] else
                        ..._form(report),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
