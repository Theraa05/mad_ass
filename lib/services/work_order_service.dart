// MYREPAIR_PREVENTIVE_V1
import 'work_order_report_link.dart';

import 'dart:convert';

import 'package:uuid/uuid.dart';

import '../models/report.dart';
import '../models/work_order.dart';
import 'auth_service.dart';
import 'backend_service.dart';

import 'dart:typed_data';

class SharedAssignmentPlan {
  SharedAssignmentPlan._(this.userId, this._json, this.plan)
    : requestId = const Uuid().v4();

  final String userId;
  final String requestId;
  final String _json;
  final AssignmentPlan plan;

  Map<String, dynamic> get parameters => {
    'p_request_id': requestId,
    'p_plan': jsonDecode(_json),
  };
}

class SavedAssignments {
  SavedAssignments(this.orders, this.orderRows, this.reportRows);

  final List<WorkOrder> orders;
  final List<Map<String, dynamic>> orderRows;
  final List<Map<String, dynamic>> reportRows;
}

class WorkOrderService {
  static void _check(String userId, {bool coordinator = false}) {
    final user = AuthService.current;

    if (user?.id != userId ||
        BackendService.client.auth.currentUser?.id != userId ||
        (coordinator && user?.role != UserRole.management)) {
      throw StateError('Sign in with the correct account before continuing.');
    }
  }

  static Future<SharedAssignmentPlan> preview({
    required String technicianId,
    required Set<String> reportIds,
    required DateTime fromDate,
  }) async {
    final userId = AuthService.current?.id;

    if (userId == null) {
      throw StateError('Sign in as management before assigning.');
    }

    _check(userId, coordinator: true);

    if (reportIds.isEmpty || reportIds.length > 20) {
      throw ArgumentError('Select between 1 and 20 reports.');
    }

    final date =
        '${fromDate.year.toString().padLeft(4, '0')}-'
        '${fromDate.month.toString().padLeft(2, '0')}-'
        '${fromDate.day.toString().padLeft(2, '0')}';

    final raw = await BackendService.client
        .rpc(
          'preview_work_order_assignments',
          params: {
            'p_technician_id': technicianId,
            'p_report_ids': reportIds.toList()..sort(),
            'p_from_date': date,
          },
        )
        .timeout(const Duration(seconds: 30));

    _check(userId, coordinator: true);

    final row = Map<String, dynamic>.from(raw as Map);

    final assignments = [
      for (final value in row['assignments'] as List)
        _decodeAssignment(Map<String, dynamic>.from(value as Map)),
    ];

    final returnedIds = assignments
        .map((assignment) => assignment.reportId)
        .toSet();

    if (row['technician_id'] != technicianId ||
        row['from_date'] != date ||
        row['time_zone'] != 'Asia/Kuala_Lumpur' ||
        assignments.length != reportIds.length ||
        returnedIds.length != reportIds.length ||
        returnedIds.difference(reportIds).isNotEmpty) {
      throw const FormatException(
        'The preview does not match the selected reports.',
      );
    }

    return SharedAssignmentPlan._(
      userId,
      jsonEncode(row),
      AssignmentPlan(
        technicianId: technicianId,
        fromDate: DateTime(fromDate.year, fromDate.month, fromDate.day),
        revision: 0,
        assignments: assignments,
      ),
    );
  }

  static Future<SavedAssignments> confirm(SharedAssignmentPlan request) async {
    _check(request.userId, coordinator: true);

    final raw = await BackendService.client
        .rpc('confirm_work_order_assignments', params: request.parameters)
        .timeout(const Duration(seconds: 30));

    _check(request.userId, coordinator: true);

    final row = Map<String, dynamic>.from(raw as Map);

    final orderRows = [
      for (final item in row['work_orders'] as List)
        Map<String, dynamic>.from(item as Map),
    ];

    final reportRows = [
      for (final item in row['reports'] as List)
        Map<String, dynamic>.from(item as Map),
    ];

    final expectedIds = request.plan.assignments
        .map((assignment) => assignment.reportId)
        .toSet();

    final actualIds = orderRows
        .map((order) => order['report_id'] as String)
        .toSet();

    final actualReports = reportRows
        .map((report) => report['id'] as String)
        .toSet();

    final workOrderIds = orderRows.map((order) => order['id']).toSet();

    if (row['request_id'] != request.requestId ||
        orderRows.length != expectedIds.length ||
        reportRows.length != expectedIds.length ||
        actualIds.length != expectedIds.length ||
        actualReports.length != expectedIds.length ||
        workOrderIds.length != expectedIds.length ||
        actualIds.difference(expectedIds).isNotEmpty ||
        actualReports.difference(expectedIds).isNotEmpty ||
        orderRows.any(
          (order) =>
              order['technician_id'] != request.plan.technicianId ||
              order['assigned_by_id'] != request.userId,
        )) {
      throw const FormatException(
        'The saved work orders do not match this confirmation.',
      );
    }

    for (final order in orderRows) {
      final report = reportRows.singleWhere(
        (report) => report['id'] == order['report_id'],
      );

      if (report['work_order_id'] != order['id'] ||
          report['reporter_id'] != order['reporter_id'] ||
          report['assigned_technician_id'] != request.plan.technicianId) {
        throw const FormatException(
          'The report is not linked to its saved work order.',
        );
      }
    }

    return SavedAssignments(
      orderRows.map(decodeOrder).toList(),
      orderRows,
      reportRows,
    );
  }

  static PlannedAssignment _decodeAssignment(Map<String, dynamic> row) {
    return PlannedAssignment(
      reportId: row['report_id'] as String,
      priority: Urgency.values.byName(row['priority'] as String),
      estimatedMinutes: (row['estimated_minutes'] as num).toInt(),
      submittedAt: DateTime.parse(row['submitted_at'] as String).toLocal(),
      blocks: _blocks(row['blocks']),
    );
  }

  static WorkOrder decodeOrder(Map<String, dynamic> row) {
    final order = WorkOrder(
      id: row['id'] as String,
      reportId: row['report_id'] as String?,
      preventiveTask: decodePreventiveTask(row),
      technicianId: row['technician_id'] as String,
      priority: Urgency.values.byName(row['priority'] as String),
      estimatedMinutes: (row['estimated_minutes'] as num).toInt(),
      blocks: _blocks(row['blocks']),
      assignedAt: DateTime.parse(row['assigned_at'] as String).toLocal(),
      assignedBy: row['assigned_by'] as String,
      status: WorkOrderStatus.values.byName(row['status'] as String),
    );

    for (final item in row['progress_updates'] as List? ?? const []) {
      final value = Map<String, dynamic>.from(item as Map);

      order.progressUpdates.add(
        ReportTimelineEvent(
          title: value['title'] as String,
          detail: value['detail'] as String,
          at: value['at'] == null
              ? null
              : DateTime.parse(value['at'] as String).toLocal(),
        ),
      );
    }

    for (final raw in row['submissions'] as List? ?? const []) {
      final value = Map<String, dynamic>.from(raw as Map);
      final path = value['completionPhotoPath'] as String?;
      final inlinePhoto = value['completionPhoto'];

      if ((path != null && path.isEmpty) ||
          (path == null && (inlinePhoto is! String || inlinePhoto.isEmpty))) {
        throw const FormatException(
          'The repair submission has no completion photo.',
        );
      }

      order.submissions.add(
        RepairSubmission(
          number: (value['number'] as num).toInt(),
          repairNote: value['repairNote'] as String,
          completionPhoto: path == null
              ? base64Decode(inlinePhoto as String)
              : Uint8List(0),
          completionPhotoPath: path,
          equipmentTested: value['equipmentTested'] as bool,
          submittedBy: value['submittedBy'] as String,
          submittedAt: DateTime.parse(value['submittedAt'] as String).toLocal(),
        ),
      );
    }

    for (final item in row['inspections'] as List? ?? const []) {
      final value = Map<String, dynamic>.from(item as Map);

      order.inspections.add(
        RepairInspection(
          submissionNumber: (value['submissionNumber'] as num).toInt(),
          decision: InspectionDecision.values.byName(
            value['decision'] as String,
          ),
          note: value['note'] as String,
          correctEquipmentChecked: value['correctEquipmentChecked'] as bool,
          workingTestPassed: value['workingTestPassed'] as bool,
          photoReviewed: value['photoReviewed'] as bool,
          inspectedBy: value['inspectedBy'] as String,
          inspectedAt: DateTime.parse(value['inspectedAt'] as String).toLocal(),
        ),
      );
    }

    for (final item in row['schedule_changes'] as List? ?? const []) {
      final value = Map<String, dynamic>.from(item as Map);

      order.scheduleChanges.add(
        ScheduleChange(
          previousBlocks: _blocks(value['previousBlocks']),
          newBlocks: _blocks(value['newBlocks']),
          reason: value['reason'] as String,
          changedBy: value['changedBy'] as String,
          changedAt: DateTime.parse(value['changedAt'] as String).toLocal(),
        ),
      );
    }

    return order;
  }

  static List<RepairBlock> _blocks(dynamic value) {
    final blocks = [
      for (final item in value as List)
        RepairBlock(
          DateTime.parse((item as Map)['start'] as String).toLocal(),
          DateTime.parse(item['end'] as String).toLocal(),
        ),
    ];

    if (blocks.isEmpty ||
        blocks.any((block) => !block.end.isAfter(block.start))) {
      throw const FormatException('Invalid work-order schedule.');
    }

    return blocks;
  }
}
