import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;

/// Embedded pictures should stay below this (server hand-off).
const _maxBytes = 150 * 1024;

/// The data URI that embeds a picture file in a Markdown source, or null if
/// the format is not supported. Runs in an isolate: large photos take a
/// moment.
Future<String?> embeddedImageUri(Uint8List bytes) => compute(_convert, bytes);

String? _convert(Uint8List bytes) {
  final mime = switch (img.findFormatForData(bytes)) {
    img.ImageFormat.png => 'image/png',
    img.ImageFormat.jpg => 'image/jpeg',
    img.ImageFormat.gif => 'image/gif',
    _ => null,
  };
  if (mime != null && bytes.length <= _maxBytes) {
    return 'data:$mime;base64,${base64.encode(bytes)}';
  }
  final img.Image picture;
  try {
    final decoded = img.decodeImage(bytes);
    if (decoded == null) return null;
    picture = img.bakeOrientation(decoded);
  } catch (_) {
    return null; // damaged file
  }
  // 1200 px fill the text width of an A4 page at 180 dpi. Smaller only if
  // the size limit demands it; the last width is used in any case.
  late Uint8List jpeg;
  for (final width in const [1200, 900, 600]) {
    final scaled = picture.width > width
        ? img.copyResize(
            picture,
            width: width,
            interpolation: img.Interpolation.average,
          )
        : picture;
    // JPEG has no transparency: put the picture on white.
    final page = img.Image(width: scaled.width, height: scaled.height)
      ..clear(img.ColorRgb8(255, 255, 255));
    jpeg = img.encodeJpg(img.compositeImage(page, scaled), quality: 80);
    if (jpeg.length <= _maxBytes) break;
  }
  return 'data:image/jpeg;base64,${base64.encode(jpeg)}';
}
