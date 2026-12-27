import 'dart:convert';
import 'dart:typed_data';

import 'commands.dart';
import 'options.dart';

/// Media handling is device-specific; never change printer state implicitly.
enum CpclMedia { gap, blackMark, continuous }

/// CPCL's standard CG/EG polarity is a black dot for a set bit.
enum CpclBitmapPolarity { oneIsBlack }

/// Reusable geometry and print settings. Nominal DPI is written to the
/// session header; calibrated pitch independently converts mm to dots.
class CpclPrinterProfile {
  CpclPrinterProfile({
    required this.widthMm,
    required this.heightMm,
    this.dpi = 203,
    double? dotsPerMm,
    this.media = CpclMedia.gap,
    this.speed,
    this.tone,
    this.contrast,
    this.bytesPerSecond,
  }) : dotsPerMm =
           dotsPerMm ??
           (dpi == 203
               ? 8
               : dpi == 300
               ? 12
               : dpi / 25.4) {
    requirePositive(widthMm, 'widthMm');
    requirePositive(heightMm, 'heightMm');
    requireRange(dpi, 1, 9600, 'dpi');
    requirePositive(this.dotsPerMm, 'dotsPerMm');
    requireRange(widthDots, 1, 7992, 'widthDots');
    requireRange(heightDots, 1, 65535, 'heightDots');
    if (speed != null) requireRange(speed!, 0, 5, 'speed');
    if (tone != null) requireRange(tone!, 0, 3, 'tone');
    if (contrast != null) requireRange(contrast!, 0, 3, 'contrast');
    if (bytesPerSecond != null) {
      requirePositive(bytesPerSecond!, 'bytesPerSecond');
    }
  }

  final double widthMm, heightMm, dotsPerMm;
  final int dpi;
  final CpclMedia media;
  final int? speed, tone, contrast;
  final double? bytesPerSecond;
  CpclBitmapPolarity get bitmapPolarity => CpclBitmapPolarity.oneIsBlack;

  int dots(double mm) {
    requireNonNegative(mm, 'mm');
    final value = mm * dotsPerMm;
    if (!value.isFinite || value > 65535) {
      throw ArgumentError.value(mm, 'mm', 'Outside CPCL dot dimensions');
    }
    return value.round();
  }

  int get widthDots => dots(widthMm);
  int get heightDots => dots(heightMm);

  /// Build an independent label configuration, without configuring the device.
  CpclConfiguration configuration({int copies = 1, int offset = 0}) {
    requirePositive(copies, 'copies');
    requireNonNegative(offset, 'offset');
    return CpclConfiguration(
      printWidth: widthDots,
      labelLength: heightDots,
      horizontalDpi: dpi,
      verticalDpi: dpi,
      copies: copies,
      offset: offset,
      speed: speed,
      tone: tone,
      contrast: contrast,
      autoForm: media != CpclMedia.continuous,
    );
  }

  /// Explicit opt-in Link-OS media configuration. Verify firmware support
  /// before sending. Separate from the print job; no persistent save command.
  Uint8List linkOsMediaSetup() {
    final type = media == CpclMedia.continuous ? 'journal' : 'label';
    final sense = media == CpclMedia.gap ? 'gap' : 'bar';
    return Uint8List.fromList(
      ascii.encode(
        '! U1 setvar "media.type" "$type"\r\n'
        '! U1 setvar "media.sense_mode" "$sense"\r\n',
      ),
    );
  }

  /// Transmission-only estimate, based on a measured or chosen throughput.
  Duration? estimateTransmission(int byteCount) {
    requireNonNegative(byteCount, 'byteCount');
    final rate = bytesPerSecond;
    return rate == null
        ? null
        : Duration(
            microseconds: (byteCount / rate * Duration.microsecondsPerSecond)
                .ceil(),
          );
  }
}
