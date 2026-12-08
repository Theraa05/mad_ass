// MYREPAIR_PREVENTIVE_V1
import '../models/work_order.dart';

bool matchesWorkOrderReport(
  Map<String, dynamic> order,
  Map<String, dynamic> report,
) {
  if (order['report_id'] == null) {
    return report.isEmpty &&
        order['reporter_id'] == null &&
        order['source_report_id'] is String &&
        order['preventive_task'] is Map;
  }

  return order['preventive_task'] == null &&
      report['id'] == order['report_id'] &&
      report['work_order_id'] == order['id'] &&
      report['reporter_id'] == order['reporter_id'] &&
      report['assigned_technician_id'] == order['technician_id'];
}

PreventiveTask? decodePreventiveTask(Map<String, dynamic> row) {
  final raw = row['preventive_task'];

  if (raw == null) {
    if (row['report_id'] is! String) {
      throw const FormatException('Missing work order source.');
    }
    return null;
  }

  if (raw is! Map ||
      row['report_id'] != null ||
      row['reporter_id'] != null ||
      raw['sourceReportId'] != row['source_report_id'] ||
      raw['sourceReportId'] is! String) {
    throw const FormatException('Invalid preventive work order source.');
  }

  return PreventiveTask(
    sourceReportId: raw['sourceReportId'] as String,
    equipmentId: raw['equipmentId'] as String,
    category: raw['category'] as String,
    building: raw['building'] as String,
    room: raw['room'] as String,
    task: raw['task'] as String,
  );
}
