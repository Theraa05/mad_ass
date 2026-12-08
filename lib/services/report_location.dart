// MYREPAIR_LOCATION_V1
class ReportLocation {
  ReportLocation({
    required this.latitude,
    required this.longitude,
    required this.accuracyMetres,
    required DateTime capturedAt,
  }) : capturedAt = capturedAt.toUtc() {
    if (!latitude.isFinite ||
        latitude < -90 ||
        latitude > 90 ||
        !longitude.isFinite ||
        longitude < -180 ||
        longitude > 180 ||
        !accuracyMetres.isFinite ||
        accuracyMetres < 0 ||
        accuracyMetres > 1000000) {
      throw const FormatException(
        'The device returned an invalid location. Try again.',
      );
    }
  }

  final double latitude;
  final double longitude;
  final double accuracyMetres;
  final DateTime capturedAt;

  String get coordinates =>
      '${latitude.toStringAsFixed(6)}, '
      '${longitude.toStringAsFixed(6)}';

  Uri get mapsUri => Uri.https('www.google.com', '/maps/search/', {
    'api': '1',
    'query': '$latitude,$longitude',
  });

  Map<String, dynamic> get parameters => {
    'p_latitude': latitude,
    'p_longitude': longitude,
    'p_accuracy_m': accuracyMetres,
    'p_location_captured_at': capturedAt.toIso8601String(),
  };

  static ReportLocation? fromRow(Map<String, dynamic> row) {
    final values = [
      row['location_latitude'],
      row['location_longitude'],
      row['location_accuracy_m'],
      row['location_captured_at'],
    ];

    if (values.every((value) => value == null)) return null;

    if (values[0] is! num ||
        values[1] is! num ||
        values[2] is! num ||
        values[3] is! String) {
      throw const FormatException('The saved location is incomplete.');
    }

    return ReportLocation(
      latitude: (values[0] as num).toDouble(),
      longitude: (values[1] as num).toDouble(),
      accuracyMetres: (values[2] as num).toDouble(),
      capturedAt: DateTime.parse(values[3] as String),
    );
  }

  bool sameAs(ReportLocation? other) {
    return other != null &&
        latitude == other.latitude &&
        longitude == other.longitude &&
        accuracyMetres == other.accuracyMetres &&
        capturedAt == other.capturedAt;
  }
}
