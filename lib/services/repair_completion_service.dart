// MYREPAIR_PREVENTIVE_V1
import 'work_order_report_link.dart';

import 'dart:typed_data';

import 'package:supabase_flutter/supabase_flutter.dart' as sb;
import 'package:uuid/uuid.dart';

import '../models/work_order.dart';
import 'auth_service.dart';
import 'backend_service.dart';
import 'report_photo_service.dart';
import 'work_order_service.dart';

class RepairCompletionRequest {
  RepairCompletionRequest({
    required this.userId,
    required this.technicianId,
    required this.workOrderId,
    required this.expectedVersion,
    required String repairNote,
    required Uint8List photoBytes,
  }) : repairNote = repairNote.trim(),
       photo = ReportPhoto.fromBytes(photoBytes, 'completion'),
       requestId = const Uuid().v4() {
    if (workOrderId.isEmpty ||
        workOrderId.length > 100 ||
        workOrderId.contains('/') ||
        expectedVersion < 1 ||
        this.repairNote.isEmpty ||
        this.repairNote.length > 1000) {
      throw ArgumentError('Enter a repair note of 1–1000 characters.');
    }
  }

  final String userId;
  final String technicianId;
  final String workOrderId;
  final String repairNote;
  final String requestId;
  final int expectedVersion;
  final ReportPhoto photo;

  String get photoPath => '$userId/$workOrderId/$requestId.${photo.extension}';

  Map<String, dynamic> get parameters => {
    'p_work_order_id': workOrderId,
    'p_repair_note': repairNote,
    'p_photo_path': photoPath,
    'p_equipment_tested': true,
    'p_expected_version': expectedVersion,
    'p_request_id': requestId,
  };
}

class SavedRepairCompletion {
  SavedRepairCompletion(this.orderRow, this.reportRow, this.order);

  final Map<String, dynamic> orderRow;
  final Map<String, dynamic> reportRow;
  final WorkOrder order;
}

class RepairCompletionService {
  static const bucket = 'repair-completion-photos';

  static void _check(String userId, {String? technicianId}) {
    final user = AuthService.current;

    if (user?.id != userId ||
        BackendService.client.auth.currentUser?.id != userId ||
        (technicianId != null &&
            (user?.role != UserRole.technician ||
                user?.technicianId != technicianId))) {
      throw StateError('Sign in with the correct account before continuing.');
    }
  }

  static Future<SavedRepairCompletion> save(
    RepairCompletionRequest request,
  ) async {
    _check(request.userId, technicianId: request.technicianId);

    final storage = BackendService.client.storage.from(bucket);
    final bytes = request.photo.bytes;

    try {
      await storage
          .uploadBinary(
            request.photoPath,
            bytes,
            fileOptions: sb.FileOptions(
              contentType: request.photo.mimeType,
              upsert: false,
            ),
            retryAttempts: 0,
          )
          .timeout(const Duration(seconds: 30));
    } catch (_) {
      // The upload may have succeeded before its reply was lost.
      var same = false;

      try {
        _check(request.userId, technicianId: request.technicianId);

        final stored = await storage
            .download(request.photoPath)
            .timeout(const Duration(seconds: 20));

        same = stored.length == bytes.length;

        for (var i = 0; same && i < bytes.length; i++) {
          if (stored[i] != bytes[i]) {
            same = false;
          }
        }
      } catch (_) {
        // Keep the original upload error if recovery fails.
      }

      if (!same) rethrow;
    }

    _check(request.userId, technicianId: request.technicianId);

    final raw = await BackendService.client
        .rpc('submit_repair_completion', params: request.parameters)
        .timeout(const Duration(seconds: 30));

    _check(request.userId, technicianId: request.technicianId);

    final result = Map<String, dynamic>.from(raw as Map);
    final order = Map<String, dynamic>.from(result['work_order'] as Map);
    final report = Map<String, dynamic>.from(
      (result['report'] ?? const {}) as Map,
    );

    final submissions = (order['submissions'] as List).cast<Map>();

    final matches = submissions
        .where((s) => s['requestId'] == request.requestId)
        .toList();

    final version = order['version'];

    if (result['request_id'] != request.requestId ||
        order['id'] != request.workOrderId ||
        order['technician_id'] != request.technicianId ||
        version is! num ||
        version < request.expectedVersion + 1 ||
        !matchesWorkOrderReport(order, report) ||
        matches.length != 1 ||
        matches.single['repairNote'] != request.repairNote ||
        matches.single['completionPhotoPath'] != request.photoPath ||
        matches.single['equipmentTested'] != true) {
      throw const FormatException(
        'The saved repair does not match this submission.',
      );
    }

    return SavedRepairCompletion(
      order,
      report,
      WorkOrderService.decodeOrder(order),
    );
  }

  static Future<Uint8List> downloadPhoto(String path) async {
    final userId = AuthService.current?.id;

    if (userId == null) {
      throw StateError('Sign in to view the completion photo.');
    }

    _check(userId);

    final bytes = await BackendService.client.storage
        .from(bucket)
        .download(path)
        .timeout(const Duration(seconds: 25));

    _check(userId);

    return Uint8List.fromList(bytes);
  }
}
