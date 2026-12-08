// MYREPAIR_LOCATION_V1
import '../widgets/report_location_widgets.dart';

// MYREPAIR_PREVENTIVE_V1
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as sb;

import '../models/report.dart';
import '../models/work_order.dart';
import '../services/auth_service.dart';
import '../services/report_store.dart';
import '../services/technician_progress_service.dart';
import '../widgets/common.dart';
import '../widgets/repair_completion_photo.dart';

class SharedTechnicianWorkOrderScreen extends StatefulWidget {
  const SharedTechnicianWorkOrderScreen({
    super.key,
    required this.workOrderId,
    required this.onComplete,
  });

  final String workOrderId;
  final Future<void> Function(WorkOrder) onComplete;

  @override
  State<SharedTechnicianWorkOrderScreen> createState() {
    return _SharedTechnicianWorkOrderScreenState();
  }
}

class _SharedTechnicianWorkOrderScreenState
    extends State<SharedTechnicianWorkOrderScreen> {
  final _store = ReportStore.instance;
  final _openedFor = AuthService.current?.id;

  late final TextEditingController _progress;

  TechnicianProgressRequest? _pending;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();

    final job = _store.workOrderById(widget.workOrderId);
    var text = '';

    for (final event in job?.progressUpdates ?? <ReportTimelineEvent>[]) {
      if (event.title.endsWith('updated repair progress')) {
        text = event.detail;
      }
    }

    _progress = TextEditingController(text: text);
  }

  @override
  void dispose() {
    _progress.dispose();
    super.dispose();
  }

  bool get _locked => _saving || _pending != null;

  void _retry() {
    final request = _pending;

    if (request != null && !_saving) {
      _send(request.action);
    }
  }

  Future<void> _send(
    TechnicianProgressAction action, {
    String note = '',
    int? expectedVersion,
  }) async {
    if (_saving) return;

    setState(() {
      _saving = true;
      _error = null;
    });

    try {
      if (_pending == null) {
        final user = AuthService.current;

        final version =
            expectedVersion ??
            _store.sharedWorkOrders.versionFor(widget.workOrderId);

        if (user?.id == null ||
            user?.id != _openedFor ||
            user?.technicianId == null ||
            version == null) {
          throw StateError(
            'Reload the job and sign in as its assigned technician.',
          );
        }

        _pending = TechnicianProgressRequest(
          userId: user!.id!,
          technicianId: user.technicianId!,
          workOrderId: widget.workOrderId,
          action: action,
          note: note,
          expectedVersion: version,
        );
      }

      final request = _pending!;

      await _store.saveSharedTechnicianProgress(request);

      if (!mounted) return;

      setState(() {
        _pending = null;
      });

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            request.action == TechnicianProgressAction.start
                ? 'Work started. The reporter can see the update.'
                : 'Job update saved and shared with the reporter.',
          ),
        ),
      );
    } on ArgumentError catch (error) {
      if (mounted) {
        setState(() {
          _pending = null;
          _error = error.message.toString();
        });
      }
    } on sb.PostgrestException catch (error) {
      final rejected = {
        'PT409',
        '22023',
        '42501',
        'PT404',
      }.contains(error.code);

      if (mounted) {
        setState(() {
          if (rejected) {
            _pending = null;
          }

          _error = rejected
              ? error.message
              : 'Could not confirm this update. Use Retry update.';
        });
      }

      if (rejected) {
        await _store.refreshSharedData();
      }
    } on StateError catch (error) {
      if (mounted) {
        setState(() {
          _error = error.message.toString();
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _error =
              'Could not confirm this update. '
              'Check your connection and use Retry update.';
        });
      }
    } finally {
      if (mounted) {
        setState(() {
          _saving = false;
        });
      }
    }
  }

  Future<void> _ask(
    TechnicianProgressAction action,
    String title,
    String label,
  ) async {
    if (_locked) return;

    final version = _store.sharedWorkOrders.versionFor(widget.workOrderId);

    final form = GlobalKey<FormState>();
    var text = '';

    final note = await showDialog<String>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          title: Text(title),
          content: Form(
            key: form,
            child: TextFormField(
              autofocus: true,
              minLines: 2,
              maxLines: 4,
              maxLength: 1000,
              decoration: InputDecoration(labelText: label),
              onChanged: (value) {
                text = value.trim();
              },
              validator: (value) {
                if ((value ?? '').trim().isEmpty) {
                  return 'Enter a note.';
                }

                return null;
              },
            ),
          ),
          actions: [
            TextButton(
              onPressed: () {
                Navigator.pop(dialogContext);
              },
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () {
                if (form.currentState!.validate()) {
                  Navigator.pop(dialogContext, text);
                }
              },
              child: const Text('Save'),
            ),
          ],
        );
      },
    );

    if (!mounted || note == null) return;

    await _send(action, note: note, expectedVersion: version);
  }

  String _time(BuildContext context, DateTime value) {
    final campus = value.toUtc().add(const Duration(hours: 8));

    return MaterialLocalizations.of(context).formatTimeOfDay(
      TimeOfDay.fromDateTime(campus),
      alwaysUse24HourFormat: true,
    );
  }

  String _stamp(BuildContext context, DateTime value) {
    final campus = value.toUtc().add(const Duration(hours: 8));

    return '${formatDate(campus)} · ${_time(context, value)}';
  }

  String _status(WorkOrderStatus value) {
    return switch (value) {
      WorkOrderStatus.assigned => 'Assigned',
      WorkOrderStatus.inProgress => 'In progress',
      WorkOrderStatus.onHold => 'On hold',
      WorkOrderStatus.pendingVerification => 'Pending verification',
      WorkOrderStatus.returnedForRework => 'Rework required',
      WorkOrderStatus.resolved => 'Resolved',
    };
  }

  List<Widget> _actions(WorkOrder job) {
    if (job.status == WorkOrderStatus.assigned ||
        job.status == WorkOrderStatus.returnedForRework) {
      return [
        FilledButton(
          onPressed: _locked
              ? null
              : () {
                  _send(TechnicianProgressAction.start);
                },
          child: Text(
            job.status == WorkOrderStatus.assigned
                ? 'Start Work'
                : 'Continue Repair',
          ),
        ),
      ];
    }

    if (job.status == WorkOrderStatus.onHold) {
      return [
        FilledButton(
          onPressed: _locked
              ? null
              : () {
                  _ask(
                    TechnicianProgressAction.resume,
                    'Resume Work',
                    'Resume note',
                  );
                },
          child: const Text('Resume Work'),
        ),
      ];
    }

    if (job.status != WorkOrderStatus.inProgress) {
      return [];
    }

    return [
      const SectionTitle('Progress note'),
      TextField(
        controller: _progress,
        readOnly: _locked,
        minLines: 2,
        maxLines: 4,
        maxLength: 1000,
        decoration: const InputDecoration(labelText: 'Progress note'),
      ),
      FilledButton.icon(
        onPressed: _locked
            ? null
            : () {
                _send(TechnicianProgressAction.progress, note: _progress.text);
              },
        icon: const Icon(Icons.save_outlined),
        label: const Text('Save Progress'),
      ),
      const SizedBox(height: 12),
      OutlinedButton(
        onPressed: _locked
            ? null
            : () {
                _ask(
                  TechnicianProgressAction.hold,
                  'Put On Hold',
                  'Delay reason',
                );
              },
        child: const Text('Put On Hold'),
      ),
      OutlinedButton(
        onPressed: _locked
            ? null
            : () {
                _ask(
                  TechnicianProgressAction.overrun,
                  'Report Overrun',
                  'Reason and extra time needed',
                );
              },
        child: const Text('Report Overrun'),
      ),
      const SizedBox(height: 12),
      FilledButton(
        onPressed: _locked
            ? null
            : () async {
                if (_locked) return;

                final current = _store.workOrderById(widget.workOrderId);

                if (current != null &&
                    current.status == WorkOrderStatus.inProgress) {
                  await widget.onComplete(current);
                }
              },
        child: const Text('Complete Repair'),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_saving,
      child: Scaffold(
        appBar: AppBar(title: const Text('Work Order Details')),
        body: ListenableBuilder(
          listenable: _store,
          builder: (context, _) {
            final user = AuthService.current;

            if (user?.id != _openedFor || user?.role != UserRole.technician) {
              return const Center(
                child: Text(
                  'Sign in as the assigned technician to view this job.',
                ),
              );
            }

            final job = _store.workOrderById(widget.workOrderId);

            if (job == null) {
              return Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text(
                      'The job is unavailable. Refresh your assigned jobs.',
                    ),
                    TextButton.icon(
                      onPressed: _store.refreshSharedData,
                      icon: const Icon(Icons.refresh),
                      label: const Text('Refresh jobs'),
                    ),
                  ],
                ),
              );
            }

            if (job.technicianId != user?.technicianId) {
              return const Center(
                child: Text('This job is assigned to another technician.'),
              );
            }

            final report = _store.byId(job.reportId);

            return Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 700),
                child: ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    SavedReportLocation(workOrderId: job.id),
                    AppCard(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            job.id,
                            style: Theme.of(context).textTheme.headlineSmall,
                          ),
                          Text('Status: ${_status(job.status)}'),
                          Text(
                            job.isPreventive
                                ? 'Preventive maintenance'
                                : 'Linked report: ${job.reportId}',
                          ),
                          Text(
                            'Equipment: '
                            '${job.preventiveTask?.equipmentId ?? report?.equipmentId ?? 'Loading...'}',
                          ),
                          Text(
                            'Location: '
                            '${job.preventiveTask?.location ?? report?.location ?? 'Loading...'}',
                          ),
                          Text(
                            'Priority: ${job.priority.label} · '
                            '${job.estimatedMinutes} minutes',
                          ),
                          const SizedBox(height: 12),
                          const Text('Schedule · Malaysia time'),
                          for (final block in job.blocks)
                            Text(
                              '${_stamp(context, block.start)}'
                              ' – ${_time(context, block.end)}',
                            ),
                        ],
                      ),
                    ),
                    SectionTitle(
                      job.isPreventive
                          ? 'Maintenance task'
                          : 'Report description',
                    ),
                    AppCard(
                      child: Text(
                        job.preventiveTask?.task ??
                            report?.description ??
                            'Loading report...',
                      ),
                    ),
                    if (job.latestSubmission != null) ...[
                      const SectionTitle('Submitted repair'),
                      AppCard(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(job.latestSubmission!.repairNote),
                            const SizedBox(height: 12),
                            RepairCompletionPhoto(
                              submission: job.latestSubmission!,
                            ),
                            const SizedBox(height: 8),
                            const Text('Equipment tested'),
                          ],
                        ),
                      ),
                    ],
                    if (_saving)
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
                    if (_pending != null && !_saving)
                      FilledButton.icon(
                        onPressed: _retry,
                        icon: const Icon(Icons.refresh),
                        label: const Text('Retry update'),
                      ),
                    const SizedBox(height: 16),
                    ..._actions(job),
                    if (job.progressUpdates.isNotEmpty) ...[
                      const SectionTitle('Work history'),
                      for (final event in job.progressUpdates.reversed)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: AppCard(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  event.title,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                Text(event.detail),
                                if (event.at != null)
                                  Text(_stamp(context, event.at!)),
                              ],
                            ),
                          ),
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
