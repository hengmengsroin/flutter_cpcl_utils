import 'package:cpcl_print_lab/main.dart';
import 'package:flutter_cpcl_utils/flutter_cpcl_utils.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final dpi in [203, 300]) {
    for (final sample in LabLabel.values) {
      test('${sample.name} $dpi DPI reconstructs a valid job', () async {
        final profile = labProfile(sample, dpi, CpclMedia.gap, null);
        final g = labGenerator(sample, profile);
        final job = await const CpclVirtualPrinter().fromGenerator(
          g,
          profile: profile,
        );
        expect(
          job.canPreview,
          isTrue,
          reason: job.diagnostics.map((d) => d.message).join(';'),
        );
        expect(job.diagnostics.map((d) => d.code), isNot(contains('clipping')));
        expect(
          job.diagnostics.map((d) => d.code),
          isNot(contains('quiet_zone')),
        );
        final png = await job.render();
        expect(png.data.take(4), [137, 80, 78, 71]);
        final pdf = await job.render(format: CpclPreviewOutputFormat.pdf);
        expect(pdf.data.take(4), [37, 80, 68, 70]);
      });
    }
  }
}
