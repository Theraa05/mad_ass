// MYREPAIR_PREVENTIVE_V1
import 'package:uuid/uuid.dart';

import '../models/work_order.dart';
import 'auth_service.dart';
import 'backend_service.dart';
import 'work_order_service.dart';

class PreventiveRequest {
  PreventiveRequest({
    required this.userId,
    required this.sourceReportId,
    required this.technicianId,
    required this.start,
    required this.minutes,
    required String task,
  }) : task = task.trim(),
       requestId = const Uuid().v4() {
    if (this.task.isEmpty ||
        this.task.length > 500 ||
        sourceReportId.isEmpty ||
        technicianId.isEmpty ||
        minutes < 15 ||
        minutes > 240 ||
        minutes % 15 != 0) {
      throw ArgumentError(
        'Select equipment and a technician, enter a task, '
        'and use 15–240 minutes.',
      );
    }
  }

  final String userId;
  final String sourceReportId;
  final String technicianId;
  final String task;
  final String requestId;
  final DateTime start;
  final int minutes;

  Map<String, dynamic> get parameters => {
    'p_request_id': requestId,
    'p_source_report_id': sourceReportId,
    'p_task': task,
    'p_technician_id': technicianId,
    'p_start': start.toUtc().toIso8601String(),
    'p_minutes': minutes,
  };
}

class PreventiveService {
  static void _check(String uid) {
    if (AuthService.current?.id != uid ||
        AuthService.current?.role != UserRole.management ||
        BackendService.client.auth.currentUser?.id != uid) {
      throw StateError('Sign in as management before planning maintenance.');
    }
  }

  static Future<List<Technician>> technicians() async {
    final uid = AuthService.current?.id;

    if (uid == null) {
      throw StateError('Sign in as management.');
    }

    _check(uid);

    final rows = await BackendService.client
        .from('technicians')
        .select('id,name,email,specialties')
        .order('name')
        .timeout(const Duration(seconds: 25));

    _check(uid);

    return [
      for (final t in rows)
        Technician(
          t['id'] as String,
          t['name'] as String,
          t['email'] as String,
          (t['specialties'] as List).cast<String>(),
        ),
    ];
  }

  static Future<Map<String, dynamic>> create(PreventiveRequest request) async {
    _check(request.userId);

    final raw = await BackendService.client
        .rpc('create_preventive_job', params: request.parameters)
        .timeout(const Duration(seconds: 30));

    _check(request.userId);

    final result = Map<String, dynamic>.from(raw as Map);
    final row = Map<String, dynamic>.from(result['work_order'] as Map);

    final order = WorkOrderService.decodeOrder(row);

    if (result['request_id'] != request.requestId ||
        result['report'] != null ||
        !order.isPreventive ||
        row['reporter_id'] != null ||
        row['assigned_by_id'] != request.userId ||
        order.preventiveTask!.sourceReportId != request.sourceReportId ||
        order.preventiveTask!.task != request.task ||
        order.technicianId != request.technicianId ||
        order.priority.name != 'low' ||
        order.estimatedMinutes != request.minutes ||
        row['version'] is! num ||
        (row['version'] as num) < 1) {
      throw const FormatException(
        'Could not confirm this planned job. '
        'Retry the same request.',
      );
    }

    return row;
  }
}
