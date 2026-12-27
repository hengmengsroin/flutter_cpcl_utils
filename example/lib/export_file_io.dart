import 'dart:io';
import 'dart:typed_data';

Future<String> exportFile(String filename, String mime, Uint8List data) async {
  final dir = await Directory.systemTemp.createTemp('cpcl-print-lab-');
  final file = File('${dir.path}/$filename');
  await file.writeAsBytes(data, flush: true);
  return file.path;
}
