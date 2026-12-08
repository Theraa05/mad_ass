// MYREPAIR_PREVENTIVE_V1
import 'work_order_report_link.dart';

import 'dart:convert';

import 'package:uuid/uuid.dart';

import '../models/work_order.dart';
import 'auth_service.dart';
import 'backend_service.dart';
import 'work_order_service.dart';

class SharedReschedulePlan {
  SharedReschedulePlan._(this.userId, Map<String, dynamic> row)
    : _json = jsonEncode(row);

  final String userId;
  final String _json;

  Map<String, dynamic> get data => jsonDecode(_json) as Map<String, dynamic>;

  String get workOrderId => data['work_order_id'] as String;

  List<RepairBlock> get blocks => RescheduleService.blocks(data['blocks']);
}

class SharedRescheduleRequest {
  SharedRescheduleRequest(this.plan, String reason)
    : reason = reason.trim(),
      requestId = const Uuid().v4() {
    if (this.reason.isEmpty || this.reason.length > 500) {
      throw ArgumentError('Enter a rescheduling reason of 1–500 characters.');
    }
  }

  final SharedReschedulePlan plan;
  final String reason;
  final String requestId;

  Map<String, dynamic> get parameters => {
    'p_request_id': requestId,
    'p_plan': plan.data,
    'p_reason': reason,
  };
}

class SavedReschedule {
  SavedReschedule(this.orderRow, this.reportRow, this.order);

  final Map<String, dynamic> orderRow;
  final Map<String, dynamic> reportRow;
  final WorkOrder order;
}

class RescheduleService {
  static void _check(String id) {
    if (AuthService.current?.id != id ||
        AuthService.current?.role != UserRole.management ||
        BackendService.client.auth.currentUser?.id != id) {
      throw StateError('Sign in as management before changing a schedule.');
    }
  }

  static List<RepairBlock> blocks(dynamic raw) {
    final result = [
      for (final b in raw as List)
        RepairBlock(
          DateTime.parse(b['start'] as String).toUtc(),
          DateTime.parse(b['end'] as String).toUtc(),
        ),
    ];

    if (result.isEmpty || result.any((b) => !b.end.isAfter(b.start))) {
      throw const FormatException('Invalid schedule returned by the server.');
    }

    return List.unmodifiable(result);
  }

  static Future<SharedReschedulePlan> preview({
    required String workOrderId,
    required DateTime start,
  }) async {
    final uid = AuthService.current?.id;

    if (uid == null) {
      throw StateError('Sign in as management.');
    }

    _check(uid);

    final raw = await BackendService.client
        .rpc(
          'preview_work_order_reschedule',
          params: {
            'p_work_order_id': workOrderId,
            'p_start': start.toUtc().toIso8601String(),
          },
        )
        .timeout(const Duration(seconds: 30));

    _check(uid);

    final row = Map<String, dynamic>.from(raw as Map);
    final next = blocks(row['blocks']);
    final minutes = row['estimated_minutes'];

    if (row['work_order_id'] != workOrderId ||
        row['time_zone'] != 'Asia/Kuala_Lumpur' ||
        row['work_order_version'] is! int ||
        (row['work_order_version'] as int) < 1 ||
        row['report_version'] is! int ||
        (row['report_version'] as int) < (row['preventive'] == true ? 0 : 1) ||
        (row['report_id'] is! String && row['preventive'] != true) ||
        row['technician_id'] is! String ||
        DateTime.parse(row['requested_start'] as String) != start.toUtc() ||
        next.first.start != start.toUtc() ||
        minutes is! int ||
        minutes < 15 ||
        minutes > 480 ||
        minutes % 15 != 0 ||
        next.fold<int>(0, (n, b) => n + b.minutes) != minutes) {
      throw const FormatException(
        'The preview does not match this job and start time.',
      );
    }

    blocks(row['previous_blocks']);

    return SharedReschedulePlan._(uid, row);
  }

  static Future<SavedReschedule> confirm(
    SharedRescheduleRequest request,
  ) async {
    _check(request.plan.userId);

    final raw = await BackendService.client
        .rpc('confirm_work_order_reschedule', params: request.parameters)
        .timeout(const Duration(seconds: 30));

    _check(request.plan.userId);

    final result = Map<String, dynamic>.from(raw as Map);

    final order = Map<String, dynamic>.from(result['work_order'] as Map);

    final report = Map<String, dynamic>.from(
      (result['report'] ?? const {}) as Map,
    );

    final plan = request.plan.data;

    final history = (order['schedule_changes'] as List)
        .cast<Map>()
        .where((c) => c['requestId'] == request.requestId)
        .toList();

    if (result['request_id'] != request.requestId ||
        order['id'] != request.plan.workOrderId ||
        order['report_id'] != plan['report_id'] ||
        order['technician_id'] != plan['technician_id'] ||
        order['version'] is! num ||
        (order['version'] as num) < (plan['work_order_version'] as int) + 1 ||
        (report.isNotEmpty &&
            (report['version'] is! num ||
                (report['version'] as num) <
                    (plan['report_version'] as int) + 1)) ||
        !matchesWorkOrderReport(order, report) ||
        history.length != 1 ||
        history.single['reason'] != request.reason ||
        !_same(history.single['previousBlocks'], plan['previous_blocks']) ||
        !_same(history.single['newBlocks'], plan['blocks']) ||
        !_same(order['blocks'], plan['blocks'])) {
      throw const FormatException(
        'Could not confirm the saved schedule. '
        'Retry the same update.',
      );
    }

    return SavedReschedule(order, report, WorkOrderService.decodeOrder(order));
  }

  static bool _same(dynamic a, dynamic b) {
    final first = blocks(a);
    final second = blocks(b);

    if (first.length != second.length) return false;

    for (var i = 0; i < first.length; i++) {
      if (first[i].start != second[i].start || first[i].end != second[i].end) {
        return false;
      }
    }

    return true;
  }
}
