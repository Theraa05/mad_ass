import 'dart:typed_data';

import 'package:supabase_flutter/supabase_flutter.dart' as sb;

import 'auth_service.dart';
import 'backend_service.dart';

class ReportPhoto {
  ReportPhoto._(Uint8List bytes, this.name, this.extension, this.mimeType)
    : _bytes = Uint8List.fromList(bytes);

  static const maxBytes = 5 * 1024 * 1024;
  final Uint8List _bytes;
  final String name;
  final String extension;
  final String mimeType;
  Uint8List get bytes => Uint8List.fromList(_bytes);

  factory ReportPhoto.fromBytes(Uint8List data, String name) {
    final png =
        data.length >= 8 &&
        data[0] == 137 &&
        data[1] == 80 &&
        data[2] == 78 &&
        data[3] == 71 &&
        data[4] == 13 &&
        data[5] == 10 &&
        data[6] == 26 &&
        data[7] == 10;
    final jpeg =
        data.length >= 3 && data[0] == 255 && data[1] == 216 && data[2] == 255;
    if (data.isEmpty || data.length > maxBytes || (!png && !jpeg)) {
      throw ArgumentError('Choose a JPEG or PNG photo, up to 5 MB.');
    }
    return ReportPhoto._(
      data,
      name,
      png ? 'png' : 'jpg',
      png ? 'image/png' : 'image/jpeg',
    );
  }
}

class ReportPhotoService {
  static const bucket = 'report-photos';

  static void checkAccount(String userId) {
    if (AuthService.current?.id != userId ||
        BackendService.client.auth.currentUser?.id != userId) {
      throw StateError('Sign in again before uploading or viewing a photo.');
    }
  }

  static Future<void> upload(
    String userId,
    String path,
    ReportPhoto photo,
  ) async {
    checkAccount(userId);
    final bytes = photo.bytes;
    final storage = BackendService.client.storage.from(bucket);
    try {
      await storage
          .uploadBinary(
            path,
            bytes,
            fileOptions: sb.FileOptions(
              contentType: photo.mimeType,
              upsert: false,
            ),
            retryAttempts: 0,
          )
          .timeout(const Duration(seconds: 30));
    } catch (_) {
      // The upload may have succeeded before its response was interrupted.
      var identicalUpload = false;
      try {
        final stored = await storage
            .download(path)
            .timeout(const Duration(seconds: 20));
        identicalUpload = stored.length == bytes.length;
        if (identicalUpload) {
          for (var i = 0; i < bytes.length; i++) {
            if (stored[i] != bytes[i]) {
              identicalUpload = false;
              break;
            }
          }
        }
      } catch (_) {
        // Preserve the original upload error when the object cannot be read.
      }
      if (!identicalUpload) rethrow;
    }
    checkAccount(userId);
  }

  static Future<Uint8List?> downloadForReport(String reportId) async {
    final userId = AuthService.current?.id;
    if (userId == null) throw StateError('Sign in to view the report photo.');
    checkAccount(userId);
    final record = await BackendService.client
        .from('reports')
        .select('initial_photo_path')
        .eq('id', reportId)
        .maybeSingle()
        .timeout(const Duration(seconds: 20));
    checkAccount(userId);
    final path = record?['initial_photo_path'] as String?;
    if (path == null || path.isEmpty) return null;
    final data = await BackendService.client.storage
        .from(bucket)
        .download(path)
        .timeout(const Duration(seconds: 20));
    checkAccount(userId);
    return Uint8List.fromList(data);
  }
}
