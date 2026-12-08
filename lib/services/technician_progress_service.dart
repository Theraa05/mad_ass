// MYREPAIR_PREVENTIVE_V1
import 'work_order_report_link.dart';

import 'package:uuid/uuid.dart';

import '../models/work_order.dart';
import 'auth_service.dart';
import 'backend_service.dart';
import 'work_order_service.dart';

enum TechnicianProgressAction { start, progress, hold, resume, overrun }

class TechnicianProgressRequest {
  TechnicianProgressRequest({
    required this.userId,
    required this.technicianId,
    required String workOrderId,
    required this.action,
    required this.expectedVersion,
    String note = '',
  }) : workOrderId = workOrderId.trim(),
       note = note.trim(),
       requestId = const Uuid().v4() {
    if (this.workOrderId.isEmpty ||
        this.workOrderId.length > 100 ||
        expectedVersion < 1 ||
        (action == TechnicianProgressAction.start && this.note.isNotEmpty) ||
        (action != TechnicianProgressAction.start &&
            (this.note.isEmpty || this.note.length > 1000))) {
      throw ArgumentError('Enter a valid job and a note of 1-1000 characters.');
    }
  }

  final String userId;
  final String technicianId;
  final String workOrderId;
  final TechnicianProgressAction action;
  final int expectedVersion;
  final String note;
  final String requestId;

  Map<String, dynamic> get parameters => {
    'p_work_order_id': workOrderId,
    'p_action': action.name,
    'p_note': note,
    'p_expected_version': expectedVersion,
    'p_request_id': requestId,
  };
}

class SavedTechnicianProgress {
  SavedTechnicianProgress(this.orderRow, this.reportRow, this.order);

  final Map<String, dynamic> orderRow;
  final Map<String, dynamic> reportRow;
  final WorkOrder order;
}

class TechnicianProgressService {
  static void _check(TechnicianProgressRequest request) {
    final user = AuthService.current;

    if (user?.id != request.userId ||
        user?.role != UserRole.technician ||
        user?.technicianId != request.technicianId ||
        BackendService.client.auth.currentUser?.id != request.userId) {
      throw StateError(
        'Sign in as the assigned technician before updating this job.',
      );
    }
  }

  static Future<SavedTechnicianProgress> save(
    TechnicianProgressRequest request,
  ) async {
    _check(request);

    final raw = await BackendService.client
        .rpc('update_technician_progress', params: request.parameters)
        .timeout(const Duration(seconds: 25));

    _check(request);

    final result = Map<String, dynamic>.from(raw as Map);
    final order = Map<String, dynamic>.from(result['work_order'] as Map);
    final report = Map<String, dynamic>.from(
      (result['report'] ?? const {}) as Map,
    );

    final version = order['version'];

    if (result['request_id'] != request.requestId ||
        order['id'] != request.workOrderId ||
        order['technician_id'] != request.technicianId ||
        version is! num ||
        version < request.expectedVersion + 1 ||
        !matchesWorkOrderReport(order, report)) {
      throw const FormatException(
        'The saved update does not match this work order.',
      );
    }

    return SavedTechnicianProgress(
      order,
      report,
      WorkOrderService.decodeOrder(order),
    );
  }
}
