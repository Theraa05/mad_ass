// MYREPAIR_LOCATION_V1
import 'package:geolocator/geolocator.dart';

import 'auth_service.dart';
import 'backend_service.dart';
import 'report_location.dart';

class ReportLocationService {
  static void checkAccount(String id) {
    if (AuthService.current?.id != id ||
        BackendService.client.auth.currentUser?.id != id) {
      throw StateError('Sign in with the correct account before continuing.');
    }
  }

  static Future<ReportLocation> capture(String id) async {
    checkAccount(id);

    if (!await Geolocator.isLocationServiceEnabled()) {
      throw StateError('Turn on device location, then try again.');
    }

    var permission = await Geolocator.checkPermission();

    checkAccount(id);

    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
    }

    checkAccount(id);

    if (permission == LocationPermission.deniedForever) {
      throw StateError(
        'Location access is blocked. Enable it in app or '
        'browser permissions, then try again.',
      );
    }

    if (permission != LocationPermission.whileInUse &&
        permission != LocationPermission.always) {
      throw StateError(
        'Location permission was not granted. You can still '
        'enter building and room details.',
      );
    }

    final position = await Geolocator.getCurrentPosition(
      locationSettings: const LocationSettings(
        accuracy: LocationAccuracy.high,
        timeLimit: Duration(seconds: 25),
      ),
    );

    checkAccount(id);

    return ReportLocation(
      latitude: position.latitude,
      longitude: position.longitude,
      accuracyMetres: position.accuracy,
      capturedAt: position.timestamp,
    );
  }

  static Future<ReportLocation?> load({
    String? reportId,
    String? workOrderId,
  }) async {
    final id = AuthService.current?.id;

    if (id == null) {
      throw StateError('Sign in to view the saved location.');
    }

    checkAccount(id);

    final raw = await BackendService.client
        .rpc(
          'get_saved_report_location',
          params: {'p_report_id': reportId, 'p_work_order_id': workOrderId},
        )
        .timeout(const Duration(seconds: 25));

    checkAccount(id);

    final row = Map<String, dynamic>.from(raw as Map);

    if ((reportId != null && row['report_id'] != reportId) ||
        (workOrderId != null && row['work_order_id'] != workOrderId)) {
      throw const FormatException(
        'The location belongs to a different report or work order.',
      );
    }

    return ReportLocation.fromRow(row);
  }
}
