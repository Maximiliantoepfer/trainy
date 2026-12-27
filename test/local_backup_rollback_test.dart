import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:trainy/services/app_database.dart';
import 'package:trainy/services/local_backup_service.dart';
import 'package:trainy/services/data_operation.dart';

import 'support/backup_fixture.dart';

// Keep all real file operations except for one simulated filesystem failure.
class _BlockedDirectory extends Fake implements Directory {
  _BlockedDirectory(this.directory, {required this.blockDeletion});

  final Directory directory;
  final bool blockDeletion;

  @override
  String get path => directory.path;

  @override
  Future<bool> exists() => directory.exists();

  @override
  Future<Directory> create({bool recursive = false}) =>
      directory.create(recursive: recursive);

  @override
  Future<Directory> rename(String newPath) async {
    if (!blockDeletion) throw const FileSystemException('Rename blocked');
    return directory.rename(newPath);
  }

  @override
  Future<FileSystemEntity> delete({bool recursive = false}) async {
    if (blockDeletion) throw const FileSystemException('Delete blocked');
    return directory.delete(recursive: recursive);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'export matches restore limits even for highly compressible content',
    () {
      const mb = 1024 * 1024;
      void check({
        int db = 83 * mb,
        List<int> images = const [12 * mb],
        int sensors = 1024 * mb,
      }) {
        LocalBackupService.checkExportSize(
          database: db,
          manifest: mb,
          images: images,
          sensors: sensors,
        );
      }

      check();
      final tooLarge = throwsA(
        isA<DataOperationFailure>().having(
          (e) => e.code,
          'code',
          'metadata-too-large',
        ),
      );
      expect(() => check(db: 83 * mb + 1), tooLarge);
      expect(() => check(db: mb, images: [12 * mb + 1]), tooLarge);
      check(images: List.filled(4997, 1));
      expect(() => check(images: List.filled(4998, 1)), tooLarge);
      expect(
        () => check(sensors: 1024 * mb + 1),
        throwsA(isA<DataOperationFailure>()),
      );
    },
  );
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
  late Directory root;
  late File original;
  late File archive;
  late LocalBackupService service;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('trainy-rollback-');
    await databaseFactory.setDatabasesPath(root.path);
    service = LocalBackupService(documentsDirectory: () async => root);
    archive = await service.exportZipFile();
    await AppDatabase.instance.setCatalogVersion('local');
    original = File(path.join(root.path, 'exercise_images', 'local.jpg'));
    await original.parent.create(recursive: true);
    await original.writeAsBytes([1, 2, 3]);
  });

  tearDown(() async {
    await AppDatabase.instance.close();
    await root.delete(recursive: true);
  });

  test('exercise photos round-trip with the current exercise table', () async {
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) async => root.path);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final db = await AppDatabase.instance.database;
    await db.insert('exercises', {
      'id': 'squat',
      'name': 'Lift',
      'description': '',
      'trackedFields': '{}',
      'defaultValues': '{}',
      'lastValues': '{}',
      'units': '{}',
    });
    await db.insert('exercise_images', {
      'id': 'photo',
      'exerciseId': 'squat',
      'relativePath': 'exercise_images/local.jpg',
      'isCover': 1,
    });
    final snapshot = await service.exportZipFile();
    await db.delete('exercise_images');
    await original.writeAsBytes([9]);
    await service.restoreZipFile(snapshot);

    final restored = await AppDatabase.instance.database;
    final photo = (await restored.query('exercise_images')).single;
    expect(photo['exerciseId'], 'squat');
    expect(photo['relativePath'], 'exercise_images/local.jpg');
    expect(await original.readAsBytes(), [1, 2, 3]);
  });

  test(
    'sparse backups preserve current training profiles and omit unused tables',
    () async {
      final db = await AppDatabase.instance.database;
      await db.insert('training_profiles_v2', {
        'id': 'gym',
        'name': 'Gym',
        'created_at_utc': 1,
        'updated_at_utc': 1,
      });
      final data = await backupData(service);
      final tables = data['tables'] as Map;
      expect(tables.values, everyElement(isNotEmpty));
      expect(tables, isNot(contains('workout_variants')));
      expect(tables, isNot(contains('cardio_sensor_samples')));
      expect(tables['training_profiles_v2'].single['name'], 'Gym');

      final snapshot = await service.exportZipFile(includeImages: false);
      await db.delete('training_profiles_v2');
      await service.restoreZipFile(snapshot);
      final restored = await AppDatabase.instance.database;
      expect(
        (await restored.query('training_profiles_v2')).single['id'],
        'gym',
      );
      expect(await restored.query('workout_variants_v2'), isEmpty);
    },
  );

  Future<bool> hasLocalData() async {
    final db = await AppDatabase.instance.database;
    await AppDatabase.instance.assertIntegrity(database: db);
    return (await db.query(
      'app_meta',
      where: 'key = ? AND value = ?',
      whereArgs: ['catalog_version', 'local'],
    )).isNotEmpty;
  }

  Future<void> restoreBlocking(String prefix, {bool deletion = false}) {
    final outer = Zone.current;
    return IOOverrides.runZoned(
      () => service.restoreZipFile(archive),
      createDirectory: (name) {
        final directory = outer.run(() => Directory(name));
        if (deletion ? name.startsWith(prefix) : name == prefix) {
          return _BlockedDirectory(directory, blockDeletion: deletion);
        }
        return directory;
      },
    );
  }

  for (final stage in ['original', 'replacement']) {
    test(
      'failed $stage image rename preserves local data and images',
      () async {
        final blocked =
            stage == 'original'
                ? original.parent.path
                : path.join(root.path, 'trainy_restore', 'exercise_images');
        await expectLater(
          restoreBlocking(blocked),
          throwsA(isA<FileSystemException>()),
        );
        expect(await hasLocalData(), isTrue);
        expect(await original.readAsBytes(), [1, 2, 3]);
      },
    );
  }

  test(
    'cleanup failure after the swap still reports a successful import',
    () async {
      await restoreBlocking(
        '${original.parent.path}.previous-',
        deletion: true,
      );
      expect(await hasLocalData(), isFalse);
      expect(await original.exists(), isFalse);
      expect(await original.parent.exists(), isTrue);
      expect(
        await Directory(path.join(root.path, 'trainy_restore')).exists(),
        isFalse,
      );
    },
  );
}
