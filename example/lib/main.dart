import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_cpcl_utils/flutter_cpcl_utils.dart';

import 'export_file.dart';

void main() => runApp(const PreviewExampleApp());

enum LabLabel { invoice, delivery, prescription, product, calibration }

/// Synthetic business fixtures. No customer information or physical print
/// transport is used in the lab.
CpclGenerator labGenerator(LabLabel sample, CpclPrinterProfile profile) {
  final d = profile.dots;
  final w = profile.widthDots, h = profile.heightDots;
  final commands = <CpclCommand>[
    CpclBox(x0: d(1), y0: d(1), x1: w - d(1), y1: h - d(1)),
  ];
  void text(double y, String value) => commands.add(
    CpclRenderedText(
      x: d(4),
      y: d(y),
      text: value,
      options: CpclRenderedTextOptions(
        style: TextStyle(fontSize: d(2.8).toDouble(), color: Colors.black),
        pixelRatio: 1,
        maxWidth: (w - d(8)).toDouble(),
      ),
    ),
  );
  void barcode(double y, String data) => commands.add(
    CpclBarcode(
      x: d(5),
      y: d(y),
      data: data,
      options: CpclBarcodeOptions(
        width: profile.dpi == 300 ? 3 : 2,
        height: d(9),
      ),
    ),
  );
  void qr(double y, String payload) => commands.add(
    CpclQrCode(
      x: d(8),
      y: d(y),
      data: payload,
      options: CpclQrCodeOptions(unit: profile.dpi == 300 ? 6 : 4),
    ),
  );
  switch (sample) {
    case LabLabel.invoice:
      text(4, 'DEMO PHARMACY • Invoice 001');
      text(10, r'Item A   2 x $3.50');
      text(16, r'Item B   1 x $4.00');
      text(22, r'Total: $11.00');
      barcode(31, 'INV001');
      qr(51, 'INV001');
    case LabLabel.delivery:
      text(4, 'DELIVERY • DEMO ORDER 42');
      text(10, 'Recipient: Demo Customer');
      text(16, 'Phone: 000 000 000');
      text(22, 'Address: Synthetic test address');
      text(28, r'COD: $11.00');
      barcode(37, 'ORDER42');
      qr(57, 'ORDER42');
    case LabLabel.prescription:
      text(4, 'DEMO PRESCRIPTION');
      text(10, 'Sample product label');
      text(16, 'Directions: Demo only');
      barcode(25, 'RX001');
    case LabLabel.product:
      text(4, 'Product A');
      text(10, 'SKU: SKU001');
      barcode(18, 'SKU001');
    case LabLabel.calibration:
      text(4, 'Calibration: ${profile.dpi} DPI');
      text(10, 'Measure the 20 mm square');
      commands.add(
        CpclBox(x0: d(5), y0: d(20), x1: d(25), y1: d(40), thickness: 2),
      );
      for (var i = 0; i <= 20; i += 2) {
        commands.add(
          CpclLine(
            x0: d(5 + i.toDouble()),
            y0: d(42),
            x1: d(5 + i.toDouble()),
            y1: d(i % 10 == 0 ? 46 : 44),
          ),
        );
      }
      qr(51, 'CALIBRATE');
  }
  return CpclGenerator(config: profile.configuration(), commands: commands);
}

CpclPrinterProfile labProfile(
  LabLabel sample,
  int dpi,
  CpclMedia media,
  double? pitch,
) {
  final size = switch (sample) {
    LabLabel.invoice => (80.0, 100.0),
    LabLabel.delivery => (80.0, 140.0),
    LabLabel.prescription => (60.0, 40.0),
    LabLabel.product => (50.0, 32.0),
    LabLabel.calibration => (60.0, 80.0),
  };
  return CpclPrinterProfile(
    widthMm: size.$1,
    heightMm: size.$2,
    dpi: dpi,
    media: media,
    dotsPerMm: pitch,
    speed: 3,
    tone: 1,
    contrast: 1,
    bytesPerSecond: 5000,
  );
}

class PreviewExampleApp extends StatelessWidget {
  const PreviewExampleApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'CPCL Print Lab',
    theme: ThemeData(useMaterial3: true, colorSchemeSeed: Colors.indigo),
    home: const _LabPage(),
  );
}

class _LabPage extends StatefulWidget {
  const _LabPage();
  @override
  State<_LabPage> createState() => _LabPageState();
}

class _LabPageState extends State<_LabPage> {
  LabLabel sample = LabLabel.delivery;
  int dpi = 203;
  CpclMedia media = CpclMedia.gap;
  final pitch = TextEditingController();
  final captured = TextEditingController();
  CpclVirtualJob? job;
  Uint8List? png;
  String? error;
  bool busy = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _generate();
    });
  }

  @override
  void dispose() {
    pitch.dispose();
    captured.dispose();
    super.dispose();
  }

  Future<void> _load(Future<CpclVirtualJob> Function() action) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
      job = null;
      png = null;
    });
    try {
      final result = await action();
      final rendered = result.canPreview ? (await result.render()).data : null;
      if (mounted) {
        setState(() {
          job = result;
          png = rendered;
        });
      }
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _generate() => _load(() async {
    final raw = pitch.text.trim();
    final profile = labProfile(
      sample,
      dpi,
      media,
      raw.isEmpty ? null : double.parse(raw),
    );
    return const CpclVirtualPrinter().fromGenerator(
      labGenerator(sample, profile),
      profile: profile,
    );
  });

  Future<void> _inspectCapture() => _load(() async {
    final hex = captured.text.replaceAll(RegExp(r'\s+'), '');
    if (hex.isEmpty ||
        hex.length.isOdd ||
        hex.length > 4 * 1024 * 1024 ||
        !RegExp(r'^[0-9A-Fa-f]+$').hasMatch(hex)) {
      throw const FormatException(
        'Enter valid hexadecimal CPCL bytes (max 2 MB).',
      );
    }
    final data = Uint8List(hex.length ~/ 2);
    for (var i = 0; i < data.length; i++) {
      data[i] = int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
    }
    return const CpclVirtualPrinter().inspect(data);
  });

  Future<void> _export(String extension) async {
    final selected = job;
    if (selected == null || busy) return;
    setState(() => busy = true);
    try {
      final String mime;
      final Uint8List data;
      if (extension == 'bin') {
        data = selected.bytes;
        mime = 'application/octet-stream';
      } else {
        final result = await selected.render(
          format: extension == 'pdf'
              ? CpclPreviewOutputFormat.pdf
              : CpclPreviewOutputFormat.png,
        );
        data = result.data;
        mime = result.mimeType;
      }
      final path = await exportFile('cpcl-sample.$extension', mime, data);
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Exported $path')));
      }
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final result = job;
    final preview = png;
    return Scaffold(
      appBar: AppBar(title: const Text('CPCL Print Lab')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text(
            'Virtual preview only • No hardware connection or printing.',
          ),
          const SizedBox(height: 16),
          Wrap(
            spacing: 12,
            runSpacing: 12,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              DropdownButton<LabLabel>(
                value: sample,
                onChanged: busy ? null : (v) => setState(() => sample = v!),
                items: [
                  for (final v in LabLabel.values)
                    DropdownMenuItem(value: v, child: Text(v.name)),
                ],
              ),
              DropdownButton<int>(
                value: dpi,
                onChanged: busy ? null : (v) => setState(() => dpi = v!),
                items: const [
                  DropdownMenuItem(value: 203, child: Text('203 DPI')),
                  DropdownMenuItem(value: 300, child: Text('300 DPI')),
                ],
              ),
              DropdownButton<CpclMedia>(
                value: media,
                onChanged: busy ? null : (v) => setState(() => media = v!),
                items: [
                  for (final v in CpclMedia.values)
                    DropdownMenuItem(value: v, child: Text(v.name)),
                ],
              ),
              SizedBox(
                width: 150,
                child: TextField(
                  controller: pitch,
                  enabled: !busy,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: const InputDecoration(
                    labelText: 'Custom dots/mm',
                    hintText: 'Default pitch',
                  ),
                ),
              ),
              FilledButton(
                onPressed: busy ? null : _generate,
                child: const Text('Generate sample'),
              ),
            ],
          ),
          ExpansionTile(
            title: const Text('Inspect captured hex bytes'),
            children: [
              TextField(
                controller: captured,
                enabled: !busy,
                maxLines: 4,
                decoration: const InputDecoration(hintText: 'Paste CPCL hex'),
              ),
              OutlinedButton(
                onPressed: busy ? null : _inspectCapture,
                child: const Text('Inspect captured job'),
              ),
            ],
          ),
          if (busy) const LinearProgressIndicator(),
          if (error != null)
            Text(
              error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          if (result != null) ...[
            ListTile(
              title: Text(
                '${result.widthDots ?? "?"} × ${result.heightDots ?? "?"} dots',
              ),
              subtitle: Text(
                '${result.byteCount} bytes • ${result.estimatedTransmission?.inMilliseconds ?? "Unknown"} ms estimated transfer only',
              ),
            ),
            Text(
              result.canPreview
                  ? 'Software reconstruction (not hardware certified)'
                  : 'Unsupported or malformed stream. No preview.',
            ),
            for (final d in result.diagnostics)
              ListTile(
                dense: true,
                title: Text(d.code),
                subtitle: Text(d.message),
              ),
            if (preview != null)
              Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 650),
                  child: Image.memory(
                    preview,
                    filterQuality: FilterQuality.none,
                  ),
                ),
              ),
            Wrap(
              spacing: 12,
              children: [
                OutlinedButton(
                  onPressed: busy ? null : () => _export('bin'),
                  child: const Text('Export exact bytes'),
                ),
                OutlinedButton(
                  onPressed: busy || !result.canPreview
                      ? null
                      : () => _export('png'),
                  child: const Text('Export PNG'),
                ),
                OutlinedButton(
                  onPressed: busy || !result.canPreview
                      ? null
                      : () => _export('pdf'),
                  child: const Text('Export PDF'),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
