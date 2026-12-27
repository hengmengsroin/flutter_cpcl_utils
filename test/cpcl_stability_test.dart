import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_cpcl_utils/flutter_cpcl_utils.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

const config = CpclConfiguration(printWidth: 400, labelLength: 100);

class FailOnce extends CpclCommand {
  int calls = 0;
  @override
  void apply(CpclGenerator generator) {
    generator.rawCommand('TEXT 0 0 1 1 exact');
    if (++calls == 1) throw StateError('failed');
  }
}

class Controlled extends CpclCommand {
  final release = Completer<void>();
  int calls = 0;
  @override
  bool get requiresAsync => true;
  @override
  void apply(CpclGenerator generator) => throw StateError('async only');
  @override
  Future<void> applyAsync(CpclGenerator generator) async {
    calls++;
    await release.future;
    generator.rawCommand('TEXT 0 0 1 1 exact');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'failed sync and async builds roll back partial command stream',
    () async {
      for (final asynchronous in [false, true]) {
        final command = FailOnce();
        final g = CpclGenerator(config: config, commands: [command])
          ..rawCommand('PREFIX');
        if (asynchronous) {
          await expectLater(g.buildAsync(), throwsStateError);
        } else {
          expect(g.build, throwsStateError);
        }
        final bytes = asynchronous ? await g.buildAsync() : g.build();
        final expected = CpclGenerator(
          config: config,
          commands: const [CpclText(x: 1, y: 1, text: 'exact')],
        )..rawCommand('PREFIX');
        expect(bytes, expected.build());
        expect(command.calls, 2);
      }
    },
  );

  test(
    'concurrent async builds share execution but not byte buffers',
    () async {
      final command = Controlled();
      final g = CpclGenerator(config: config, commands: [command]);
      final first = g.buildAsync();
      final second = g.buildAsync();
      expect(g.build, throwsStateError);
      expect(g.reset, throwsStateError);
      command.release.complete();
      final a = await first;
      final b = await second;
      expect(a, b);
      expect(identical(a, b), isFalse);
      expect(command.calls, 1);
      a[0] = 0;
      expect(b[0], 33);
      expect(await g.buildAsync(), b);
    },
  );

  test('empty barcode fails before mutating command stream', () {
    final g = CpclGenerator()..rawCommand('PREFIX');
    expect(() => g.barcode(0, 0, ''), throwsArgumentError);
    expect(() => g.verticalBarcode(0, 0, ''), throwsArgumentError);
    expect(g.preview(), 'PREFIX\r\n');
  });

  test('CG and EG use normalized 16-bit intensity and white padding', () {
    final source =
        img.Image(
            width: 2,
            height: 1,
            format: img.Format.uint16,
            numChannels: 4,
          )
          ..setPixelRgba(0, 0, 6553, 6553, 6553, 65535)
          ..setPixelRgba(1, 0, 52428, 52428, 52428, 65535);
    final g = CpclGenerator()..bitmap(0, 0, source);
    expect(latin1.decode(g.build()), 'CG 1 1 0 0 \x80\r\n');
    final eg = CpclGenerator()..expandedGraphics(0, 0, source);
    expect(eg.preview(), 'EG 1 1 0 0 80\r\n');
  });

  test('transparent pixels stay white even at highest threshold', () {
    final source = img.Image(width: 2, height: 1, numChannels: 4)
      ..setPixelRgba(0, 0, 0, 0, 0, 0)
      ..setPixelRgba(1, 0, 255, 255, 255, 255);
    final g = CpclGenerator()..bitmap(0, 0, source, threshold: 255);
    expect(latin1.decode(g.build()), 'CG 1 1 0 0 \x40\r\n');
  });

  test('CG and EG reject a width beyond CPCL ByteWidth limit', () {
    final g = CpclGenerator()..rawCommand('PREFIX');
    final oversize = img.Image(width: 7993, height: 1);
    expect(() => g.bitmap(0, 0, oversize), throwsArgumentError);
    expect(() => g.expandedGraphics(0, 0, oversize), throwsArgumentError);
    expect(g.preview(), 'PREFIX\r\n');
  });

  test(
    'rendered text preview matches actual printed monochrome bits',
    () async {
      final g = CpclGenerator(
        config: config,
        commands: const [
          CpclRenderedText(
            x: 3,
            y: 2,
            text: 'Ag',
            options: CpclRenderedTextOptions(
              style: TextStyle(fontSize: 16, color: Color(0xFFFFFFFF)),
              backgroundColor: Color(0xFFFF0000),
              pixelRatio: 1,
              padding: 2,
              threshold: 127,
            ),
          ),
        ],
      );
      final bytes = await g.buildAsync();
      final header = RegExp(
        r'CG (\d+) (\d+) (\d+) (\d+) ',
      ).firstMatch(latin1.decode(bytes))!;
      final widthBytes = int.parse(header.group(1)!);
      final height = int.parse(header.group(2)!);
      final png = img.decodePng(
        await CpclPreviewService.renderPngFromGenerator(g, pixelRatio: 1),
      )!;
      for (var y = 0; y < height; y++) {
        for (var x = 0; x < widthBytes * 8; x++) {
          final printed =
              bytes[header.end + y * widthBytes + x ~/ 8] &
                  (1 << (7 - x % 8)) !=
              0;
          expect(
            png.getPixel(x + 3, y + 2).r,
            printed ? 0 : 255,
            reason: 'pixel $x,$y',
          );
        }
      }
    },
  );

  test('fixed-ratio barcodes ignore CPCL ratio code in preview', () async {
    Future<List<int>> bitmap(CpclBarcodeType type, int ratio) =>
        CpclPreviewService.renderPngFromGenerator(
          CpclGenerator(
            config: config,
            commands: [
              CpclBarcode(
                x: 4,
                y: 4,
                data: 'ABC',
                options: CpclBarcodeOptions(
                  type: type,
                  ratio: ratio,
                  height: 30,
                ),
              ),
            ],
          ),
          pixelRatio: 1,
        );
    expect(
      await bitmap(CpclBarcodeType.code128, 1),
      await bitmap(CpclBarcodeType.code128, 30),
    );
    expect(
      await bitmap(CpclBarcodeType.code39, 1),
      await bitmap(CpclBarcodeType.code39, 20),
    );
    expect(
      await bitmap(CpclBarcodeType.code39, 1),
      isNot(await bitmap(CpclBarcodeType.code39, 3)),
    );
  });

  testWidgets('configless preview reports error without unhandled future', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: CpclPreview(generator: CpclGenerator())),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
  });
}
