import 'dart:io';

const generatedFiles = <String, String>{
  'lib/services/report_interaction_service.dart': r'''
import 'dart:typed_data';

import 'package:uuid/uuid.dart';

import '../models/report.dart';
import 'auth_service.dart';
import 'backend_service.dart';
import 'report_photo_service.dart';
import 'report_submission_service.dart';

enum ReportInteractionAction { question, reply, feedback, reviewFeedback }

class ReportInteractionRequest {
  ReportInteractionRequest({
    required this.userId,
    required this.reportId,
    required this.expectedVersion,
    required this.action,
    String text = '',
    this.requestPhoto = false,
    this.outcome,
    this.workOrderId,
    this.submissionNumber,
    Uint8List? photoBytes,
  }) : text = text.trim(),
       requestId = const Uuid().v4(),
       photo = photoBytes == null
           ? null
           : ReportPhoto.fromBytes(photoBytes, 'attachment') {
    if (reportId.isEmpty ||
        expectedVersion < 1 ||
        this.text.length > 1000 ||
        (action == ReportInteractionAction.question &&
            (this.text.isEmpty || this.text.length > 500)) ||
        (action == ReportInteractionAction.reply && this.text.isEmpty) ||
        (action == ReportInteractionAction.feedback &&
            (outcome == null ||
                (outcome == RepairFeedbackOutcome.stillNotWorking &&
                    this.text.isEmpty)))) {
      throw ArgumentError('Check your message and repair details.');
    }
  }

  final String userId, reportId, text, requestId;
  final int expectedVersion;
  final ReportInteractionAction action;
  final bool requestPhoto;
  final RepairFeedbackOutcome? outcome;
  final String? workOrderId;
  final int? submissionNumber;
  final ReportPhoto? photo;

  String? get photoPath =>
      photo == null ? null : '$userId/$requestId.${photo!.extension}';

  Map<String, dynamic> get parameters => {
    'p_report_id': reportId,
    'p_action': action.name,
    'p_text': text,
    'p_request_photo': requestPhoto,
    'p_outcome': outcome?.name,
    'p_photo_path': photoPath,
    'p_work_order_id': workOrderId,
    'p_submission_number': submissionNumber,
    'p_expected_version': expectedVersion,
    'p_request_id': requestId,
  };
}

class SavedReportInteraction {
  SavedReportInteraction(this.row, this.report);

  final Map<String, dynamic> row;
  final Report report;
}

class ReportInteractionService {
  static void _check(String userId) =>
      ReportPhotoService.checkAccount(userId);

  static Future<Map<String, dynamic>> fetchReport(String reportId) async {
    final uid = AuthService.current?.id;
    if (uid == null) throw StateError('Sign in to view this report.');

    _check(uid);

    final row = await BackendService.client
        .from('reports')
        .select()
        .eq('id', reportId)
        .single()
        .timeout(const Duration(seconds: 25));

    _check(uid);
    return Map<String, dynamic>.from(row);
  }

  static Future<Map<String, dynamic>?> fetchOrder(String? id) async {
    if (id == null) return null;

    final uid = AuthService.current?.id;
    if (uid == null) throw StateError('Sign in to view this repair.');

    _check(uid);

    final row = await BackendService.client
        .from('work_orders')
        .select()
        .eq('id', id)
        .maybeSingle()
        .timeout(const Duration(seconds: 25));

    _check(uid);
    return row == null ? null : Map<String, dynamic>.from(row);
  }

  static Future<SavedReportInteraction> save(
    ReportInteractionRequest request,
  ) async {
    void check() {
      _check(request.userId);

      final coordinator =
          request.action == ReportInteractionAction.question ||
          request.action == ReportInteractionAction.reviewFeedback;

      if (AuthService.current?.role !=
          (coordinator ? UserRole.management : UserRole.reporter)) {
        throw StateError('This account cannot perform that action.');
      }
    }

    check();

    if (request.photo != null) {
      await ReportPhotoService.upload(
        request.userId,
        request.photoPath!,
        request.photo!,
      );
    }

    check();

    final raw = await BackendService.client
        .rpc(
          'apply_report_interaction',
          params: request.parameters,
        )
        .timeout(const Duration(seconds: 30));

    check();

    final result = Map<String, dynamic>.from(raw as Map);
    final row = Map<String, dynamic>.from(result['report'] as Map);
    final version = row['version'];

    final minimum = request.expectedVersion +
        (request.action == ReportInteractionAction.reviewFeedback ? 0 : 1);

    if (result['request_id'] != request.requestId ||
        row['id'] != request.reportId ||
        version is! num ||
        version < minimum ||
        (AuthService.current?.role == UserRole.reporter &&
            row['reporter_id'] != request.userId)) {
      throw const FormatException(
        'The saved update does not match this report.',
      );
    }

    return SavedReportInteraction(
      row,
      ReportSubmissionService.decodeReport(row),
    );
  }
}
''',

  'lib/widgets/report_interaction_photo.dart': r'''
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../services/auth_service.dart';
import '../services/backend_service.dart';
import '../services/report_photo_service.dart';

class ReportInteractionPhoto extends StatefulWidget {
  const ReportInteractionPhoto({
    super.key,
    this.path,
    this.inlinePhoto,
  });

  final String? path, inlinePhoto;

  @override
  State<ReportInteractionPhoto> createState() =>
      _ReportInteractionPhotoState();
}

class _ReportInteractionPhotoState
    extends State<ReportInteractionPhoto> {
  final _openedFor = AuthService.current?.id;
  late Future<Uint8List> _loading;

  @override
  void initState() {
    super.initState();
    _loading = _load();
  }

  Future<Uint8List> _load() async {
    final uid = _openedFor;
    if (uid == null) {
      throw StateError('Sign in to view the attachment.');
    }

    ReportPhotoService.checkAccount(uid);

    if (widget.path == null) {
      return Uint8List.fromList(
        base64Decode(widget.inlinePhoto!),
      );
    }

    final data = await BackendService.client.storage
        .from(ReportPhotoService.bucket)
        .download(widget.path!)
        .timeout(const Duration(seconds: 25));

    ReportPhotoService.checkAccount(uid);
    return Uint8List.fromList(data);
  }

  @override
  void didUpdateWidget(covariant ReportInteractionPhoto old) {
    super.didUpdateWidget(old);

    if (old.path != widget.path ||
        old.inlinePhoto != widget.inlinePhoto) {
      _loading = _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<AppUser?>(
      valueListenable: AuthService.account,
      builder: (context, user, _) {
        if (user?.id != _openedFor) {
          return const Text('Sign in again to view this photo.');
        }

        return FutureBuilder<Uint8List>(
          future: _loading,
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return const SizedBox(
                height: 160,
                child: Center(
                  child: CircularProgressIndicator(),
                ),
              );
            }

            if (snapshot.hasError || snapshot.data == null) {
              return TextButton.icon(
                onPressed: () {
                  setState(() => _loading = _load());
                },
                icon: const Icon(Icons.refresh),
                label: const Text('Retry attachment'),
              );
            }

            return Image.memory(
              snapshot.data!,
              height: 180,
              width: double.infinity,
              fit: BoxFit.contain,
              cacheWidth: 1200,
              errorBuilder: (context, error, stack) {
                return const Text(
                  'This photo could not be displayed.',
                );
              },
            );
          },
        );
      },
    );
  }
}
''',

  'lib/screens/shared_report_interaction_screen.dart': r'''
import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as sb;

import '../models/report.dart';
import '../models/work_order.dart';
import '../services/auth_service.dart';
import '../services/report_interaction_service.dart';
import '../services/report_photo_service.dart';
import '../services/report_store.dart';
import '../services/work_order_service.dart';
import '../widgets/common.dart';
import '../widgets/report_tile.dart';
import '../widgets/report_interaction_photo.dart';

class SharedReportInteractionScreen extends StatefulWidget {
  const SharedReportInteractionScreen({
    super.key,
    required this.reportId,
    this.openAction,
  });

  final String reportId;
  final String? openAction;

  @override
  State<SharedReportInteractionScreen> createState() =>
      _SharedReportInteractionScreenState();
}

class _SharedReportInteractionScreenState
    extends State<SharedReportInteractionScreen> {
  final _store = ReportStore.instance;
  final _openedFor = AuthService.current?.id;

  Map<String, dynamic>? _record;
  WorkOrder? _order;
  ReportInteractionRequest? _pending;

  bool _reading = false;
  bool _saving = false;
  bool _autoOpened = false;
  String? _error;

  bool get _locked => _saving || _pending != null;

  bool get _management =>
      AuthService.current?.role == UserRole.management;

  List<Map<String, dynamic>> _rows(dynamic value) => [
    for (final x in value as List? ?? const [])
      Map<String, dynamic>.from(x as Map),
  ];

  bool get _canQuestion =>
      _record?['work_order_id'] == null &&
      ['submitted', 'underReview', 'needsInfo']
          .contains(_record?['status']);

  bool get _canReply =>
      _record?['status'] == 'needsInfo' &&
      _rows(_record?['clarification_messages']).isNotEmpty &&
      _rows(_record?['clarification_messages'])
              .last['fromCoordinator'] ==
          true;

  bool get _canFeedback {
    final submission = _order?.latestSubmission;

    return _record?['status'] == 'resolved' &&
        _order?.status == WorkOrderStatus.resolved &&
        submission != null &&
        _order!.inspections.any(
          (x) =>
              x.submissionNumber == submission.number &&
              x.decision == InspectionDecision.approved,
        ) &&
        !_rows(_record?['repair_feedback']).any(
          (x) =>
              x['workOrderId'] == _order!.id &&
              x['submissionNumber'] == submission.number,
        );
  }

  @override
  void initState() {
    super.initState();
    _store.sharedReports.addListener(_feedChanged);
    unawaited(_load());
  }

  @override
  void dispose() {
    _store.sharedReports.removeListener(_feedChanged);
    super.dispose();
  }

  void _feedChanged() {
    final known =
        _store.sharedReports.versionFor(widget.reportId) ?? 0;

    if (mounted &&
        known >
            ((_record?['version'] as num?)?.toInt() ?? 0)) {
      unawaited(_load(quiet: true));
    }
  }

  Future<void> _load({bool quiet = false}) async {
    if (_reading || AuthService.current?.id != _openedFor) {
      return;
    }

    setState(() {
      _reading = true;
      if (!quiet) _error = null;
    });

    try {
      final row = await ReportInteractionService.fetchReport(
        widget.reportId,
      );

      final orderRow =
          await ReportInteractionService.fetchOrder(
        row['work_order_id'] as String?,
      );

      if (!mounted || AuthService.current?.id != _openedFor) {
        return;
      }

      if ((row['version'] as num) >=
          ((_record?['version'] as num?) ?? 0)) {
        setState(() {
          _record = row;
          _order = orderRow == null
              ? null
              : WorkOrderService.decodeOrder(orderRow);
        });
      }

      if (!_autoOpened && widget.openAction != null) {
        _autoOpened = true;

        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            _compose(
              ReportInteractionAction.values.byName(
                widget.openAction!,
              ),
            );
          }
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = 'Could not load report: $error';
        });
      }
    } finally {
      if (mounted) {
        setState(() => _reading = false);
      }
    }
  }

  void _message(String text) {
    if (!mounted) return;

    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(text)),
      );
  }

  Future<void> _compose(
    ReportInteractionAction action,
  ) async {
    if (_locked || _record == null) return;

    if ((action == ReportInteractionAction.question &&
            !_canQuestion) ||
        (action == ReportInteractionAction.reply &&
            !_canReply) ||
        (action == ReportInteractionAction.feedback &&
            !_canFeedback)) {
      _message(
        'This action is unavailable in the current report status.',
      );
      return;
    }

    final messages = _rows(
      _record!['clarification_messages'],
    );

    final requiredPhoto =
        action == ReportInteractionAction.reply &&
        messages.isNotEmpty &&
        messages.last['photoRequested'] == true;

    final version = (_record!['version'] as num).toInt();

    final draft = await showDialog<_InteractionDraft>(
      context: context,
      builder: (_) => _InteractionDialog(
        action: action,
        requiredPhoto: requiredPhoto,
      ),
    );

    if (!mounted || draft == null) return;

    try {
      final uid = AuthService.current?.id;

      if (uid == null || uid != _openedFor) {
        throw StateError('Sign in again.');
      }

      _pending = ReportInteractionRequest(
        userId: uid,
        reportId: widget.reportId,
        expectedVersion: version,
        action: action,
        text: draft.text,
        requestPhoto: draft.requestPhoto,
        outcome: draft.outcome,
        photoBytes: draft.photo,
        workOrderId:
            action == ReportInteractionAction.feedback
            ? _order?.id
            : null,
        submissionNumber:
            action == ReportInteractionAction.feedback
            ? _order?.latestSubmission?.number
            : null,
      );

      await _savePending();
    } catch (error) {
      _message('$error');
    }
  }

  Future<void> _review(
    Map<String, dynamic> feedback,
  ) async {
    if (_locked || _record == null) return;

    final uid = AuthService.current?.id;
    if (uid == null || uid != _openedFor) return;

    _pending = ReportInteractionRequest(
      userId: uid,
      reportId: widget.reportId,
      expectedVersion: (_record!['version'] as num).toInt(),
      action: ReportInteractionAction.reviewFeedback,
      workOrderId: feedback['workOrderId'] as String,
      submissionNumber:
          (feedback['submissionNumber'] as num).toInt(),
    );

    await _savePending();
  }

  Future<void> _savePending() async {
    final request = _pending;
    if (_saving || request == null) return;

    setState(() {
      _saving = true;
      _error = null;
    });

    try {
      final saved =
          await _store.saveSharedReportInteraction(request);

      if (!mounted) return;

      setState(() {
        if ((saved['version'] as num) >=
            ((_record?['version'] as num?) ?? 0)) {
          _record = saved;
        }
        _pending = null;
      });

      _message('Saved successfully.');
      unawaited(_load(quiet: true));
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
          if (rejected) _pending = null;
          _error = 'Supabase ${error.code}: ${error.message}';
        });
      }

      if (rejected) {
        unawaited(_load(quiet: true));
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
              'Could not confirm this update. '
              'Use Retry update.\n$error';
        });
      }
    } finally {
      if (mounted) {
        setState(() => _saving = false);
      }
    }
  }

  String _stamp(dynamic value) {
    if (value == null) return 'Earlier note';

    final date = DateTime.parse(value as String)
        .toUtc()
        .add(const Duration(hours: 8));

    return '${formatDate(date)} · '
        '${date.hour.toString().padLeft(2, '0')}:'
        '${date.minute.toString().padLeft(2, '0')}';
  }

  Widget _card(List<Widget> children) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: AppCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: children,
        ),
      ),
    );
  }

  Widget _attachment(Map<String, dynamic> x) {
    return ReportInteractionPhoto(
      key: ValueKey(
        x['photoPath'] ?? x['requestId'] ?? x['photo'],
      ),
      path: x['photoPath'] as String?,
      inlinePhoto: x['photo'] as String?,
    );
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_saving,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Report Details & Messages'),
          actions: [
            IconButton(
              onPressed: _reading || _saving
                  ? null
                  : () => _load(),
              tooltip: 'Refresh report',
              icon: const Icon(Icons.refresh),
            ),
          ],
        ),
        body: ValueListenableBuilder<AppUser?>(
          valueListenable: AuthService.account,
          builder: (context, user, _) {
            if (user?.id != _openedFor) {
              return const Center(
                child: Text(
                  'Sign in again to view this report.',
                ),
              );
            }

            final r = _record;

            if (r == null) {
              return Center(
                child: _error == null
                    ? const CircularProgressIndicator()
                    : Text(_error!),
              );
            }

            final messages = _rows(
              r['clarification_messages'],
            );
            final feedback = _rows(r['repair_feedback']);

            return Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  maxWidth: 850,
                ),
                child: ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            widget.reportId,
                            style: Theme.of(context)
                                .textTheme
                                .headlineSmall,
                          ),
                        ),
                        ReportStatusChip(
                          ReportStatus.values.byName(
                            r['status'] as String,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    _card([
                      Text(
                        '${r['category']} · '
                        '${r['building']} Room ${r['room']}',
                      ),
                      const SizedBox(height: 8),
                      Text(r['description'] as String),
                      Text('Equipment: ${r['equipment_id']}'),
                      Text('Impact: ${r['impact']}'),
                      Text(
                        'Submitted: ${_stamp(r['created_at'])}',
                      ),
                    ]),

                    if (_error != null)
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          vertical: 12,
                        ),
                        child: Text(
                          _error!,
                          style: TextStyle(
                            color: Theme.of(context)
                                .colorScheme
                                .error,
                          ),
                        ),
                      ),

                    if (_saving)
                      const LinearProgressIndicator(),

                    if (_pending != null)
                      FilledButton.icon(
                        onPressed:
                            _saving ? null : _savePending,
                        icon: const Icon(Icons.refresh),
                        label: const Text('Retry update'),
                      ),

                    if (_management && _canQuestion)
                      OutlinedButton.icon(
                        onPressed: _locked
                            ? null
                            : () => _compose(
                                ReportInteractionAction.question,
                              ),
                        icon: const Icon(
                          Icons.chat_bubble_outline,
                        ),
                        label: const Text(
                          'Request More Information',
                        ),
                      ),

                    if (user?.role == UserRole.reporter &&
                        _canReply)
                      FilledButton.icon(
                        onPressed: _locked
                            ? null
                            : () => _compose(
                                ReportInteractionAction.reply,
                              ),
                        icon: const Icon(Icons.reply),
                        label: const Text(
                          'Provide More Information',
                        ),
                      ),

                    if (user?.role == UserRole.reporter &&
                        _canFeedback)
                      FilledButton.icon(
                        onPressed: _locked
                            ? null
                            : () => _compose(
                                ReportInteractionAction.feedback,
                              ),
                        icon: const Icon(
                          Icons.rate_review_outlined,
                        ),
                        label: const Text('Review Repair'),
                      ),

                    const SectionTitle(
                      'Clarification history',
                    ),

                    if (messages.isEmpty)
                      _card([
                        const Text(
                          'No clarification messages yet.',
                        ),
                      ]),

                    for (final x in messages)
                      _card([
                        Text(
                          x['fromCoordinator'] == true
                              ? 'Coordinator'
                              : 'Reporter',
                          style: const TextStyle(
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        Text(_stamp(x['sentAt'])),
                        Text(x['text'] as String),
                        if (x['photoRequested'] == true)
                          const Text(
                            'Equipment photo requested',
                          ),
                        if (x['photoPath'] != null ||
                            x['photo'] != null)
                          _attachment(x),
                      ]),

                    const SectionTitle('Repair feedback'),

                    if (feedback.isEmpty)
                      _card([
                        const Text('No repair feedback yet.'),
                      ]),

                    for (final x in feedback)
                      _card([
                        Text(
                          x['outcome'] == 'works'
                              ? 'Yes, It Works'
                              : 'Still Not Working',
                          style: const TextStyle(
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        Text(
                          (x['comment'] as String).isEmpty
                              ? 'No comment provided.'
                              : x['comment'] as String,
                        ),
                        Text(
                          '${x['submittedBy']} · '
                          '${_stamp(x['submittedAt'])}',
                        ),
                        if (x['photoPath'] != null ||
                            x['photo'] != null)
                          _attachment(x),
                        if (x['reviewedAt'] != null)
                          Text(
                            'Reviewed by ${x['reviewedBy']} · '
                            '${_stamp(x['reviewedAt'])}',
                          )
                        else if (
                            x['outcome'] ==
                                'stillNotWorking' &&
                            _management)
                          FilledButton(
                            onPressed: _locked
                                ? null
                                : () => _review(x),
                            child: const Text(
                              'Mark as reviewed',
                            ),
                          )
                        else if (
                            x['outcome'] ==
                                'stillNotWorking')
                          const Text(
                            'Waiting for coordinator review.',
                          ),
                      ]),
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

class _InteractionDraft {
  _InteractionDraft(
    this.text,
    this.requestPhoto,
    this.outcome,
    this.photo,
  );

  final String text;
  final bool requestPhoto;
  final RepairFeedbackOutcome? outcome;
  final Uint8List? photo;
}

class _InteractionDialog extends StatefulWidget {
  const _InteractionDialog({
    required this.action,
    required this.requiredPhoto,
  });

  final ReportInteractionAction action;
  final bool requiredPhoto;

  @override
  State<_InteractionDialog> createState() =>
      _InteractionDialogState();
}

class _InteractionDialogState
    extends State<_InteractionDialog> {
  final _form = GlobalKey<FormState>();
  final _text = TextEditingController();

  bool _requestPhoto = false;
  bool _picking = false;
  Uint8List? _photo;
  String? _photoError;

  RepairFeedbackOutcome _outcome =
      RepairFeedbackOutcome.works;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _pickPhoto() async {
    if (_picking) return;

    setState(() {
      _picking = true;
      _photoError = null;
    });

    try {
      final file = await openFile(
        acceptedTypeGroups: [
          const XTypeGroup(
            label: 'Images',
            extensions: ['jpg', 'jpeg', 'png'],
            mimeTypes: ['image/jpeg', 'image/png'],
          ),
        ],
      );

      if (file == null || !mounted) return;

      if (await file.length() > ReportPhoto.maxBytes) {
        throw ArgumentError(
          'Choose a photo up to 5 MB.',
        );
      }

      final photo = ReportPhoto.fromBytes(
        await file.readAsBytes(),
        file.name,
      );

      final bytes = photo.bytes;
      final codec = await ui.instantiateImageCodec(bytes);

      try {
        final frame = await codec.getNextFrame();
        frame.image.dispose();
      } finally {
        codec.dispose();
      }

      if (mounted) {
        setState(() => _photo = bytes);
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _photoError = 'Could not open the photo: $error';
        });
      }
    } finally {
      if (mounted) {
        setState(() => _picking = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final question =
        widget.action == ReportInteractionAction.question;
    final feedback =
        widget.action == ReportInteractionAction.feedback;

    return AlertDialog(
      title: Text(
        question
            ? 'Request More Information'
            : feedback
            ? 'Review Repair'
            : 'Provide More Information',
      ),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: Form(
            key: _form,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (feedback)
                  Wrap(
                    spacing: 8,
                    children: [
                      for (final outcome
                          in RepairFeedbackOutcome.values)
                        ChoiceChip(
                          label: Text(
                            outcome ==
                                    RepairFeedbackOutcome.works
                                ? 'Yes, It Works'
                                : 'Still Not Working',
                          ),
                          selected: _outcome == outcome,
                          onSelected: (_) {
                            setState(() => _outcome = outcome);
                          },
                        ),
                    ],
                  ),

                TextFormField(
                  controller: _text,
                  minLines: 3,
                  maxLines: 6,
                  maxLength: question ? 500 : 1000,
                  decoration: InputDecoration(
                    labelText: question
                        ? 'Question *'
                        : feedback
                        ? 'Comment'
                        : 'Your reply *',
                  ),
                  validator: (value) {
                    final needsText =
                        !feedback ||
                        _outcome ==
                            RepairFeedbackOutcome.stillNotWorking;

                    return needsText &&
                            (value ?? '').trim().isEmpty
                        ? 'Enter the required information.'
                        : null;
                  },
                ),

                if (question)
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Ask for a photo'),
                    value: _requestPhoto,
                    onChanged: (value) {
                      setState(() {
                        _requestPhoto = value ?? false;
                      });
                    },
                  )
                else ...[
                  Text(
                    widget.requiredPhoto
                        ? 'Photo required · JPG/PNG · up to 5 MB'
                        : 'Optional photo · JPG/PNG · up to 5 MB',
                  ),
                  OutlinedButton.icon(
                    onPressed: _picking ? null : _pickPhoto,
                    icon: const Icon(Icons.photo_outlined),
                    label: Text(
                      _picking
                          ? 'Checking photo…'
                          : _photo == null
                          ? 'Upload Image'
                          : 'Replace Image',
                    ),
                  ),
                  if (_photo != null) ...[
                    Image.memory(
                      _photo!,
                      height: 160,
                      fit: BoxFit.contain,
                    ),
                    TextButton(
                      onPressed: _picking
                          ? null
                          : () {
                              setState(() => _photo = null);
                            },
                      child: const Text('Remove photo'),
                    ),
                  ],
                  if (_photoError != null)
                    Text(
                      _photoError!,
                      style: TextStyle(
                        color: Theme.of(context)
                            .colorScheme
                            .error,
                      ),
                    ),
                ],
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _picking
              ? null
              : () {
                  if (!_form.currentState!.validate()) return;

                  if (widget.requiredPhoto && _photo == null) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        content: Text(
                          'Attach the requested photo.',
                        ),
                      ),
                    );
                    return;
                  }

                  Navigator.pop(
                    context,
                    _InteractionDraft(
                      _text.text,
                      _requestPhoto,
                      feedback ? _outcome : null,
                      _photo,
                    ),
                  );
                },
          child: const Text('Send'),
        ),
      ],
    );
  }
}

Future<void> reviewSharedReportFeedback(
  BuildContext context,
  Report report,
  RepairFeedback feedback,
) async {
  try {
    final store = ReportStore.instance;
    final uid = AuthService.current?.id;
    final version =
        store.sharedReports.versionFor(report.id);

    if (uid == null || version == null) {
      throw StateError(
        'Refresh the report and sign in as management.',
      );
    }

    await store.saveSharedReportInteraction(
      ReportInteractionRequest(
        userId: uid,
        reportId: report.id,
        expectedVersion: version,
        action: ReportInteractionAction.reviewFeedback,
        workOrderId: feedback.workOrderId,
        submissionNumber: feedback.submissionNumber,
      ),
    );

    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Repair feedback marked as reviewed.',
          ),
        ),
      );
    }
  } catch (error) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('$error')),
      );
    }
  }
}
''',
};

const marker = '// MYREPAIR_SHARED_INTERACTIONS_V1';

String addImport(String s, String uri) {
  return s.contains("import '$uri';")
      ? s
      : "import '$uri';\n$s";
}

String after(String s, String pattern, String code) {
  final matches = RegExp(
    pattern,
    multiLine: true,
  ).allMatches(s).toList();

  if (matches.length != 1) {
    throw StateError(
      'Cannot identify one code location: $pattern',
    );
  }

  final end = matches.single.end;
  return s.substring(0, end) + code + s.substring(end);
}

void main() {
  final paths = [
    'lib/services/report_store.dart',
    'lib/screens/management_report_screen.dart',
    'lib/screens/reporter_report_details.dart',
    'lib/screens/provide_more_information_screen.dart',
    'lib/screens/review_repair_screen.dart',
  ];

  final edits = <String, String>{};

  for (final path in paths) {
    if (!File(path).existsSync()) {
      throw StateError('Missing project file: $path');
    }

    var s = File(path).readAsStringSync();

    if (s.contains(marker)) continue;

    if (path.endsWith('/report_store.dart')) {
      s = addImport(s, 'report_interaction_service.dart');

      if (!s.contains('saveSharedReportInteraction(')) {
        s = after(
          s,
          r'class\s+ReportStore\s+extends\s+ChangeNotifier\s*\{',
          '''
  Future<Map<String, dynamic>> saveSharedReportInteraction(
    ReportInteractionRequest request,
  ) async {
    final saved = await ReportInteractionService.save(request);
    sharedReports.acceptSavedReview(saved.row);
    unawaited(refreshSharedData());
    return saved.row;
  }
''',
        );
      }
    } else {
      s = addImport(
        s,
        'shared_report_interaction_screen.dart',
      );

      const button = '''
        if (ReportStore.instance.usesSharedReports)
          OutlinedButton.icon(
            onPressed: () => Navigator.of(context).push<void>(
              MaterialPageRoute<void>(
                builder: (_) => SharedReportInteractionScreen(
                  reportId: report.id,
                ),
              ),
            ),
            icon: const Icon(Icons.forum_outlined),
            label: const Text('Messages and feedback'),
          ),
''';

      if (path.endsWith('/management_report_screen.dart')) {
        s = after(
          s,
          r'Future<void>\s+_requestInformation\s*\(\s*Report\s+report\s*,?\s*\)\s+async\s*\{',
          '''
    if (ReportStore.instance.usesSharedReports) {
      await Navigator.of(context).push<void>(
        MaterialPageRoute<void>(
          builder: (_) => SharedReportInteractionScreen(
            reportId: report.id,
            openAction: 'question',
          ),
        ),
      );
      return;
    }
''',
        );

        s = after(
          s,
          r'(?:void|Future<void>)\s+_reviewFeedback\s*\(\s*Report\s+report\s*,\s*RepairFeedback\s+feedback\s*,?\s*\)\s*(?:async\s*)?\{',
          '''
    if (ReportStore.instance.usesSharedReports) {
      reviewSharedReportFeedback(context, report, feedback);
      return;
    }
''',
        );

        s = after(
          s,
          r'_ReportOverview\s*\(\s*report\s*:\s*report\s*,?\s*\)\s*,',
          button,
        );
      } else if (
      path.endsWith('/reporter_report_details.dart')) {
        s = after(
          s,
          r'\bListView\s*\([\s\S]*?\bchildren\s*:\s*\[',
          button,
        );
      } else {
        final action =
        path.endsWith('/review_repair_screen.dart')
            ? 'feedback'
            : 'reply';

        final pattern = RegExp(
          r'Widget\s+build\s*\(\s*BuildContext\s+context\s*\)\s*\{',
        );

        final match = pattern.firstMatch(s);

        if (match == null) {
          throw StateError(
            'Cannot find the screen build method: $path',
          );
        }

        final guard =
            '\n    if (ReportStore.instance.usesSharedReports) {\n'
            "      return SharedReportInteractionScreen(reportId: widget.reportId, openAction: '$action');\n    }\n";

        s = s.substring(0, match.end) +
            guard +
            s.substring(match.end);
      }
    }

    edits[path] = '$marker\n$s';
  }

  final writes = <String, String>{...edits};

  for (final entry in generatedFiles.entries) {
    if (edits.isNotEmpty ||
        !File(entry.key).existsSync()) {
      writes[entry.key] = entry.value;
    }
  }

  if (writes.isEmpty) {
    stdout.writeln(
      'Report interactions are already connected.',
    );
    return;
  }

  final staging = Directory.systemTemp.createTempSync(
    'myrepair-interactions-check-',
  );

  try {
    final stagedPaths = <String>[];

    for (final entry in writes.entries) {
      final file = File('${staging.path}/${entry.key}');
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(entry.value);
      stagedPaths.add(file.path);
    }

    final check = Process.runSync(
      Platform.resolvedExecutable,
      ['format', '--output=none', ...stagedPaths],
    );

    if (check.exitCode != 0) {
      throw StateError(
        'The modified code could not be parsed. '
            'No project files were changed.\n${check.stderr}',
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
    'myrepair-interactions-backup-',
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
    'Clarification and feedback connected. '
        'Backup: ${backup.path}',
  );
}