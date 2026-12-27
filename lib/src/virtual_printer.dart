import 'dart:typed_data';

import 'package:portakal_core/portakal_core.dart' as portakal;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import 'declarative_commands.dart';
import 'enums.dart';
import 'generator.dart';
import 'options.dart';
import 'preview.dart';
import 'printer_profile.dart';
import 'raster.dart';
import 'text_style.dart';

/// A single captured CPCL job and its software preflight. The byte snapshot
/// is authoritative; no actual transport or printer configuration occurs.
class CpclVirtualJob {
  CpclVirtualJob._(
    this._bytes,
    this._generator,
    this.diagnostics,
    this.profile,
  );
  final Uint8List _bytes;
  final CpclGenerator? _generator;
  final List<CpclLayoutDiagnostic> diagnostics;
  final CpclPrinterProfile? profile;

  Uint8List get bytes => Uint8List.fromList(_bytes);
  int get byteCount => _bytes.length;
  int? get widthDots => _generator?.config?.printWidth;
  int? get heightDots => _generator?.config?.labelLength;
  Duration? get estimatedTransmission =>
      profile?.estimateTransmission(byteCount);
  bool get canPreview => _generator != null;
  bool get hasPreflightWarnings =>
      diagnostics.any((d) => d.code != 'approximate_font');

  /// Produces PNG/PDF from only the captured raw bytes. Unsupported commands
  /// or untrustworthy framing fail closed instead of returning a misleading job.
  Future<CpclPreviewResponse> render({
    CpclPreviewOutputFormat format = CpclPreviewOutputFormat.png,
    int pixelRatio = 1,
  }) async {
    final g = _generator;
    if (g == null) {
      throw StateError('No reliable preview; inspect diagnostics.');
    }
    if (pixelRatio < 1 ||
        widthDots! * heightDots! * pixelRatio * pixelRatio > 16 * 1024 * 1024) {
      throw ArgumentError.value(
        pixelRatio,
        'pixelRatio',
        'Preview surface exceeds software limit',
      );
    }
    if (format == CpclPreviewOutputFormat.pdf && profile != null) {
      final png = await CpclPreviewService.renderPngFromGenerator(
        g,
        pixelRatio: pixelRatio.toDouble(),
      );
      final pdf = pw.Document();
      final pitch = profile!.dotsPerMm;
      pdf.addPage(
        pw.Page(
          pageFormat: PdfPageFormat(
            widthDots! / pitch * PdfPageFormat.mm,
            heightDots! / pitch * PdfPageFormat.mm,
            marginAll: 0,
          ),
          build: (_) => pw.SizedBox.expand(
            child: pw.Image(pw.MemoryImage(png), fit: pw.BoxFit.fill),
          ),
        ),
      );
      return CpclPreviewResponse(
        data: await pdf.save(),
        mimeType: format.mimeType,
      );
    }
    return CpclPreviewService.renderFromGenerator(
      g,
      outputFormat: format,
      pixelRatio: pixelRatio.toDouble(),
    );
  }
}

/// Byte-stream interpreter for the documented single-label subset emitted by
/// flutter_cpcl_utils. Portakal owns binary CG/EG framing and bit decoding;
/// its 1.4 parser lacks inline TEXT/QR/BARCODE, so these are narrowly mapped
/// from its already-framed text lines into our existing typed renderer.
class CpclVirtualPrinter {
  const CpclVirtualPrinter();

  Future<CpclVirtualJob> fromGenerator(
    CpclGenerator generator, {
    CpclPrinterProfile? profile,
  }) async => inspect(await generator.buildAsync(), profile: profile);

  CpclVirtualJob inspect(Uint8List input, {CpclPrinterProfile? profile}) {
    final data = Uint8List.fromList(input);
    final issues = <CpclLayoutDiagnostic>[];
    CpclVirtualJob fail(String code, String message, [int? line]) {
      issues.add(CpclLayoutDiagnostic(code, message, commandIndex: line));
      return CpclVirtualJob._(data, null, List.unmodifiable(issues), profile);
    }

    if (data.isEmpty || data.length > 2 * 1024 * 1024) {
      return fail('invalid_job', 'Missing or oversized print stream.');
    }
    try {
      final parsed = portakal.parseCPCLFromBytes(data);
      if (parsed.unrecoverableFramingError || parsed.warnings.isNotEmpty) {
        return fail('framing_error', parsed.warnings.join('; '));
      }
      final images = parsed.elements
          .whereType<portakal.ImageElement>()
          .iterator;
      final lines = parsed.scannedText
          .split('\n')
          .where((s) => s.trim().isNotEmpty)
          .toList();
      if (lines.length > 4096) return fail('invalid_job', 'Too many commands.');
      // Native payload character encoding is printer/firmware specific. Only
      // the generator's ASCII native subset is interpreted; Khmer raster CG
      // remains byte-exact and independent of resident font encoding.
      if (lines.any((line) => line.codeUnits.any((c) => c < 32 || c > 126))) {
        return fail(
          'unsupported_encoding',
          'Use raster text for non-ASCII native fields.',
        );
      }
      final header = RegExp(
        r'^! (\d+) (\d+) (\d+) (\d+) (\d+)$',
      ).firstMatch(lines.firstOrNull ?? '');
      if (header == null) {
        return fail(
          'invalid_header',
          'A single CPCL label session is required.',
        );
      }
      final offset = int.parse(header.group(1)!);
      final hDpi = int.parse(header.group(2)!);
      final vDpi = int.parse(header.group(3)!);
      final height = int.parse(header.group(4)!);
      final copies = int.parse(header.group(5)!);
      if (offset > 65535 ||
          hDpi < 1 ||
          hDpi > 9600 ||
          vDpi < 1 ||
          vDpi > 9600 ||
          height < 1 ||
          height > 65535 ||
          copies < 1 ||
          copies > 65535) {
        return fail('invalid_header', 'Invalid label geometry or copies.');
      }
      int? width;
      var finished = false, form = false;
      var mx = 1, my = 1;
      final commands = <CpclCommand>[];
      final textPattern = RegExp(
        r'^(TEXT(?:90|180|270)?) (\d+) (\d+) (\d+) (\d+) (.*)$',
      );
      final barcodePattern = RegExp(
        r'^(BARCODE|VBARCODE) (\S+) (\d+) (\d+) (\d+) (\d+) (\d+) (.+)$',
      );
      final qrPattern = RegExp(r'^B QR (\d+) (\d+) M (\d+) U (\d+)$');
      final qrPayload = RegExp(r'^([LMQH])A,(.+)$');
      int n(RegExpMatch m, int i) => int.parse(m.group(i)!);
      for (var i = 1; i < lines.length; i++) {
        final line = lines[i];
        if (finished) {
          return fail(
            'multiple_jobs',
            'Commands after PRINT are not supported.',
            i,
          );
        }
        if (form && line != 'PRINT') {
          return fail('unsupported_state', 'Only PRINT may follow FORM.', i);
        }
        final parts = line.trim().split(RegExp(r' +'));
        final op = parts.first;
        if (width == null && op != 'PAGE-WIDTH') {
          return fail(
            'invalid_header',
            'PAGE-WIDTH must follow the session header.',
            i,
          );
        }
        if (op == 'PAGE-WIDTH' && parts.length == 2 && width == null) {
          width = int.parse(parts[1]);
          if (width < 1 || width > 7992 || width * height > 16 * 1024 * 1024) {
            return fail(
              'invalid_header',
              'Label exceeds software preview geometry limit.',
              i,
            );
          }
        } else if (op == 'PRINT' && parts.length == 1) {
          finished = true;
        } else if (op == 'FORM' && parts.length == 1) {
          form = true;
        } else if (['CENTER', 'LEFT', 'RIGHT'].contains(op) &&
            (parts.length == 1 ||
                (op == 'CENTER' &&
                    parts.length == 2 &&
                    int.tryParse(parts[1]) != null))) {
          if (parts.length == 2 &&
              (int.parse(parts[1]) <= 0 || int.parse(parts[1]) > width!)) {
            return fail('invalid_state', 'Invalid center span.', i);
          }
          commands.add(CpclRawCommand(line));
        } else if (op == 'SETMAG' && parts.length == 3) {
          mx = int.parse(parts[1]);
          my = int.parse(parts[2]);
          if (mx == 0 && my == 0) {
            mx = 1;
            my = 1;
          }
          if (mx < 1 || mx > 16 || my < 1 || my > 16) {
            return fail('invalid_state', 'Invalid SETMAG.', i);
          }
        } else if ([
              'SPEED',
              'TONE',
              'CONTRAST',
              'PREFEED',
              'POSTFEED',
            ].contains(op) &&
            parts.length == 2) {
          final v = int.parse(parts[1]);
          final max = op == 'SPEED'
              ? 5
              : op == 'TONE' || op == 'CONTRAST'
              ? 3
              : 65535;
          if (v < 0 || v > max) {
            return fail('invalid_state', 'Invalid printer setting: $op.', i);
          }
          if (op == 'PREFEED' || op == 'POSTFEED') {
            issues.add(
              CpclLayoutDiagnostic(
                'physical_feed',
                'Media feed is not simulated.',
                commandIndex: i,
              ),
            );
          }
        } else if ([
          'CG',
          'EG',
          'COMPRESSED-GRAPHICS',
          'EXPANDED-GRAPHICS',
        ].contains(op)) {
          if (!images.moveNext()) {
            return fail(
              'framing_error',
              'Graphic could not be reconstructed.',
              i,
            );
          }
          final e = images.current;
          final bitmap = e.bitmap;
          // Portakal has already consumed exactly the declared payload bytes.
          commands.add(
            CpclBitmap(
              x: e.options.x!,
              y: e.options.y!,
              image: RasterizedCpclBitmap(
                widthBytes: bitmap.bytesPerRow,
                height: bitmap.height,
                bytes: bitmap.data,
              ).toImage(),
            ),
          );
        } else if (textPattern.hasMatch(line)) {
          final m = textPattern.firstMatch(line)!;
          final font = CpclFont.values.firstWhere((f) => f.value == n(m, 2));
          if (n(m, 3) > 16 ||
              n(m, 4) > 65535 ||
              n(m, 5) > 65535 ||
              m.group(6)!.length > 8191) {
            return fail(
              'invalid_command',
              'Native text exceeds preview limits.',
              i,
            );
          }
          commands.add(
            CpclText(
              x: n(m, 4),
              y: n(m, 5),
              text: m.group(6)!,
              style: CpclTextStyle(
                font: font,
                size: n(m, 3),
                rotation: CpclRotation.values.firstWhere(
                  (r) => r.textCommand == m.group(1),
                ),
                xMultiplier: mx,
                yMultiplier: my,
              ),
            ),
          );
        } else if (barcodePattern.hasMatch(line)) {
          final m = barcodePattern.firstMatch(line)!;
          final options = CpclBarcodeOptions(
            type: CpclBarcodeType.values.firstWhere(
              (t) => t.value == m.group(2),
            ),
            width: n(m, 3),
            ratio: n(m, 4),
            height: n(m, 5),
          );
          if ([n(m, 3), n(m, 5), n(m, 6), n(m, 7)].any((v) => v > 65535) ||
              m.group(8)!.length > 8191) {
            return fail('invalid_command', 'Barcode exceeds CPCL limits.', i);
          }
          final text = m.group(8)!;
          commands.add(
            op == 'BARCODE'
                ? CpclBarcode(
                    x: n(m, 6),
                    y: n(m, 7),
                    data: text,
                    options: options,
                  )
                : CpclVerticalBarcode(
                    x: n(m, 6),
                    y: n(m, 7),
                    data: text,
                    options: options,
                  ),
          );
        } else if (qrPattern.hasMatch(line)) {
          final m = qrPattern.firstMatch(line)!;
          if (i + 2 >= lines.length || lines[i + 2] != 'ENDQR') {
            return fail('invalid_command', 'Incomplete QR command.', i);
          }
          final p = qrPayload.firstMatch(lines[i + 1]);
          if (p == null ||
              n(m, 3) != 2 ||
              n(m, 4) < 1 ||
              n(m, 4) > 32 ||
              n(m, 1) > 65535 ||
              n(m, 2) > 65535) {
            return fail(
              'unsupported_qr',
              'Only automatic-mask Model 2 QR is simulated.',
              i,
            );
          }
          commands.add(
            CpclQrCode(
              x: n(m, 1),
              y: n(m, 2),
              data: p.group(2)!,
              options: CpclQrCodeOptions(
                ecc: CpclQrErrorCorrection.values.firstWhere(
                  (v) => v.value == p.group(1),
                ),
                model: 2,
                unit: n(m, 4),
              ),
            ),
          );
          i += 2;
        } else if (['LINE', 'BOX', 'INVERSE-LINE'].contains(op) &&
            parts.length == 6) {
          final v = parts.skip(1).map(int.parse).toList();
          if (v.any((n) => n < 0 || n > 65535) || v[4] < 1) {
            return fail('invalid_command', 'Invalid graphic coordinates.', i);
          }
          if (op == 'INVERSE-LINE') {
            if (v[1] != v[3] || v[2] <= v[0]) {
              return fail(
                'unsupported_visual',
                'Only horizontal inverse rectangles are simulated.',
                i,
              );
            }
            commands.add(
              CpclInverseLine(
                x: v[0],
                y: v[1],
                width: v[2] - v[0],
                height: v[4],
              ),
            );
          } else if (op == 'LINE') {
            commands.add(
              CpclLine(x0: v[0], y0: v[1], x1: v[2], y1: v[3], thickness: v[4]),
            );
          } else {
            if (v[2] < v[0] || v[3] < v[1]) {
              return fail('invalid_command', 'Reversed box coordinates.', i);
            }
            commands.add(
              CpclBox(x0: v[0], y0: v[1], x1: v[2], y1: v[3], thickness: v[4]),
            );
          }
        } else {
          return fail(
            'unsupported_command',
            'Unsupported CPCL command/state: $op.',
            i,
          );
        }
      }
      if (!finished || width == null || images.moveNext() || commands.isEmpty) {
        return fail('invalid_job', 'Incomplete or empty single-label job.');
      }
      if (profile != null &&
          (profile.widthDots != width ||
              profile.heightDots != height ||
              profile.dpi != hDpi ||
              profile.dpi != vDpi)) {
        return fail(
          'profile_mismatch',
          'Session geometry does not match the selected profile.',
        );
      }
      final generator = CpclGenerator(
        config: CpclConfiguration(
          printWidth: width,
          labelLength: height,
          copies: copies,
          offset: offset,
          horizontalDpi: hDpi,
          verticalDpi: vDpi,
          autoForm: form,
        ),
        commands: commands,
      );
      issues.addAll(CpclPreviewService.inspectLayout(generator));
      if (issues.any((d) => d.code == 'invalid_symbol')) {
        return fail('invalid_job', 'At least one symbol cannot be rendered.');
      }
      return CpclVirtualJob._(
        data,
        generator,
        List.unmodifiable(issues),
        profile,
      );
    } catch (_) {
      return fail('invalid_command', 'Malformed or unsupported CPCL data.');
    }
  }
}
