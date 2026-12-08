// ignore_for_file: deprecated_member_use, avoid_web_libraries_in_flutter

import 'dart:async';
import 'dart:convert';
import 'dart:html' as html;
import 'dart:typed_data';
import 'dart:ui' as ui;

const _maxPhotoBytes = 5 * 1024 * 1024;

Future<Uint8List?> pickTechnicianPhoto() async {
  final file = await _selectPhoto();

  if (file == null) return null;

  if (file.size == 0 || file.size > _maxPhotoBytes) {
    throw const FormatException(
      'Choose a non-empty JPG or PNG photo up to 5 MB.',
    );
  }

  final objectUrl = html.Url.createObjectUrlFromBlob(file);
  final image = html.ImageElement();
  final ready = Completer<void>();

  final loaded = image.onLoad.listen((_) {
    if (!ready.isCompleted) {
      ready.complete();
    }
  });

  final failed = image.onError.listen((_) {
    if (!ready.isCompleted) {
      ready.completeError(
        const FormatException(
          'This photo cannot be opened. '
          'Export a fresh JPG or PNG and try again.',
        ),
      );
    }
  });

  try {
    image.src = objectUrl;
    await ready.future;

    if (image.naturalWidth <= 0 || image.naturalHeight <= 0) {
      throw const FormatException(
        'The selected photo has invalid image dimensions.',
      );
    }

    // Generate fresh PNG data from the decoded image.
    final canvas = html.CanvasElement(
      width: image.naturalWidth,
      height: image.naturalHeight,
    );

    canvas.context2D.drawImage(image, 0, 0);

    final dataUrl = canvas.toDataUrl('image/png');
    const prefix = 'data:image/png;base64,';

    if (!dataUrl.startsWith(prefix)) {
      throw const FormatException('Could not convert this photo to PNG.');
    }

    final bytes = base64Decode(dataUrl.substring(prefix.length));

    if (bytes.isEmpty || bytes.length > _maxPhotoBytes) {
      throw const FormatException(
        'The converted photo exceeds 5 MB. '
        'Choose a smaller photo.',
      );
    }

    // Confirm Flutter can decode the exact bytes being returned.
    final codec = await ui.instantiateImageCodec(bytes);

    try {
      final frame = await codec.getNextFrame();
      frame.image.dispose();
    } finally {
      codec.dispose();
    }

    return bytes;
  } on FormatException {
    rethrow;
  } catch (_) {
    throw const FormatException(
      'This photo could not be decoded. '
      'Open it in Photos or Paint, save a fresh PNG, '
      'and upload that file.',
    );
  } finally {
    await loaded.cancel();
    await failed.cancel();
    html.Url.revokeObjectUrl(objectUrl);
  }
}

Future<html.File?> _selectPhoto() async {
  final input = html.FileUploadInputElement()
    ..accept = 'image/png,image/jpeg,.png,.jpg,.jpeg';

  final selected = Completer<html.File?>();

  final changed = input.onChange.listen((_) {
    if (selected.isCompleted) return;

    final files = input.files;

    selected.complete(files == null || files.isEmpty ? null : files.first);
  });

  final cancelled = input.on['cancel'].listen((_) {
    if (!selected.isCompleted) {
      selected.complete(null);
    }
  });

  try {
    input.click();
    return await selected.future;
  } finally {
    await changed.cancel();
    await cancelled.cancel();
  }
}
