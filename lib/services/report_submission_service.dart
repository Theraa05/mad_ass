// MYREPAIR_AUTOSAVE_V1
// MYREPAIR_LOCATION_V1
import 'package:uuid/uuid.dart';

import '../models/report.dart';
import 'backend_service.dart';
import 'report_location.dart';
import 'report_persistence.dart';
import 'report_photo_service.dart';

class ReportSubmissionRequest {
  ReportSubmissionRequest({
    required this.userId,
    required String category,
    required String equipmentId,
    required String building,
    required String room,
    required String description,
    required String impact,
    required Urgency urgency,
    this.photo,
    this.location,
    String? requestId,
  }) : parameters = _makeParameters(
         userId,
         category,
         equipmentId,
         building,
         room,
         description,
         impact,
         urgency,
         photo, location, requestId, );

  final String userId;
  final ReportPhoto? photo;
  final ReportLocation? location;
  final Map<String, dynamic> parameters;

  static Map<String, dynamic> _makeParameters(
    String userId,
    String category,
    String equipmentId,
    String building,
    String room,
    String description,
    String impact,
    Urgency urgency,
    ReportPhoto? photo,
    ReportLocation? location, String? restoredRequestId, ) {
    final requestId = restoredRequestId ?? const Uuid().v4();
    if (!RegExp(r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$').hasMatch(requestId)) {
      throw ArgumentError('Invalid saved submission reference.');
    }

    return Map.unmodifiable({
      'p_request_id': requestId,
      'p_category': category.trim(),
      'p_equipment_id': equipmentId.trim(),
      'p_building': building.trim(),
      'p_room': room.trim(),
      'p_description': description.trim(),
      'p_impact': impact.trim(),
      'p_urgency': urgency.name,
      ...?location?.parameters,
      'p_photo_path': photo == null
          ? null
          : '$userId/$requestId.${photo.extension}',
    });
  }
}

class ReportSubmissionService {
  static Future<Report> submit(ReportSubmissionRequest request) async {
    ReportPhotoService.checkAccount(request.userId);

    final parameters = request.parameters;

    for (final key in ['p_category', 'p_building', 'p_room']) {
      final text = parameters[key] as String;

      if (text.isEmpty || text.length > 100) {
        throw ArgumentError(
          'Return to the details page and check '
          'the category and location.',
        );
      }
    }

    final description = parameters['p_description'] as String;
    final impact = parameters['p_impact'] as String;

    if (description.isEmpty ||
        description.length > 2000 ||
        impact.isEmpty ||
        impact.length > 2000 ||
        (parameters['p_equipment_id'] as String).length > 100) {
      throw ArgumentError(
        'Use 1-2000 characters for the description and impact.',
      );
    }

    final photo = request.photo;

    if (photo != null) {
      await ReportPhotoService.upload(
        request.userId,
        parameters['p_photo_path'] as String,
        photo,
      );
    }

    ReportPhotoService.checkAccount(request.userId);

    final response = await BackendService.client
        .rpc('submit_report_with_location', params: parameters)
        .timeout(const Duration(seconds: 25));

    ReportPhotoService.checkAccount(request.userId);

    final row = Map<String, dynamic>.from(response as Map);
    final savedLocation = ReportLocation.fromRow(row);

    final wrongLocation = request.location == null
        ? savedLocation != null
        : !request.location!.sameAs(savedLocation);

    if (wrongLocation ||
        row['reporter_id'] != request.userId ||
        row['client_request_id'] != parameters['p_request_id'] ||
        row['initial_photo_path'] != parameters['p_photo_path'] ||
        row['has_photo'] != (photo != null)) {
      throw const FormatException(
        'The saved report does not match this submission.',
      );
    }

    return decodeReport(row);
  }

  static Report decodeReport(Map<String, dynamic> row) =>
      RepairSnapshotCodec.readReport({
        'id': row['id'],
        'category': row['category'],
        'equipmentId': row['equipment_id'],
        'building': row['building'],
        'room': row['room'],
        'description': row['description'],
        'impact': row['impact'],
        'urgency': row['urgency'],
        'hasPhoto': row['has_photo'],
        'reporterEmail': row['reporter_email'],
        'createdAt': row['created_at'],
        'status': row['status'],
        'managerNote': row['manager_note'],
        'updatedAt': row['updated_at'],
        'notifiedAt': row['notified_at'],
        'coordinatorPriority': row['coordinator_priority'],
        'estimatedMinutes': row['estimated_minutes'],
        'reviewedBy': row['reviewed_by'],
        'reviewedAt': row['reviewed_at'],
        'workOrderId': row['work_order_id'],
        'clarificationMessages': row['clarification_messages'],
        'repairFeedback': row['repair_feedback'],
      });
}
