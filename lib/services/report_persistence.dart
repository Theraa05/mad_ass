import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show ValueNotifier;

import '../models/report.dart';
import '../models/work_order.dart';
import 'local_database.dart';

enum DeviceSaveStatus { inactive, saving, saved, failed }

class RepairSnapshot {
  const RepairSnapshot({
    required this.reports,
    required this.workOrders,
    required this.nextReportNumber,
    required this.nextWorkOrderNumber,
    required this.assignmentRevision,
  });

  final List<Report> reports;
  final List<WorkOrder> workOrders;
  final int nextReportNumber;
  final int nextWorkOrderNumber;
  final int assignmentRevision;
}

class ReportPersistence {
  ReportPersistence({required this.capture, required this.restore});

  static const _key = 'myrepair_state_v1';

  final RepairSnapshot Function() capture;
  final void Function(RepairSnapshot) restore;

  final status = ValueNotifier(DeviceSaveStatus.inactive);

  Future<void>? _initializing;
  Future<void> _saveTail = Future<void>.value();

  bool _ready = false;
  int _storageVersion = 0;
  int _ticket = 0;

  Object? lastError;

  Future<void> initialize() async {
    if (_ready) return;

    final task = _initializing ??= _load();

    try {
      await task;
    } catch (error) {
      if (identical(_initializing, task)) {
        _initializing = null;
      }

      lastError = error;
      status.value = DeviceSaveStatus.failed;
      rethrow;
    }
  }

  Future<void> _load() async {
    final database = LocalDatabase.instance;
    await database.initialize();

    final saved = await database.readRecord(_key);

    if (saved == null) {
      _storageVersion = await database.writeVersionedRecord(
        _key,
        RepairSnapshotCodec.encode(capture()),
        expectedVersion: 0,
      );
    } else {
      final decoded = RepairSnapshotCodec.decode(saved);

      _storageVersion = (saved['storageVersion'] as num?)?.toInt() ?? 0;

      restore(decoded);
    }

    _ready = true;
    lastError = null;
    status.value = DeviceSaveStatus.saved;
  }

  void scheduleSave() {
    if (!_ready) return;

    final ticket = ++_ticket;
    status.value = DeviceSaveStatus.saving;

    late final Map<String, Object?> snapshot;

    try {
      snapshot = RepairSnapshotCodec.encode(capture());
    } catch (error) {
      lastError = error;
      status.value = DeviceSaveStatus.failed;
      return;
    }

    _saveTail = _saveTail.then((_) async {
      try {
        _storageVersion = await LocalDatabase.instance.writeVersionedRecord(
          _key,
          snapshot,
          expectedVersion: _storageVersion,
        );

        if (ticket == _ticket) {
          lastError = null;
          status.value = DeviceSaveStatus.saved;
        }
      } catch (error) {
        if (ticket == _ticket) {
          lastError = error;
          status.value = DeviceSaveStatus.failed;
        }
      }
    });
  }

  Future<void> retry() async {
    if (!_ready) {
      await initialize();
      return;
    }

    scheduleSave();
    await _saveTail;
  }

  Future<void> flush() async {
    await _saveTail;

    if (status.value == DeviceSaveStatus.failed) {
      throw StateError('Changes have not been saved on this device.');
    }
  }
}

class RepairSnapshotCodec {
  static Report readReport(Map<String, Object?> data) {
    return _readReport(data);
  }

  static Map<String, Object?> encode(RepairSnapshot state) {
    return {
      'schemaVersion': 1,
      'nextReportNumber': state.nextReportNumber,
      'nextWorkOrderNumber': state.nextWorkOrderNumber,
      'assignmentRevision': state.assignmentRevision,
      'reports': state.reports.map(_writeReport).toList(),
      'workOrders': state.workOrders.map(_writeOrder).toList(),
    };
  }

  static RepairSnapshot decode(Map<String, Object?> saved) {
    if (saved['schemaVersion'] != 1) {
      throw const FormatException('Unsupported saved-data version.');
    }

    final reports = _maps(saved['reports']).map(_readReport).toList();

    final orders = _maps(saved['workOrders']).map(_readOrder).toList();

    final reportsById = {for (final report in reports) report.id: report};

    final ordersById = {for (final order in orders) order.id: order};

    if (reportsById.length != reports.length ||
        ordersById.length != orders.length) {
      throw const FormatException('Duplicate saved report or job IDs.');
    }

    for (final order in orders) {
      if (!order.isPreventive &&
          reportsById[order.reportId]?.workOrderId != order.id) {
        throw const FormatException('A saved repair link is invalid.');
      }
    }

    for (final report in reports) {
      if (report.workOrderId != null &&
          ordersById[report.workOrderId]?.reportId != report.id) {
        throw const FormatException('A saved report link is invalid.');
      }
    }

    final revision = _int(saved['assignmentRevision']);

    if (revision < 0) {
      throw const FormatException('Invalid saved assignment revision.');
    }

    return RepairSnapshot(
      reports: reports,
      workOrders: orders,
      nextReportNumber: _nextNumber(
        reports.map((report) => report.id),
        'RPT',
        _int(saved['nextReportNumber']),
      ),
      nextWorkOrderNumber: _nextNumber(
        orders.map((order) => order.id),
        'WO',
        _int(saved['nextWorkOrderNumber']),
      ),
      assignmentRevision: revision,
    );
  }

  static Map<String, Object?> _writeReport(Report report) {
    return {
      'id': report.id,
      'category': report.category,
      'equipmentId': report.equipmentId,
      'building': report.building,
      'room': report.room,
      'description': report.description,
      'impact': report.impact,
      'urgency': report.urgency.name,
      'hasPhoto': report.hasPhoto,
      'reporterEmail': report.reporterEmail,
      'createdAt': _stamp(report.createdAt),
      'status': report.status.name,
      'managerNote': report.managerNote,
      'updatedAt': _stamp(report.updatedAt),
      'notifiedAt': _stamp(report.notifiedAt),
      'coordinatorPriority': report.coordinatorPriority?.name,
      'estimatedMinutes': report.estimatedMinutes,
      'reviewedBy': report.reviewedBy,
      'reviewedAt': _stamp(report.reviewedAt),
      'workOrderId': report.workOrderId,
      'clarificationMessages': [
        for (final message in report.clarificationMessages)
          {
            'text': message.text,
            'authorEmail': message.authorEmail,
            'sentAt': _stamp(message.sentAt),
            'fromCoordinator': message.fromCoordinator,
            'photoRequested': message.photoRequested,
            'photo': _photo(message.photo),
          },
      ],
      'repairFeedback': [
        for (final feedback in report.repairFeedback)
          {
            'workOrderId': feedback.workOrderId,
            'submissionNumber': feedback.submissionNumber,
            'outcome': feedback.outcome.name,
            'comment': feedback.comment,
            'photo': _photo(feedback.photo),
            'submittedBy': feedback.submittedBy,
            'submittedAt': _stamp(feedback.submittedAt),
            'reviewedBy': feedback.reviewedBy,
            'reviewedAt': _stamp(feedback.reviewedAt),
          },
      ],
    };
  }

  static Report _readReport(Map<String, Object?> data) {
    final report = Report(
      id: data['id'] as String,
      category: data['category'] as String,
      equipmentId: data['equipmentId'] as String,
      building: data['building'] as String,
      room: data['room'] as String,
      description: data['description'] as String,
      impact: data['impact'] as String,
      urgency: Urgency.values.byName(data['urgency'] as String),
      hasPhoto: data['hasPhoto'] as bool,
      reporterEmail: data['reporterEmail'] as String,
      createdAt: _date(data['createdAt']),
      status: ReportStatus.values.byName(data['status'] as String),
      managerNote: data['managerNote'] as String?,
      notifiedAt: _optionalDate(data['notifiedAt']),
      coordinatorPriority: data['coordinatorPriority'] == null
          ? null
          : Urgency.values.byName(data['coordinatorPriority'] as String),
      estimatedMinutes: data['estimatedMinutes'] == null
          ? null
          : _int(data['estimatedMinutes']),
      reviewedBy: data['reviewedBy'] as String?,
      reviewedAt: _optionalDate(data['reviewedAt']),
      workOrderId: data['workOrderId'] as String?,
    );

    report.updatedAt = _date(data['updatedAt']);

    for (final message in _maps(data['clarificationMessages'])) {
      report.clarificationMessages.add(
        ClarificationMessage(
          text: message['text'] as String,
          authorEmail: message['authorEmail'] as String?,
          sentAt: _optionalDate(message['sentAt']),
          fromCoordinator: message['fromCoordinator'] as bool,
          photoRequested: message['photoRequested'] as bool,
          photo: _bytes(message['photo']),
        ),
      );
    }

    for (final item in _maps(data['repairFeedback'])) {
      final feedback = RepairFeedback(
        workOrderId: item['workOrderId'] as String,
        submissionNumber: _int(item['submissionNumber']),
        outcome: RepairFeedbackOutcome.values.byName(item['outcome'] as String),
        comment: item['comment'] as String,
        photo: _bytes(item['photo']),
        submittedBy: item['submittedBy'] as String,
        submittedAt: _date(item['submittedAt']),
      );

      feedback.reviewedBy = item['reviewedBy'] as String?;
      feedback.reviewedAt = _optionalDate(item['reviewedAt']);

      report.repairFeedback.add(feedback);
    }

    return report;
  }

  static Map<String, Object?> _writeOrder(WorkOrder order) {
    final task = order.preventiveTask;

    return {
      'id': order.id,
      'reportId': order.reportId,
      'preventiveTask': task == null
          ? null
          : {
              'sourceReportId': task.sourceReportId,
              'equipmentId': task.equipmentId,
              'category': task.category,
              'building': task.building,
              'room': task.room,
              'task': task.task,
            },
      'technicianId': order.technicianId,
      'priority': order.priority.name,
      'estimatedMinutes': order.estimatedMinutes,
      'blocks': order.blocks.map(_writeBlock).toList(),
      'assignedAt': _stamp(order.assignedAt),
      'assignedBy': order.assignedBy,
      'status': order.status.name,
      'submissions': [
        for (final submission in order.submissions)
          {
            'number': submission.number,
            'repairNote': submission.repairNote,
            'completionPhoto': base64Encode(submission.completionPhoto),
            'equipmentTested': submission.equipmentTested,
            'submittedBy': submission.submittedBy,
            'submittedAt': _stamp(submission.submittedAt),
          },
      ],
      'inspections': [
        for (final inspection in order.inspections)
          {
            'submissionNumber': inspection.submissionNumber,
            'decision': inspection.decision.name,
            'note': inspection.note,
            'correctEquipmentChecked': inspection.correctEquipmentChecked,
            'workingTestPassed': inspection.workingTestPassed,
            'photoReviewed': inspection.photoReviewed,
            'inspectedBy': inspection.inspectedBy,
            'inspectedAt': _stamp(inspection.inspectedAt),
          },
      ],
      'scheduleChanges': [
        for (final change in order.scheduleChanges)
          {
            'previousBlocks': change.previousBlocks.map(_writeBlock).toList(),
            'newBlocks': change.newBlocks.map(_writeBlock).toList(),
            'reason': change.reason,
            'changedBy': change.changedBy,
            'changedAt': _stamp(change.changedAt),
          },
      ],
      'progressUpdates': [
        for (final update in order.progressUpdates)
          {
            'title': update.title,
            'detail': update.detail,
            'at': _stamp(update.at),
          },
      ],
    };
  }

  static WorkOrder _readOrder(Map<String, Object?> data) {
    final rawTask = data['preventiveTask'];
    final task = rawTask == null ? null : _map(rawTask);
    final reportId = data['reportId'] as String?;

    if ((reportId == null) == (task == null)) {
      throw const FormatException('Invalid saved work-order type.');
    }

    final order = WorkOrder(
      id: data['id'] as String,
      reportId: reportId,
      preventiveTask: task == null
          ? null
          : PreventiveTask(
              sourceReportId: task['sourceReportId'] as String,
              equipmentId: task['equipmentId'] as String,
              category: task['category'] as String,
              building: task['building'] as String,
              room: task['room'] as String,
              task: task['task'] as String,
            ),
      technicianId: data['technicianId'] as String,
      priority: Urgency.values.byName(data['priority'] as String),
      estimatedMinutes: _int(data['estimatedMinutes']),
      blocks: _maps(data['blocks']).map(_readBlock).toList(),
      assignedAt: _date(data['assignedAt']),
      assignedBy: data['assignedBy'] as String,
      status: WorkOrderStatus.values.byName(data['status'] as String),
    );

    for (final item in _maps(data['submissions'])) {
      order.submissions.add(
        RepairSubmission(
          number: _int(item['number']),
          repairNote: item['repairNote'] as String,
          completionPhoto: base64Decode(item['completionPhoto'] as String),
          equipmentTested: item['equipmentTested'] as bool,
          submittedBy: item['submittedBy'] as String,
          submittedAt: _date(item['submittedAt']),
        ),
      );
    }

    for (final item in _maps(data['inspections'])) {
      order.inspections.add(
        RepairInspection(
          submissionNumber: _int(item['submissionNumber']),
          decision: InspectionDecision.values.byName(
            item['decision'] as String,
          ),
          note: item['note'] as String,
          correctEquipmentChecked: item['correctEquipmentChecked'] as bool,
          workingTestPassed: item['workingTestPassed'] as bool,
          photoReviewed: item['photoReviewed'] as bool,
          inspectedBy: item['inspectedBy'] as String,
          inspectedAt: _date(item['inspectedAt']),
        ),
      );
    }

    for (final item in _maps(data['scheduleChanges'])) {
      order.scheduleChanges.add(
        ScheduleChange(
          previousBlocks: _maps(item['previousBlocks'])
              .map(_readBlock)
              .toList(),
          newBlocks: _maps(item['newBlocks']).map(_readBlock).toList(),
          reason: item['reason'] as String,
          changedBy: item['changedBy'] as String,
          changedAt: _date(item['changedAt']),
        ),
      );
    }

    for (final item in _maps(data['progressUpdates'])) {
      order.progressUpdates.add(
        ReportTimelineEvent(
          title: item['title'] as String,
          detail: item['detail'] as String,
          at: _optionalDate(item['at']),
        ),
      );
    }

    return order;
  }

  static Map<String, Object?> _writeBlock(RepairBlock block) {
    return {'start': _stamp(block.start), 'end': _stamp(block.end)};
  }

  static RepairBlock _readBlock(Map<String, Object?> data) {
    return RepairBlock(_date(data['start']), _date(data['end']));
  }

  static String? _stamp(DateTime? value) {
    return value?.toUtc().toIso8601String();
  }

  static DateTime _date(Object? value) {
    return DateTime.parse(value as String).toLocal();
  }

  static DateTime? _optionalDate(Object? value) {
    return value == null ? null : _date(value);
  }

  static String? _photo(Uint8List? value) {
    return value == null ? null : base64Encode(value);
  }

  static Uint8List? _bytes(Object? value) {
    return value == null ? null : base64Decode(value as String);
  }

  static Map<String, Object?> _map(Object? value) {
    return Map<String, Object?>.from(value as Map);
  }

  static List<Map<String, Object?>> _maps(Object? value) {
    return (value as List).map(_map).toList();
  }

  static int _int(Object? value) {
    if (value is! num || !value.isFinite || value != value.truncate()) {
      throw const FormatException('Invalid saved integer.');
    }

    return value.toInt();
  }

  static int _nextNumber(Iterable<String> ids, String prefix, int saved) {
    if (saved < 1) {
      throw const FormatException('Invalid saved ID counter.');
    }

    var next = saved;

    for (final id in ids) {
      if (!id.startsWith(prefix + '-')) continue;

      final number = int.tryParse(id.substring(prefix.length + 1));

      if (number != null && number >= next) {
        next = number + 1;
      }
    }

    return next;
  }
}
