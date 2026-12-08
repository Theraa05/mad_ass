// MYREPAIR_PREVENTIVE_V1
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

class _PlannedMaintenanceScreenState extends State<PlannedMaintenanceScreen> {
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
    final now = DateTime.now().toUtc().add(const Duration(hours: 8));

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

        if (uid == null || _sourceId == null || _technicianId == null) {
          throw StateError('Select equipment and a matching technician.');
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
        SnackBar(content: Text('${row['id']} planned maintenance created.')),
      );

      Navigator.of(context).pushReplacement<void, void>(
        MaterialPageRoute<void>(
          builder: (_) => ManagementScheduleScreen(initialDate: _date),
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
        appBar: AppBar(title: const Text('Planned Maintenance')),
        body: ListenableBuilder(
          listenable: _store,
          builder: (context, _) {
            if (AuthService.current?.role != UserRole.management) {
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
              assets[source.equipmentId.trim().toLowerCase()] = source;
            }

            final staff = _staff.where((technician) {
              return source != null && technician.supports(source.category);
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
                        hintText: 'Inspect cooling and clean filters.',
                      ),
                    ),

                    OutlinedButton.icon(
                      onPressed: _locked ? null : _chooseDate,
                      icon: const Icon(Icons.calendar_today_outlined),
                      label: Text(
                        MaterialLocalizations.of(context)
                            .formatMediumDate(_date),
                      ),
                    ),

                    const SizedBox(height: 16),

                    DropdownButtonFormField<int>(
                      initialValue: _duration,
                      decoration: const InputDecoration(labelText: 'Duration'),
                      items: [
                        for (var minutes = 15; minutes <= 240; minutes += 15)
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
                      key: ValueKey('time-$_duration-$_minute'),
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
                      const Center(child: CircularProgressIndicator())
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
                        onPressed: _locked ? null : _loadStaff,
                        child: const Text('Reload technicians'),
                      ),

                    const SizedBox(height: 16),

                    const Text(
                      'Existing technician and equipment bookings '
                      'are checked when the job is created.',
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

                    const SizedBox(height: 16),

                    FilledButton.icon(
                      onPressed: _busy || _loading ? null : _create,
                      icon: const Icon(Icons.event_available_outlined),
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
