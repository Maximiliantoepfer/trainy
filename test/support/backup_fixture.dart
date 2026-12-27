import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:trainy/services/local_backup_service.dart';

/// Use the actual export as the starting point for older schema fixtures.
Future<Map<String, dynamic>> backupData(LocalBackupService service) async {
  final file = await service.exportZipFile(includeImages: false);
  final archive = ZipDecoder().decodeBytes(
    await file.readAsBytes(),
    verify: true,
  );
  final manifest = jsonDecode(
    utf8.decode(archive.find('manifest.json')!.readBytes()!),
  );
  if (manifest['formatVersion'] != 3 ||
      archive.find('sensors.ndjson') == null) {
    throw StateError('Expected a streaming backup');
  }
  return jsonDecode(utf8.decode(archive.find('database.json')!.readBytes()!))
      as Map<String, dynamic>;
}

/// Recompute the manifest for a modified snapshot so validation reaches the
/// schema or row under test. Real round trips use the production ZIP writer.
Future<File> backupFixture(
  Directory directory,
  Map<String, dynamic> data, {
  int formatVersion = 3,
  bool includeSensors = true,
}) {
  final bytes = utf8.encode(jsonEncode(data));
  final manifest = utf8.encode(
    jsonEncode({
      'format': 'trainy-backup',
      'formatVersion': formatVersion,
      'dataEpoch': 2,
      'schemaVersion': data['schemaVersion'],
      'schemaRevision': data['schemaRevision'],
      'images': {},
      'includesImages': false,
      'database': {
        'path': 'database.json',
        'size': bytes.length,
        'sha256': sha256.convert(bytes).toString(),
      },
      if (includeSensors)
        'sensors': {
          'path': 'sensors.ndjson',
          'size': 0,
          'sha256': sha256.convert(const <int>[]).toString(),
        },
    }),
  );
  final archive =
      Archive()
        ..addFile(ArchiveFile('manifest.json', manifest.length, manifest))
        ..addFile(ArchiveFile('database.json', bytes.length, bytes));
  if (includeSensors) {
    archive.addFile(ArchiveFile('sensors.ndjson', 0, const <int>[]));
  }
  final zip = ZipEncoder().encodeBytes(archive);
  return File('${directory.path}/fixture.zip').writeAsBytes(zip);
}
