import 'package:uuid/uuid.dart';

import '../models/report.dart';
import 'auth_service.dart';
import 'backend_service.dart';
import 'report_submission_service.dart';

class ReportReviewRequest {
  ReportReviewRequest({
    required this.userId,
    required this.reportId,
    required this.priority,
    required this.estimatedMinutes,
    required this.expectedVersion,
  }) : requestId = const Uuid().v4();

  final String userId;
  final String reportId;
  final Urgency priority;
  final int estimatedMinutes;
  final int expectedVersion;
  final String requestId;

  bool matches(
    String user,
    String report,
    Urgency value,
    int minutes,
    int version,
  ) {
    return userId == user &&
        reportId == report &&
        priority == value &&
        estimatedMinutes == minutes &&
        expectedVersion == version;
  }
}

class SavedReportReview {
  SavedReportReview(Map<String, dynamic> value)
    : row = Map.unmodifiable(value),
      report = ReportSubmissionService.decodeReport(value),
      version = (value['version'] as num).toInt();

  final Map<String, dynamic> row;
  final Report report;
  final int version;
}

class ReportReviewService {
  static void _checkAccount(String userId) {
    final user = AuthService.current;

    if (user?.id != userId ||
        user?.role != UserRole.management ||
        BackendService.client.auth.currentUser?.id != userId) {
      throw StateError('Sign in with your coordinator account before saving.');
    }
  }

  static Future<SavedReportReview> save(ReportReviewRequest request) async {
    _checkAccount(request.userId);

    final response = await BackendService.client
        .rpc(
          'save_report_review',
          params: {
            'p_report_id': request.reportId,
            'p_priority': request.priority.name,
            'p_estimated_minutes': request.estimatedMinutes,
            'p_expected_version': request.expectedVersion,
            'p_request_id': request.requestId,
          },
        )
        .timeout(const Duration(seconds: 25));

    _checkAccount(request.userId);

    final row = Map<String, dynamic>.from(response as Map);
    final version = row['version'];

    if (row['id'] != request.reportId ||
        row['review_request_id'] != request.requestId ||
        row['review_request_actor'] != request.userId ||
        row['coordinator_priority'] != request.priority.name ||
        row['estimated_minutes'] != request.estimatedMinutes ||
        version is! num ||
        version < request.expectedVersion + 1) {
      throw const FormatException(
        'The review response does not match the request.',
      );
    }

    return SavedReportReview(row);
  }
}
