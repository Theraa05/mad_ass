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
  static void _check(String userId) => ReportPhotoService.checkAccount(userId);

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
        .rpc('apply_report_interaction', params: request.parameters)
        .timeout(const Duration(seconds: 30));

    check();

    final result = Map<String, dynamic>.from(raw as Map);
    final row = Map<String, dynamic>.from(result['report'] as Map);
    final version = row['version'];

    final minimum =
        request.expectedVersion +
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
