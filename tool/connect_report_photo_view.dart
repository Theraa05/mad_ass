import 'dart:io';

void main() {
  final file = File('lib/screens/management_report_screen.dart');
  var text = file.readAsStringSync().replaceAll('\r\n', '\n');
  const oldImport = "import '../widgets/report_tile.dart';";
  const overview = '_ReportOverview(report: report),';
  if (text.contains("import '../widgets/report_photo_view.dart';")) {
    throw StateError('The photo view import is already present.');
  }
  for (final marker in [oldImport, overview]) {
    if (RegExp(RegExp.escape(marker)).allMatches(text).length != 1) {
      throw StateError('Cannot find exactly one: $marker');
    }
  }
  text = text.replaceFirst(
    oldImport,
    "$oldImport\nimport '../widgets/report_photo_view.dart';",
  );
  text = text.replaceFirst(overview, '''$overview
                    if (report.hasPhoto) ...[
                      const SectionTitle('Report photo'),
                      ReportPhotoView(reportId: report.id),
                    ],''');
  text = text.replaceFirst(
    RegExp(
      r"'Attachment preview unavailable\. '\s*'Request a clear photo if needed\.'",
    ),
    "'Report photo attached.'",
  );
  final backup = Directory.systemTemp.createTempSync('myrepair-photo-view-');
  File('${backup.path}/management_report_screen.dart.bak')
      .writeAsStringSync(file.readAsStringSync());
  file.writeAsStringSync(text);
  stdout.writeln('Report photo display connected. Backup: ${backup.path}');
}
