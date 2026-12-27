import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:image/image.dart' as img;

import 'commands.dart';
import 'rendered_text_options.dart';

/// Zebra CPCL Link-OS graphics fields use a 3-digit ByteWidth (0..999)
/// and a 5-digit Height (0..65535). Empty rasters are not printable.
void _validateDimensions(int width, int height) {
  requireRange(width, 1, 999 * 8, 'image.width');
  requireRange(height, 1, 65535, 'image.height');
}

/// Internal, shared rasterizer. Preview and printer bytes derive from
/// precisely the same one-bit image, including padded white columns.
RasterizedCpclBitmap rasterizeCpclBitmap(
  img.Image source, {
  required int threshold,
}) {
  requireRange(threshold, 0, 255, 'threshold');
  _validateDimensions(source.width, source.height);
  final gray = img.grayscale(img.Image.from(source));
  final widthBytes = (gray.width + 7) ~/ 8;
  final bytes = Uint8List(widthBytes * gray.height);

  for (var y = 0; y < gray.height; y++) {
    for (var x = 0; x < gray.width; x++) {
      final pixel = gray.getPixel(x, y);
      final alpha = pixel.aNormalized.toDouble().clamp(0.0, 1.0);
      if (alpha == 0) continue;
      // The threshold is specified on the 8-bit scale, even for a 1-, 16-,
      // or floating-point image. Composite straight alpha onto white stock.
      final intensity = pixel.rNormalized.toDouble().clamp(0.0, 1.0) * 255;
      final composited = intensity * alpha + 255 * (1 - alpha);
      if (composited <= threshold) {
        bytes[y * widthBytes + (x ~/ 8)] |= 1 << (7 - x % 8);
      }
    }
  }
  return RasterizedCpclBitmap(
    widthBytes: widthBytes,
    height: gray.height,
    bytes: bytes,
  );
}

/// Internal one-bit bitmap (MSB first, one row per widthBytes).
class RasterizedCpclBitmap {
  const RasterizedCpclBitmap({
    required this.widthBytes,
    required this.height,
    required this.bytes,
  });

  final int widthBytes;
  final int height;
  final Uint8List bytes;

  int get width => widthBytes * 8;

  /// Decode the actual printer bitmap for a monochrome preview.
  img.Image toImage() {
    final mono = img.Image(width: width, height: height);
    for (var y = 0; y < height; y++) {
      for (var x = 0; x < width; x++) {
        final printed =
            (bytes[y * widthBytes + (x ~/ 8)] & (1 << (7 - x % 8))) != 0;
        final value = printed ? 0 : 255;
        mono.setPixelRgb(x, y, value, value, value);
      }
    }
    return mono;
  }
}

/// Render one exact Flutter text bitmap for both CPCL output and preview.
Future<img.Image> renderCpclText(
  String value, {
  required CpclRenderedTextOptions options,
}) async {
  if (value.isEmpty) {
    throw ArgumentError.value(value, 'value', 'Must not be empty');
  }
  requirePositive(options.pixelRatio, 'options.pixelRatio');
  requireNonNegative(options.padding, 'options.padding');
  requireRange(options.threshold, 0, 255, 'options.threshold');
  final maxWidth = options.maxWidth;
  if (maxWidth != null && (maxWidth.isNaN || maxWidth <= 0)) {
    throw ArgumentError.value(maxWidth, 'options.maxWidth', 'Must be positive');
  }

  final textPainter = TextPainter(
    text: TextSpan(text: value, style: options.style),
    textAlign: options.textAlign,
    textDirection: options.textDirection,
  );
  try {
    textPainter.layout(maxWidth: maxWidth ?? double.infinity);
    final padding = options.padding.ceil();
    final imageWidth = math.max(1, textPainter.width.ceil() + padding * 2);
    final imageHeight = math.max(1, textPainter.height.ceil() + padding * 2);
    final width = imageWidth * options.pixelRatio;
    final height = imageHeight * options.pixelRatio;
    // Validate before creating GPU/CPU surfaces; never silently truncate text.
    if (!width.isFinite ||
        !height.isFinite ||
        width > 999 * 8 ||
        height > 65535) {
      throw ArgumentError('Rendered text exceeds CPCL graphics dimensions.');
    }
    final outputWidth = width.ceil();
    final outputHeight = height.ceil();
    _validateDimensions(outputWidth, outputHeight);

    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.scale(options.pixelRatio, options.pixelRatio);
    canvas.drawRect(
      Rect.fromLTWH(0, 0, imageWidth.toDouble(), imageHeight.toDouble()),
      Paint()..color = options.backgroundColor,
    );
    textPainter.paint(canvas, Offset(options.padding, options.padding));
    final picture = recorder.endRecording();
    try {
      final rendered = await picture.toImage(outputWidth, outputHeight);
      try {
        // rawRgba is premultiplied; the image package expects straight alpha.
        // Otherwise translucent pixels are composited onto white twice.
        final byteData = await rendered.toByteData(
          format: ui.ImageByteFormat.rawStraightRgba,
        );
        if (byteData == null) {
          throw StateError('Failed to convert rendered text to bytes.');
        }
        return img.Image.fromBytes(
          width: outputWidth,
          height: outputHeight,
          bytes: byteData.buffer,
          bytesOffset: byteData.offsetInBytes,
          numChannels: 4,
          order: img.ChannelOrder.rgba,
        );
      } finally {
        rendered.dispose();
      }
    } finally {
      picture.dispose();
    }
  } finally {
    textPainter.dispose();
  }
}
