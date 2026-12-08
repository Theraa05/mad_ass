import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as sb;

import '../models/work_order.dart';
import '../services/auth_service.dart';
import '../services/repair_completion_service.dart';
import '../services/report_store.dart';
import 'technician_photo_picker.dart'
    if (dart.library.html) 'technician_photo_picker_web.dart';

class SharedCompleteRepairScreen extends StatefulWidget {
  const SharedCompleteRepairScreen({super.key, required this.workOrderId});

  final String workOrderId;

  @override
  State<SharedCompleteRepairScreen> createState() =>
      _SharedCompleteRepairScreenState();
}

class _SharedCompleteRepairScreenState
    extends State<SharedCompleteRepairScreen> {
  final _form = GlobalKey<FormState>();
  final _note = TextEditingController();
  final _store = ReportStore.instance;
  final _openedFor = AuthService.current?.id;

  Uint8List? _photo;
  RepairCompletionRequest? _pending;

  bool _tested = false;
  bool _picking = false;
  bool _saving = false;
  bool _photoReady = false;

  String? _error;

  bool get _locked => _saving || _pending != null;

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  void _markReady(bool ready, Uint8List photo) {
    if (!identical(_photo, photo) || _photoReady == ready) {
      return;
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && identical(_photo, photo) && _photoReady != ready) {
        setState(() {
          _photoReady = ready;
        });
      }
    });
  }

  Future<void> _pickPhoto() async {
    if (_picking || _locked) return;

    setState(() {
      _picking = true;
      _error = null;
    });

    try {
      final bytes = await pickTechnicianPhoto();

      if (mounted && bytes != null) {
        setState(() {
          _photo = Uint8List.fromList(bytes);
          _photoReady = false;
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = 'Could not open the photo: $error';
        });
      }
    } finally {
      if (mounted) {
        setState(() {
          _picking = false;
        });
      }
    }
  }

  Future<void> _submit() async {
    if (_saving || _picking) return;

    if (_pending == null) {
      if (!_form.currentState!.validate()) return;

      if (_photo == null || !_photoReady || !_tested) {
        setState(() {
          _error = 'Select a photo and confirm that the equipment was tested.';
        });
        return;
      }
    }

    setState(() {
      _saving = true;
      _error = null;
    });

    try {
      if (_pending == null) {
        final user = AuthService.current;
        final job = _store.workOrderById(widget.workOrderId);
        final version = _store.sharedWorkOrders.versionFor(widget.workOrderId);

        if (user?.id == null ||
            user?.id != _openedFor ||
            user?.role != UserRole.technician ||
            user?.technicianId == null ||
            job?.technicianId != user?.technicianId ||
            job?.status != WorkOrderStatus.inProgress ||
            version == null) {
          throw StateError(
            'Refresh the job and sign in as its assigned technician.',
          );
        }

        _pending = RepairCompletionRequest(
          userId: user!.id!,
          technicianId: user.technicianId!,
          workOrderId: widget.workOrderId,
          expectedVersion: version,
          repairNote: _note.text,
          photoBytes: _photo!,
        );
      }

      await _store.submitSharedRepairCompletion(_pending!);

      if (mounted) {
        Navigator.of(context).pop(true);
      }
    } on sb.PostgrestException catch (error) {
      final rejected = {
        'PT409',
        '22023',
        '42501',
        'PT404',
        'PGRST202',
      }.contains(error.code);

      if (mounted) {
        setState(() {
          if (rejected) {
            _pending = null;
          }

          _error = 'Supabase error ${error.code}: ${error.message}';
        });
      }

      if (rejected) {
        await _store.refreshSharedData();
      }
    } on ArgumentError catch (error) {
      if (mounted) {
        setState(() {
          _pending = null;
          _error = '${error.message}';
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _error =
              'Submission could not be confirmed. '
              'Use Retry Submission.\n$error';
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

  @override
  Widget build(BuildContext context) {
    final photo = _photo;

    return PopScope(
      canPop: !_saving,
      child: Scaffold(
        appBar: AppBar(title: const Text('Complete Repair')),
        body: ValueListenableBuilder<AppUser?>(
          valueListenable: AuthService.account,
          builder: (context, user, _) {
            if (user?.id != _openedFor || user?.role != UserRole.technician) {
              return const Center(
                child: Text('Sign in as the assigned technician.'),
              );
            }

            return Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 640),
                child: Form(
                  key: _form,
                  child: ListView(
                    padding: const EdgeInsets.all(16),
                    children: [
                      Text(
                        widget.workOrderId,
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                      const SizedBox(height: 16),

                      TextFormField(
                        controller: _note,
                        readOnly: _locked,
                        maxLines: 4,
                        maxLength: 1000,
                        decoration: const InputDecoration(
                          labelText: 'Repair Note',
                          border: OutlineInputBorder(),
                        ),
                        validator: (value) {
                          if ((value ?? '').trim().isEmpty) {
                            return 'Enter a repair note.';
                          }
                          return null;
                        },
                      ),

                      OutlinedButton.icon(
                        onPressed: _picking || _locked ? null : _pickPhoto,
                        icon: const Icon(Icons.photo_outlined),
                        label: Text(
                          _picking
                              ? 'Checking photo…'
                              : photo == null
                              ? 'Upload Completion Photo'
                              : 'Replace Completion Photo',
                        ),
                      ),

                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 8),
                        child: Text('JPG or PNG · maximum 5 MB'),
                      ),

                      if (photo != null)
                        Image.memory(
                          photo,
                          height: 200,
                          fit: BoxFit.contain,
                          frameBuilder: (context, child, frame, synchronous) {
                            _markReady(synchronous || frame != null, photo);
                            return child;
                          },
                          errorBuilder: (context, error, stack) {
                            _markReady(false, photo);
                            return const Text(
                              'Choose another JPG or PNG photo.',
                            );
                          },
                        ),

                      CheckboxListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Equipment tested'),
                        value: _tested,
                        onChanged: _locked
                            ? null
                            : (value) {
                                setState(() {
                                  _tested = value ?? false;
                                });
                              },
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

                      if (_saving)
                        const Padding(
                          padding: EdgeInsets.all(12),
                          child: Center(child: CircularProgressIndicator()),
                        ),

                      FilledButton(
                        onPressed: _saving || _picking || !_photoReady
                            ? null
                            : _submit,
                        child: Text(
                          _saving
                              ? 'Submitting…'
                              : _pending == null
                              ? 'Submit for Verification'
                              : 'Retry Submission',
                        ),
                      ),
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
