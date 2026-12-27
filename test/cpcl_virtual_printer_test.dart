import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_cpcl_utils/flutter_cpcl_utils.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const virtual = CpclVirtualPrinter();

  test('profile calibrates physical size and supports opt-in media modes', () {
    final p203 = CpclPrinterProfile(
      widthMm: 80,
      heightMm: 140,
      bytesPerSecond: 5000,
    );
    final p300 = CpclPrinterProfile(
      widthMm: 80,
      heightMm: 140,
      dpi: 300,
      media: CpclMedia.blackMark,
    );
    final calibrated = CpclPrinterProfile(
      widthMm: 80,
      heightMm: 140,
      dpi: 300,
      dotsPerMm: 11.8,
      media: CpclMedia.continuous,
    );
    expect([p203.widthDots, p203.heightDots], [640, 1120]);
    expect([p300.widthDots, p300.heightDots], [960, 1680]);
    expect([calibrated.widthDots, calibrated.heightDots], [944, 1652]);
    expect(calibrated.configuration().autoForm, isFalse);
    expect(calibrated.bitmapPolarity, CpclBitmapPolarity.oneIsBlack);
    expect(
      ascii.decode(p203.linkOsMediaSetup()),
      contains('"media.sense_mode" "gap"'),
    );
    expect(
      ascii.decode(p300.linkOsMediaSetup()),
      contains('"media.sense_mode" "bar"'),
    );
    expect(
      ascii.decode(calibrated.linkOsMediaSetup()),
      contains('"media.type" "journal"'),
    );
    expect(p203.estimateTransmission(10000), const Duration(seconds: 2));
    expect(
      () => CpclPrinterProfile(widthMm: double.nan, heightMm: 40),
      throwsArgumentError,
    );
    expect(
      () => CpclPrinterProfile(widthMm: 1000, heightMm: 40),
      throwsArgumentError,
    );
  });

  test(
    'real captured CG and EG bytes render identically with embedded CR LF',
    () async {
      final source = img.Image(width: 24, height: 1);
      for (var x = 0; x < 24; x++) {
        final dark = ([0x0A, 0x0D, 0x20][x ~/ 8] & (1 << (7 - x % 8))) != 0;
        final v = dark ? 0 : 255;
        source.setPixelRgb(x, 0, v, v, v);
      }
      Future<CpclVirtualJob> job(bool expanded) async {
        final g = CpclGenerator()..initialize(const CpclLabelSize(80, 30));
        if (expanded) {
          g.expandedGraphics(8, 8, source);
        } else {
          g.bitmap(8, 8, source);
        }
        g.line(8, 15, 50, 15)
          ..form()
          ..print();
        return virtual.inspect(g.build());
      }

      final a = await job(false), b = await job(true);
      expect(
        a.canPreview,
        isTrue,
        reason: a.diagnostics.map((d) => d.message).join(';'),
      );
      expect(b.canPreview, isTrue);
      final p = img.decodePng((await a.render()).data)!;
      expect((await a.render()).data, (await b.render()).data);
      for (var x = 0; x < 24; x++) {
        expect(p.getPixel(x + 8, 8).r, source.getPixel(x, 0).r);
      }
      expect(p.getPixel(10, 15).r, 0);
      final copy = a.bytes;
      copy[0] = 0;
      expect(a.bytes[0], 33);
    },
  );

  test(
    'unknown commands, malformed framing, and multiple jobs fail closed',
    () {
      Uint8List raw(String s) => Uint8List.fromList(latin1.encode(s));
      const h = '! 0 203 203 50 1\r\nPAGE-WIDTH 80\r\n';
      for (final stream in [
        '${h}CG 3 1 0 0 A\r\nPRINT\r\n',
        '${h}VCG 1 1 0 0 A\r\nPRINT\r\n',
        '${h}UNKNOWN\r\nPRINT\r\n',
        '${h}LINE 0 0 10 0 1\r\n',
        '${h}B QR 2 2 M 2 U 4\r\nMA,x\r\nPRINT\r\n',
        '${h}LINE 0 0 10 0 1\r\nPRINT\r\n${h}PRINT\r\n',
      ]) {
        final job = virtual.inspect(raw(stream));
        expect(job.canPreview, isFalse, reason: stream);
        expect(job.diagnostics, isNotEmpty);
      }
    },
  );

  test(
    'native inline barcode and QR fields produce scanned PNG and PDF',
    () async {
      final profile = CpclPrinterProfile(
        widthMm: 80,
        heightMm: 80,
        bytesPerSecond: 2000,
      );
      final g = CpclGenerator(
        config: profile.configuration(),
        commands: const [
          CpclText(x: 40, y: 20, text: 'Native inline text'),
          CpclBarcode(
            x: 40,
            y: 90,
            data: 'SKU12345',
            options: CpclBarcodeOptions(width: 3, height: 80),
          ),
          CpclQrCode(
            x: 40,
            y: 230,
            data: 'ORDER-2026-0001',
            options: CpclQrCodeOptions(unit: 6),
          ),
        ],
      );
      final job = await virtual.fromGenerator(g, profile: profile);
      expect(
        job.canPreview,
        isTrue,
        reason: job.diagnostics.map((d) => d.message).join(';'),
      );
      expect(job.byteCount, (await g.buildAsync()).length);
      expect(job.estimatedTransmission, isNotNull);
      expect(job.diagnostics.map((d) => d.code), contains('approximate_font'));
      expect(job.diagnostics.map((d) => d.code), isNot(contains('quiet_zone')));
      final png = await job.render();
      final pdf = await job.render(format: CpclPreviewOutputFormat.pdf);
      expect(latin1.decode(pdf.data.take(4).toList()), '%PDF');
      final image = img.decodePng(png.data)!;
      expect([image.width, image.height], [640, 640]);
      // An independent scanner can consume exactly these produced bytes in QA.
      final folder = Platform.environment['CPCL_QA_OUTPUT'];
      if (folder != null) {
        await Directory(folder).create(recursive: true);
        await File('$folder/native-symbols.png').writeAsBytes(png.data);
        await File('$folder/native-symbols.pdf').writeAsBytes(pdf.data);
        await File('$folder/native-symbols.bin').writeAsBytes(job.bytes);
      }
    },
  );

  test(
    'clipping and quiet-zone collisions are explicit; profile mismatch fails',
    () async {
      final g = CpclGenerator(
        config: const CpclConfiguration(printWidth: 120, labelLength: 100),
        commands: const [
          CpclQrCode(
            x: 2,
            y: 2,
            data: 'A',
            options: CpclQrCodeOptions(unit: 3),
          ),
          CpclLine(x0: 1, y0: 4, x1: 100, y1: 4),
          CpclBox(x0: 90, y0: 70, x1: 150, y1: 110),
        ],
      );
      final job = await virtual.fromGenerator(g);
      expect(job.canPreview, isTrue);
      expect(
        job.diagnostics.map((d) => d.code),
        containsAll(['quiet_zone', 'clipping']),
      );
      final mismatched = await virtual.fromGenerator(
        g,
        profile: CpclPrinterProfile(widthMm: 80, heightMm: 80),
      );
      expect(mismatched.canPreview, isFalse);
      expect(mismatched.diagnostics.last.code, 'profile_mismatch');
    },
  );
}
