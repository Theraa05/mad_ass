import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as sb;

import '../models/report.dart';
import '../models/work_order.dart';
import '../services/auth_service.dart';
import '../services/report_store.dart';
import '../services/repair_inspection_service.dart';
import '../theme/app_theme.dart';
import '../widgets/common.dart';
import '../widgets/repair_completion_photo.dart';

String _verificationStamp(BuildContext context, DateTime date) {
  final local = date.toLocal();

  final time = MaterialLocalizations.of(
    context,
  ).formatTimeOfDay(TimeOfDay.fromDateTime(local), alwaysUse24HourFormat: true);

  return '${formatDate(local)} · $time';
}

class VerifyRepairsScreen extends StatelessWidget {
  const VerifyRepairsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Verify Repairs')),
      body: ListenableBuilder(
        listenable: ReportStore.instance,
        builder: (context, _) {
          if (AuthService.current?.role != UserRole.management) {
            return const Center(child: Text('Coordinator access is required.'));
          }

          final store = ReportStore.instance;
          final pending = store.pendingVerifications;

          return Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 850),
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 28),
                children: [
                  Text(
                    '${pending.length} jobs awaiting inspection',
                    style: const TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'Oldest completion submissions appear first. '
                    'Inspect the equipment before approving a repair.',
                  ),
                  const SizedBox(height: 16),

                  if (pending.isEmpty)
                    const AppCard(
                      child: Text(
                        'No repairs awaiting verification. '
                        'Jobs appear here after the assigned technician '
                        'submits a repair note and completion photo.',
                      ),
                    ),

                  for (final order in pending)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: AppCard(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              order.id,
                              style: const TextStyle(
                                fontSize: 20,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            Text(
                              order.isPreventive
                                  ? 'Preventive maintenance'
                                  : 'Report: ${order.reportId}',
                            ),
                            Text(
                              order.preventiveTask?.location ??
                                  store.byId(order.reportId)?.location ??
                                  'Location unavailable',
                            ),
                            Text(
                              'Technician: '
                              '${store.technicianById(order.technicianId)?.name ?? order.technicianId}',
                            ),
                            const SizedBox(height: 8),
                            Text(
                              order.latestSubmission?.repairNote ??
                                  'No completion evidence saved.',
                            ),
                            if (order.latestSubmission != null)
                              Text(
                                'Submitted '
                                '${_verificationStamp(context, order.latestSubmission!.submittedAt)}',
                              ),
                            const SizedBox(height: 12),
                            FilledButton.icon(
                              onPressed: () {
                                Navigator.of(context).push<bool>(
                                  MaterialPageRoute<bool>(
                                    builder: (_) => RepairInspectionScreen(
                                      workOrderId: order.id,
                                    ),
                                  ),
                                );
                              },
                              icon: const Icon(Icons.fact_check_outlined),
                              label: const Text('Open Inspection'),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

class RepairInspectionScreen extends StatefulWidget {
  const RepairInspectionScreen({super.key, required this.workOrderId});

  final String workOrderId;

  @override
  State<RepairInspectionScreen> createState() => _RepairInspectionScreenState();
}

class _RepairInspectionScreenState extends State<RepairInspectionScreen> {
  final _store = ReportStore.instance;
  final _note = TextEditingController();
  final _openedFor = AuthService.current?.id;

  RepairInspectionRequest? _pendingInspection;

  int? _submissionNumber;

  bool _equipmentChecked = false;
  bool _workingConfirmed = false;
  bool _photoReviewed = false;
  bool _photoReady = false;
  bool _saving = false;

  bool get _locked => _saving || _pendingInspection != null;

  @override
  void initState() {
    super.initState();

    _submissionNumber = _store
        .workOrderById(widget.workOrderId)
        ?.latestSubmission
        ?.number;
  }

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  void _message(Object error) {
    if (!mounted) return;

    String message = error.toString();

    if (error is StateError) {
      message = error.message;
    } else if (error is ArgumentError) {
      message = error.message.toString();
    }

    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  void _markPhotoReady(bool ready, int number) {
    if (!mounted || number != _submissionNumber || _photoReady == ready) {
      return;
    }

    setState(() {
      _photoReady = ready;

      if (!ready) {
        _photoReviewed = false;
      }
    });
  }

  Future<void> _decide(InspectionDecision decision) async {
    if (_saving) return;

    final action = _pendingInspection?.decision ?? decision;

    if (_pendingInspection == null) {
      final order = _store.workOrderById(widget.workOrderId);

      if (_submissionNumber == null ||
          order?.latestSubmission?.number != _submissionNumber ||
          order?.status != WorkOrderStatus.pendingVerification) {
        _message('Completion evidence changed. Reopen this inspection.');
        return;
      }

      if (_note.text.trim().isEmpty || _note.text.trim().length > 1000) {
        _message(
          'Enter inspection findings or a rework reason '
          'of 1–1000 characters.',
        );
        return;
      }

      if (action == InspectionDecision.approved &&
          (!_photoReady ||
              !_equipmentChecked ||
              !_workingConfirmed ||
              !_photoReviewed)) {
        _message(
          'Load the photo and confirm all three inspection '
          'checks before approval.',
        );
        return;
      }
    }

    setState(() {
      _saving = true;
    });

    try {
      if (_store.usesSharedReports) {
        if (_pendingInspection == null) {
          final user = AuthService.current;

          final version = _store.sharedWorkOrders.versionFor(
            widget.workOrderId,
          );

          if (user?.id == null ||
              user?.id != _openedFor ||
              user?.role != UserRole.management ||
              version == null) {
            throw StateError('Refresh the job and sign in as management.');
          }

          _pendingInspection = RepairInspectionRequest(
            userId: user!.id!,
            workOrderId: widget.workOrderId,
            submissionNumber: _submissionNumber!,
            expectedVersion: version,
            decision: action,
            note: _note.text,
            equipmentChecked: _equipmentChecked,
            workingPassed: _workingConfirmed,
            photoReviewed: _photoReviewed,
          );
        }

        await _store.saveSharedRepairInspection(_pendingInspection!);
      } else {
        _store.verifyRepair(
          workOrderId: widget.workOrderId,
          expectedSubmissionNumber: _submissionNumber!,
          decision: action,
          inspectionNote: _note.text.trim(),
          correctEquipmentChecked: _equipmentChecked,
          workingTestPassed: _workingConfirmed,
          photoReviewed: _photoReviewed,
        );
      }

      if (!mounted) return;

      setState(() {
        _pendingInspection = null;
      });

      _message(
        action == InspectionDecision.approved
            ? 'Approval saved for ${widget.workOrderId}.'
            : 'Rework request saved for ${widget.workOrderId}.',
      );

      Navigator.pop(context, true);
    } on sb.PostgrestException catch (error) {
      final rejected = {
        'PT409',
        '22023',
        '42501',
        'PT404',
        'PGRST202',
      }.contains(error.code);

      if (mounted) {
        if (rejected) {
          setState(() {
            _pendingInspection = null;
          });
        }

        _message('Supabase error ${error.code}: ${error.message}');
      }

      if (rejected) {
        await _store.refreshSharedData();
      }
    } on ArgumentError catch (error) {
      if (mounted) {
        setState(() {
          _pendingInspection = null;
        });
      }
      _message(error);
    } on StateError catch (error) {
      _message(error);
    } catch (error) {
      _message(
        'Inspection could not be confirmed. '
        'Use Retry inspection. $error',
      );
    } finally {
      if (mounted) {
        setState(() {
          _saving = false;
        });
      }
    }
  }

  Widget _buildCompletionPhoto(RepairSubmission submission) {
    return RepairCompletionPhoto(
      key: ValueKey('${widget.workOrderId}-${submission.number}'),
      submission: submission,
      onReady: (ready) => _markPhotoReady(ready, submission.number),
    );
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_saving,
      child: Scaffold(
        appBar: AppBar(title: const Text('Inspect Repair')),
        body: ListenableBuilder(
          listenable: _store,
          builder: (context, _) {
            if (AuthService.current?.role != UserRole.management ||
                AuthService.current?.id != _openedFor) {
              return const Center(
                child: Text('Coordinator access is required.'),
              );
            }

            final order = _store.workOrderById(widget.workOrderId);
            final submission = order?.latestSubmission;

            if (order == null || submission == null) {
              return const Center(
                child: Text('No submitted completion evidence is available.'),
              );
            }

            final report = _store.byId(order.reportId);

            final pending = order.status == WorkOrderStatus.pendingVerification;

            final current = submission.number == _submissionNumber;

            final editable = pending && current && !_locked;

            return Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 850),
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 28),
                  children: [
                    AppCard(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            order.id,
                            style: const TextStyle(
                              fontSize: 22,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          Text(
                            order.isPreventive
                                ? 'Preventive maintenance'
                                : 'Linked report: ${order.reportId}',
                          ),
                          Text(
                            order.preventiveTask?.equipmentId ??
                                report?.equipmentId ??
                                'Equipment not specified',
                          ),
                          Text(
                            order.preventiveTask?.location ??
                                report?.location ??
                                'Location unavailable',
                          ),
                          Text(
                            'Technician: '
                            '${_store.technicianById(order.technicianId)?.name ?? order.technicianId}',
                          ),
                          Text('Completion submission ${submission.number}'),
                          Text(
                            _verificationStamp(context, submission.submittedAt),
                          ),
                          Text('Submitted by: ${submission.submittedBy}'),
                        ],
                      ),
                    ),

                    if (!current) ...[
                      const SizedBox(height: 12),
                      const AppCard(
                        child: Text(
                          'New completion evidence arrived. '
                          'Go back and reopen this inspection.',
                        ),
                      ),
                    ],

                    if (!pending) ...[
                      const SizedBox(height: 12),
                      const AppCard(
                        child: Text(
                          'This job is no longer awaiting verification.',
                        ),
                      ),
                    ],

                    const SectionTitle('Work requested'),
                    AppCard(
                      child: Text(
                        order.preventiveTask?.task ??
                            report?.description ??
                            'Details unavailable.',
                      ),
                    ),

                    const SectionTitle('Technician repair note'),
                    AppCard(child: Text(submission.repairNote)),

                    const SizedBox(height: 8),

                    Text(
                      submission.equipmentTested
                          ? 'Technician confirmed: equipment tested.'
                          : 'Technician has not confirmed equipment testing.',
                    ),

                    const SectionTitle('Completion photo'),
                    AppCard(child: _buildCompletionPhoto(submission)),

                    if (_saving)
                      const Padding(
                        padding: EdgeInsets.all(16),
                        child: Center(child: CircularProgressIndicator()),
                      ),

                    if (_pendingInspection != null)
                      AppCard(
                        child: Column(
                          children: [
                            const Text(
                              'An inspection update is awaiting confirmation.',
                            ),
                            const SizedBox(height: 8),
                            FilledButton.icon(
                              onPressed: _saving
                                  ? null
                                  : () {
                                      final request = _pendingInspection;
                                      if (request != null) {
                                        _decide(request.decision);
                                      }
                                    },
                              icon: const Icon(Icons.refresh),
                              label: const Text('Retry inspection'),
                            ),
                          ],
                        ),
                      ),

                    if (pending && current) ...[
                      const SectionTitle('Coordinator inspection'),

                      AppCard(
                        child: Column(
                          children: [
                            CheckboxListTile(
                              contentPadding: EdgeInsets.zero,
                              value: _equipmentChecked,
                              title: const Text(
                                'I checked the equipment ID and location.',
                              ),
                              onChanged: editable
                                  ? (value) {
                                      setState(() {
                                        _equipmentChecked = value ?? false;
                                      });
                                    }
                                  : null,
                            ),
                            CheckboxListTile(
                              contentPadding: EdgeInsets.zero,
                              value: _workingConfirmed,
                              title: const Text(
                                'I tested the repair and confirmed it works.',
                              ),
                              onChanged: editable
                                  ? (value) {
                                      setState(() {
                                        _workingConfirmed = value ?? false;
                                      });
                                    }
                                  : null,
                            ),
                            CheckboxListTile(
                              contentPadding: EdgeInsets.zero,
                              value: _photoReviewed,
                              title: const Text(
                                'I reviewed the completion photo.',
                              ),
                              onChanged: editable && _photoReady
                                  ? (value) {
                                      setState(() {
                                        _photoReviewed = value ?? false;
                                      });
                                    }
                                  : null,
                            ),
                          ],
                        ),
                      ),

                      const SizedBox(height: 16),

                      TextField(
                        controller: _note,
                        readOnly: _locked,
                        minLines: 3,
                        maxLines: 5,
                        maxLength: 1000,
                        decoration: const InputDecoration(
                          labelText: 'Inspection note / rework reason *',
                          hintText:
                              'Cooling confirmed on site, or explain '
                              'what still needs repair.',
                        ),
                      ),

                      const SizedBox(height: 16),

                      FilledButton.icon(
                        onPressed: _locked
                            ? null
                            : () {
                                _decide(InspectionDecision.approved);
                              },
                        icon: const Icon(Icons.verified_outlined),
                        label: const Text('Approve as Resolved'),
                      ),

                      const SizedBox(height: 12),

                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: TarumtColors.accent,
                          side: const BorderSide(color: TarumtColors.accent),
                        ),
                        onPressed: _locked
                            ? null
                            : () {
                                _decide(InspectionDecision.reworkRequired);
                              },
                        icon: const Icon(Icons.build_circle_outlined),
                        label: const Text('Return for Rework'),
                      ),

                      const SizedBox(height: 8),

                      const Text(
                        'Approval requires all three checks. '
                        'For rework, enter the reason; '
                        'failed checks can stay unticked.',
                      ),
                    ],

                    if (order.inspections.isNotEmpty) ...[
                      const SectionTitle('Inspection history'),

                      for (final inspection in order.inspections)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: AppCard(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Submission '
                                  '${inspection.submissionNumber} · '
                                  '${inspection.decision == InspectionDecision.approved ? 'Approved' : 'Returned for rework'}',
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                Text(
                                  '${inspection.inspectedBy}\n'
                                  '${_verificationStamp(context, inspection.inspectedAt)}',
                                ),
                                const SizedBox(height: 8),
                                Text(inspection.note),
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
