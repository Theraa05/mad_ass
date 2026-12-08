// MYREPAIR_PREVENTIVE_V1
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/work_order.dart';
import '../services/auth_service.dart';
import '../services/report_store.dart';
import '../services/reschedule_service.dart';

class AdjustScheduleScreen extends StatefulWidget {
  const AdjustScheduleScreen({super.key, required this.workOrderId});

  final String workOrderId;

  @override
  State<AdjustScheduleScreen> createState() => _AdjustScheduleScreenState();
}

class _AdjustScheduleScreenState extends State<AdjustScheduleScreen> {
  final _store = ReportStore.instance;
  final _reason = TextEditingController();

  late DateTime _date;

  int _minute = 540;
  bool _busy = false;
  String? _error;

  SharedReschedulePlan? _plan;
  SharedRescheduleRequest? _pending;

  final _times = [
    for (var m = 540; m < 780; m += 15) m,
    for (var m = 840; m < 1020; m += 15) m,
  ];

  DateTime get _today {
    final now = DateTime.now().toUtc().add(const Duration(hours: 8));

    return DateTime(now.year, now.month, now.day);
  }

  bool get _locked => _busy || _pending != null;

  @override
  void initState() {
    super.initState();

    _date = _today.add(const Duration(days: 1));

    while (_date.weekday > 5) {
      _date = _date.add(const Duration(days: 1));
    }
  }

  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  String _dateLabel(DateTime date) {
    return MaterialLocalizations.of(context).formatMediumDate(date);
  }

  String _clock(int minute) {
    final hour = (minute ~/ 60).toString().padLeft(2, '0');
    final minutes = (minute % 60).toString().padLeft(2, '0');

    return '$hour:$minutes';
  }

  String _blockLabel(RepairBlock block) {
    final a = block.start.toUtc().add(const Duration(hours: 8));

    final b = block.end.toUtc().add(const Duration(hours: 8));

    return '${_dateLabel(a)} · '
        '${_clock(a.hour * 60 + a.minute)}–'
        '${_clock(b.hour * 60 + b.minute)}';
  }

  Widget _card(String text) {
    return Card(
      child: Padding(padding: const EdgeInsets.all(16), child: Text(text)),
    );
  }

  String _message(Object error) {
    if (error is PostgrestException) return error.message;
    if (error is StateError) return error.message;
    if (error is ArgumentError) return '${error.message}';

    return '$error';
  }

  Future<void> _chooseDate() async {
    final today = _today;
    var initial = _date.isBefore(today) ? today : _date;

    while (initial.weekday > 5) {
      initial = initial.add(const Duration(days: 1));
    }

    final selected = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: today,
      lastDate: today.add(const Duration(days: 365)),
      selectableDayPredicate: (day) => day.weekday <= 5,
    );

    if (selected != null && mounted) {
      setState(() {
        _date = selected;
        _plan = null;
        _error = null;
      });
    }
  }

  Future<void> _preview() async {
    if (_locked) return;

    setState(() {
      _busy = true;
      _plan = null;
      _error = null;
    });

    try {
      final start = DateTime.utc(
        _date.year,
        _date.month,
        _date.day,
        _minute ~/ 60,
        _minute % 60,
      ).subtract(const Duration(hours: 8));

      final plan = await RescheduleService.preview(
        workOrderId: widget.workOrderId,
        start: start,
      );

      if (mounted) {
        setState(() {
          _plan = plan;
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
          _busy = false;
        });
      }
    }
  }

  Future<void> _confirm() async {
    if (_busy || _plan == null) return;

    try {
      _pending ??= SharedRescheduleRequest(_plan!, _reason.text);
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
      final saved = await RescheduleService.confirm(_pending!);

      _store.sharedWorkOrders.acceptRows([saved.orderRow]);
      if (saved.reportRow.isNotEmpty)
        _store.sharedReports.acceptSavedReview(saved.reportRow);

      unawaited(_store.refreshSharedData());

      if (!mounted) return;

      setState(() {
        _pending = null;
        _busy = false;
      });

      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('${saved.order.id} rescheduled.')));

      Navigator.of(context).pop<DateTime>(saved.order.blocks.first.start);
    } on PostgrestException catch (error) {
      final code = error.code ?? '';

      if (mounted) {
        setState(() {
          _error = error.message;

          if (code.startsWith('PT4') ||
              code.startsWith('22') ||
              code == '42501' ||
              code == '23505') {
            _pending = null;
            _plan = null;
          }
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _error =
              'Could not confirm this update. '
              'Tap Retry Save to check the same request.\n'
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
        appBar: AppBar(title: const Text('Adjust Time')),
        body: ListenableBuilder(
          listenable: _store,
          builder: (context, _) {
            if (AuthService.current?.role != UserRole.management) {
              return const Center(
                child: Text('Coordinator access is required.'),
              );
            }

            final order = _store.workOrderById(widget.workOrderId);

            if (order == null) {
              return const Center(
                child: Text(
                  'Work order not found. '
                  'Refresh the schedule and try again.',
                ),
              );
            }

            final editable = order.status == WorkOrderStatus.assigned;

            final plan = _plan;

            return Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 850),
                child: ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    _card(
                      '${order.id}\n'
                      'Technician: '
                      '${_store.technicianById(order.technicianId)?.name ?? order.technicianId}\n'
                      '${order.estimatedMinutes} working minutes\n'
                      'All times shown in Malaysia time.',
                    ),

                    const SizedBox(height: 12),

                    const Text(
                      'Current schedule',
                      style: TextStyle(fontWeight: FontWeight.bold),
                    ),

                    for (final block in order.blocks) _card(_blockLabel(block)),

                    const SizedBox(height: 16),

                    if (editable) ...[
                      OutlinedButton.icon(
                        onPressed: _locked ? null : _chooseDate,
                        icon: const Icon(Icons.calendar_today_outlined),
                        label: Text(_dateLabel(_date)),
                      ),

                      const SizedBox(height: 12),

                      DropdownButtonFormField<int>(
                        initialValue: _minute,
                        decoration: const InputDecoration(
                          labelText: 'New start time',
                        ),
                        items: [
                          for (final time in _times)
                            DropdownMenuItem<int>(
                              value: time,
                              child: Text(_clock(time)),
                            ),
                        ],
                        onChanged: _locked
                            ? null
                            : (value) {
                                if (value == null) return;

                                setState(() {
                                  _minute = value;
                                  _plan = null;
                                  _error = null;
                                });
                              },
                      ),

                      const SizedBox(height: 12),

                      OutlinedButton.icon(
                        onPressed: _locked ? null : _preview,
                        icon: const Icon(Icons.preview_outlined),
                        label: const Text('Preview New Time'),
                      ),

                      const Text(
                        'Weekdays 09:00–13:00 and 14:00–17:00. '
                        'Longer repairs may use several blocks.',
                      ),
                    ] else
                      _card(
                        'This job has started or finished. '
                        'Its schedule is locked.',
                      ),

                    if (plan != null) ...[
                      const SizedBox(height: 16),

                      const Text(
                        'Proposed schedule',
                        style: TextStyle(fontWeight: FontWeight.bold),
                      ),

                      for (final block in plan.blocks)
                        _card(_blockLabel(block)),

                      TextField(
                        controller: _reason,
                        readOnly: _locked,
                        maxLength: 500,
                        minLines: 2,
                        maxLines: 4,
                        decoration: const InputDecoration(
                          labelText: 'Reason for changing time *',
                        ),
                      ),

                      const SizedBox(height: 12),

                      FilledButton.icon(
                        onPressed: _busy ? null : _confirm,
                        icon: const Icon(Icons.check_circle_outline),
                        label: Text(
                          _busy
                              ? 'Saving…'
                              : _pending != null
                              ? 'Retry Save'
                              : 'Confirm New Time',
                        ),
                      ),
                    ],

                    if (_busy)
                      const Padding(
                        padding: EdgeInsets.all(16),
                        child: Center(child: CircularProgressIndicator()),
                      ),

                    if (_error != null)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        child: Text(
                          _error!,
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.error,
                          ),
                        ),
                      ),

                    if (order.scheduleChanges.isNotEmpty) ...[
                      const SizedBox(height: 16),

                      const Text(
                        'Schedule change history',
                        style: TextStyle(fontWeight: FontWeight.bold),
                      ),

                      for (final change in order.scheduleChanges.reversed)
                        _card(
                          '${change.changedBy}\n'
                          'Reason: ${change.reason}\n'
                          'Previous:\n'
                          '${change.previousBlocks.map(_blockLabel).join('\n')}\n'
                          'New:\n'
                          '${change.newBlocks.map(_blockLabel).join('\n')}',
                        ),
                    ],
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
