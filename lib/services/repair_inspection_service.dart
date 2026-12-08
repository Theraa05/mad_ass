// MYREPAIR_PREVENTIVE_V1
import 'work_order_report_link.dart';

import 'package:uuid/uuid.dart';

import '../models/work_order.dart';
import 'auth_service.dart';
import 'backend_service.dart';
import 'work_order_service.dart';

class RepairInspectionRequest {
  RepairInspectionRequest({
    required this.userId,
    required String workOrderId,
    required this.submissionNumber,
    required this.expectedVersion,
    required this.decision,
    required String note,
    required this.equipmentChecked,
    required this.workingPassed,
    required this.photoReviewed,
  }) : workOrderId = workOrderId.trim(),
       note = note.trim(),
       requestId = const Uuid().v4() {
    if (this.workOrderId.isEmpty ||
        this.workOrderId.length > 100 ||
        submissionNumber < 1 ||
        expectedVersion < 1 ||
        this.note.isEmpty ||
        this.note.length > 1000) {
      throw ArgumentError('Enter an inspection note of 1–1000 characters.');
    }

    if (decision == InspectionDecision.approved &&
        (!equipmentChecked || !workingPassed || !photoReviewed)) {
      throw ArgumentError(
        'Confirm all three inspection checks before approval.',
      );
    }
  }

  final String userId;
  final String workOrderId;
  final String note;
  final String requestId;

  final int submissionNumber;
  final int expectedVersion;

  final InspectionDecision decision;

  final bool equipmentChecked;
  final bool workingPassed;
  final bool photoReviewed;

  Map<String, dynamic> get parameters => {
    'p_work_order_id': workOrderId,
    'p_submission_number': submissionNumber,
    'p_decision': decision.name,
    'p_note': note,
    'p_correct_equipment_checked': equipmentChecked,
    'p_working_test_passed': workingPassed,
    'p_photo_reviewed': photoReviewed,
    'p_expected_version': expectedVersion,
    'p_request_id': requestId,
  };
}

class SavedRepairInspection {
  SavedRepairInspection(this.orderRow, this.reportRow, this.order);

  final Map<String, dynamic> orderRow;
  final Map<String, dynamic> reportRow;
  final WorkOrder order;
}

class RepairInspectionService {
  static void _check(String userId) {
    if (AuthService.current?.id != userId ||
        AuthService.current?.role != UserRole.management ||
        BackendService.client.auth.currentUser?.id != userId) {
      throw StateError('Sign in as management before inspecting this repair.');
    }
  }

  static Future<SavedRepairInspection> save(
    RepairInspectionRequest request,
  ) async {
    _check(request.userId);

    final raw = await BackendService.client
        .rpc('inspect_repair_completion', params: request.parameters)
        .timeout(const Duration(seconds: 30));

    _check(request.userId);

    final result = Map<String, dynamic>.from(raw as Map);

    final order = Map<String, dynamic>.from(result['work_order'] as Map);

    final report = Map<String, dynamic>.from(
      (result['report'] ?? const {}) as Map,
    );

    final matches = (order['inspections'] as List)
        .cast<Map>()
        .where((x) => x['requestId'] == request.requestId)
        .toList();

    final version = order['version'];

    if (result['request_id'] != request.requestId ||
        order['id'] != request.workOrderId ||
        version is! num ||
        version < request.expectedVersion + 1 ||
        !matchesWorkOrderReport(order, report) ||
        matches.length != 1 ||
        matches.single['submissionNumber'] != request.submissionNumber ||
        matches.single['decision'] != request.decision.name ||
        matches.single['note'] != request.note ||
        matches.single['correctEquipmentChecked'] != request.equipmentChecked ||
        matches.single['workingTestPassed'] != request.workingPassed ||
        matches.single['photoReviewed'] != request.photoReviewed) {
      throw const FormatException(
        'The saved inspection does not match this request.',
      );
    }

    return SavedRepairInspection(
      order,
      report,
      WorkOrderService.decodeOrder(order),
    );
  }
}
