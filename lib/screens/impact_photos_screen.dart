import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as sb;
import '../models/report.dart';
import '../routes.dart';
import '../services/auth_service.dart';
import '../services/report_draft_autosave.dart';
import '../services/report_photo_service.dart';
import '../services/report_store.dart';
import '../services/report_submission_service.dart';
import '../theme/app_theme.dart';
import '../widgets/common.dart';
import '../widgets/report_draft_widgets.dart';

class ImpactPhotosScreen extends StatelessWidget {
  const ImpactPhotosScreen({super.key});

  @override
  Widget build(BuildContext context) =>
      const ReportDraftGate(child: _ImpactPhotosForm());
}

class _ImpactPhotosForm extends StatefulWidget {
  const _ImpactPhotosForm();

  @override
  State<_ImpactPhotosForm> createState() => _ImpactPhotosFormState();
}

class _ImpactPhotosFormState extends State<_ImpactPhotosForm> {
  final store = ReportStore.instance;
  final save = ReportDraftAutosave.instance;

  late final draft = store.draft;
  late final impact = TextEditingController(text: draft.autosaveImpact);
  late int urgency = draft.autosaveUrgency.index;
  late ReportPhoto? photo = draft.autosavePhoto;
  late Uint8List? preview = photo?.bytes;
  late ReportSubmissionRequest? request = draft.pendingSubmission;

  bool submitting = false;
  bool picking = false;
  bool photoReady = false;
  String? error;

  bool get locked => submitting || request != null;

  static const levels = [
    ('Low', Icons.sentiment_satisfied_alt_rounded),
    ('Medium', Icons.sentiment_neutral_rounded),
    ('High', Icons.warning_amber_rounded),
  ];

  @override
  void initState() {
    super.initState();
    impact.addListener(changed);
  }

  @override
  void dispose() {
    impact.removeListener(changed);
    impact.dispose();
    super.dispose();
  }

  void changed() {
    if (locked || !identical(store.draft, draft)) return;

    draft.autosaveImpact = impact.text;
    draft.autosaveUrgency = Urgency.values[urgency];
    draft.autosavePhoto = photo;
    save.changed();
  }

  Future<void> pickPhoto() async {
    if (locked || picking) return;

    setState(() {
      picking = true;
      error = null;
    });

    try {
      final file = await openFile(
        acceptedTypeGroups: const [
          XTypeGroup(
            label: 'JPEG or PNG',
            extensions: ['jpg', 'jpeg', 'png'],
            mimeTypes: ['image/jpeg', 'image/png'],
            uniformTypeIdentifiers: ['public.jpeg', 'public.png'],
          ),
        ],
      );

      if (file == null || !mounted) return;

      if (await file.length() > ReportPhoto.maxBytes) {
        throw ArgumentError('Choose a photo smaller than 5 MB.');
      }

      final selected = ReportPhoto.fromBytes(
        await file.readAsBytes(),
        file.name,
      );

      final bytes = selected.bytes;

      final codec = await ui.instantiateImageCodec(
        bytes,
        targetWidth: 1600,
        allowUpscaling: false,
      );

      try {
        final frame = await codec.getNextFrame();
        frame.image.dispose();
      } finally {
        codec.dispose();
      }

      if (!mounted || !identical(store.draft, draft)) return;

      setState(() {
        photo = selected;
        preview = bytes;
        photoReady = false;
      });

      changed();
    } on ArgumentError catch (e) {
      if (mounted) setState(() => error = '${e.message}');
    } catch (_) {
      if (mounted) {
        setState(() => error = 'Choose another JPEG or PNG photo.');
      }
    } finally {
      if (mounted) setState(() => picking = false);
    }
  }

  void previewResult(ReportPhoto current, bool ready) {
    if (photoReady == ready) return;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          identical(photo, current) &&
          photoReady != ready) {
        setState(() => photoReady = ready);
      }
    });
  }

  void unlock() {
    draft.pendingSubmission = null;
    request = null;
    save.changed();
  }

  Future<void> submit() async {
    if (submitting || picking || (photo != null && !photoReady)) return;

    final userId = AuthService.current?.id;

    if (userId == null) {
      setState(() => error = 'Sign in before submitting.');
      return;
    }

    if (request == null && save.staleLocation) {
      setState(() {
        error = 'Go back to Issue details and capture the GPS '
            'location again or remove it.';
      });
      return;
    }

    if (request == null &&
        (impact.text.trim().isEmpty ||
            impact.text.trim().length > 2000)) {
      setState(() {
        error = 'Describe the impact using 1-2000 characters.';
      });
      return;
    }

    changed();

    setState(() {
      submitting = true;
      error = null;
    });

    try {
      request ??= ReportSubmissionRequest(
        userId: userId,
        category: draft.category,
        equipmentId: draft.equipmentId,
        building: draft.building,
        room: draft.room,
        description: draft.description,
        impact: impact.text.trim(),
        urgency: Urgency.values[urgency],
        photo: photo,
        location: draft.reportLocation,
      );

      if (!await save.beforeSubmit(request!)) {
        if (mounted) {
          setState(() {
            error = save.saveError ??
                'Save the draft before retrying submission.';
          });
        }
        return;
      }

      final report = await store.submitShared(request!);
      save.submitted();

      if (!mounted) return;

      Navigator.pushNamedAndRemoveUntil(
        context,
        AppRoutes.submitted,
        (route) => route.isFirst,
        arguments: report,
      );
    } on ArgumentError catch (e) {
      if (mounted) {
        setState(() {
          unlock();
          error = '${e.message}';
        });
      }
    } catch (e, stack) {
      debugPrint(
        'MYREPAIR submission failed (${e.runtimeType}): $e',
      );
      debugPrintStack(stackTrace: stack);

      if (!mounted) return;

      setState(() {
        if (e is sb.PostgrestException && e.code == '22023') {
          unlock();
        }

        error = switch (e) {
          sb.StorageException x => 'Photo upload: ${x.message}',
          sb.PostgrestException x =>
            'Saving report (${x.code}): ${x.message}',
          sb.AuthException _ => 'Sign in again before submitting.',
          StateError x => x.message,
          FormatException x => x.message,
          _ =>
            'Could not confirm the submission. Retry the same submission.',
        };
      });
    } finally {
      if (mounted) setState(() => submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final selectedPhoto = photo;
    final selectedPreview = preview;

    return PopScope(
      canPop: !submitting,
      child: Scaffold(
        appBar: AppBar(
          leading:
              submitting ? const SizedBox.shrink() : const BackButton(),
          title: const Text('Report an Issue'),
        ),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
            children: [
              const StepHeader(
                step: 2,
                total: 2,
                title: 'Impact and photos',
              ),
              const ReportDraftStatus(),
              AppCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      draft.equipmentId,
                      style: const TextStyle(
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    Text(
                      '${draft.category} · ${draft.building} '
                      'Room ${draft.room}',
                    ),
                  ],
                ),
              ),
              const FieldLabel('How urgent is it?'),
              Wrap(
                spacing: 8,
                children: [
                  for (var i = 0; i < levels.length; i++)
                    ChoiceChip(
                      avatar: Icon(levels[i].$2, size: 18),
                      label: Text(levels[i].$1),
                      selected: urgency == i,
                      selectedColor: TarumtColors.primaryTint,
                      onSelected: locked
                          ? null
                          : (_) {
                              setState(() => urgency = i);
                              changed();
                            },
                    ),
                ],
              ),
              const FieldLabel('How does it affect the space? *'),
              TextField(
                controller: impact,
                readOnly: locked,
                maxLines: 3,
                maxLength: 2000,
                decoration: const InputDecoration(
                  hintText:
                      'Describe how the problem affects this space.',
                ),
              ),
              const FieldLabel('Photo attachments'),
              OutlinedButton.icon(
                onPressed: locked || picking ? null : pickPhoto,
                icon: const Icon(Icons.add_a_photo_outlined),
                label: Text(
                  picking
                      ? 'Opening photo…'
                      : photo == null
                      ? 'Add photo'
                      : 'Replace photo',
                ),
              ),
              if (selectedPhoto != null && selectedPreview != null) ...[
                const SizedBox(height: 10),
                ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: Image.memory(
                    selectedPreview,
                    cacheWidth: 1600,
                    height: 220,
                    width: double.infinity,
                    fit: BoxFit.contain,
                    frameBuilder: (context, child, frame, sync) {
                      if (frame != null || sync) {
                        previewResult(selectedPhoto, true);
                      }
                      return child;
                    },
                    errorBuilder: (context, e, stack) {
                      previewResult(selectedPhoto, false);
                      return const Text(
                        'Choose another image; this preview could not '
                        'be displayed.',
                      );
                    },
                  ),
                ),
                Text(
                  selectedPhoto.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                TextButton.icon(
                  onPressed: locked || picking
                      ? null
                      : () {
                          setState(() {
                            photo = null;
                            preview = null;
                            photoReady = false;
                          });
                          changed();
                        },
                  icon: const Icon(Icons.delete_outline),
                  label: const Text('Remove photo'),
                ),
              ],
              const Text(
                'Optional · JPEG or PNG · up to 5 MB',
                style: TextStyle(
                  fontSize: 12,
                  color: TarumtColors.muted,
                ),
              ),
              if (error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 16),
                  child: Text(
                    error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
              const SizedBox(height: 24),
              FilledButton.icon(
                onPressed: submitting ||
                        picking ||
                        (photo != null && !photoReady)
                    ? null
                    : submit,
                icon: submitting
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                        ),
                      )
                    : const Icon(Icons.send_rounded),
                label: Text(
                  submitting
                      ? 'Submitting report…'
                      : request == null
                      ? 'Submit Report'
                      : 'Retry submission',
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
