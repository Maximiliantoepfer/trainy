import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:trainy/services/app_database.dart';
import 'package:trainy/services/database_schema_v2.dart';
import 'package:trainy/services/local_backup_service.dart';

import 'support/backup_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
  late Directory directory;
  late LocalBackupService service;
  late Map<String, dynamic> data;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('trainy-import-');
    await databaseFactory.setDatabasesPath(directory.path);
    service = LocalBackupService(documentsDirectory: () async => directory);
    final db = await AppDatabase.instance.database;
    await db.insert('workout_templates', {
      'id': 'generated:history',
      'name': 'Original',
      'primary_goal_code': 'strength',
      'created_at_utc': 1,
      'updated_at_utc': 1,
    });
    await db.insert('exercises', {
      'id': 'exercise:7',
      'name': 'Lift',
      'description': '',
      'trackedFields': '{}',
      'defaultValues': '{}',
      'lastValues': '{}',
      'units': '{}',
    });
    await db.insert('workout_entries', {
      'id': 'entry',
      'workoutId': 'generated:history',
      'exerciseId': 'exercise:7',
      'timestamp': 123,
      'valuesJson': '{"reps": 8}',
      'durationSeconds': 180,
    });
    data = await backupData(service);
    await db.update('workout_templates', {'name': 'Local'});
  });

  tearDown(() async {
    await AppDatabase.instance.close();
    await directory.delete(recursive: true);
  });

  Future<void> checkWorkout(String name) async {
    final db = await AppDatabase.instance.database;
    expect(await db.getVersion(), DatabaseSchemaV2.schemaVersion);
    expect((await db.query('workout_templates')).single['name'], name);
    final entry = (await db.query('workout_entries')).single;
    expect(entry['workoutId'], 'generated:history');
    expect(entry['exerciseId'], 'exercise:7');
    expect(entry['valuesJson'], '{"reps": 8}');
    await AppDatabase.instance.assertIntegrity();
  }

  void previousSchema([int version = 11]) {
    data['schemaVersion'] = version;
    data['schemaRevision'] =
        version == 11
            ? DatabaseSchemaV2.schema11Revision
            : DatabaseSchemaV2.schema12Revision;
    final tables = data['tables'];
    tables['workout_templates'].single['legacy_local_id'] = 41;
    tables['exercises'].single['id'] = 7;
    tables['workout_entries'].single.addAll({
      'id': 3,
      'workoutId': 41,
      'exerciseId': 7,
    });
  }

  test(
    'schema 12 ZIP resolves the workout and personal exercise IDs',
    () async {
      previousSchema(12);
      await service.restoreZipFile(await backupFixture(directory, data));
      await checkWorkout('Original');
      final saved = (await backupData(service))['tables'];
      expect(
        saved['workout_templates'].single,
        isNot(contains('legacy_local_id')),
      );
      expect(saved['workout_entries'].single['id'], '3');
    },
  );

  Future<void> expectRejected({int format = 3, bool sensors = true}) async {
    final file = await backupFixture(
      directory,
      data,
      formatVersion: format,
      includeSensors: sensors,
    );
    await expectLater(service.restoreZipFile(file), throwsFormatException);
    await checkWorkout('Local');
  }

  test('only schema 11 imports repair obsolete generated labels', () async {
    data['tables']['workout_templates'].single['name'] = 'pullLegs';
    await service.restoreZipFile(await backupFixture(directory, data));
    await checkWorkout('pullLegs');
    previousSchema();
    await service.restoreZipFile(await backupFixture(directory, data));
    await checkWorkout('Pull + Legs');
  });

  test(
    'schema 11 empty retired tables and seed markers are discarded',
    () async {
      previousSchema();
      final tables = data['tables'] as Map;
      tables['workout_session_group_selections'] = [];
      tables['workouts'] = [
        {'id': 41, 'name': 'Original'},
      ];
      tables['exercises_in_workouts'] = [
        {'workoutId': 41, 'exerciseId': 7},
      ];
      tables['seeded_standards'] = [
        {'key': 'squat'},
      ];
      tables['cardio_sensor_samples'] = [];
      final settings = tables['user_settings'].single;
      settings['sync_enabled'] = 1;
      settings['last_sync_millis'] = 123;
      await service.restoreZipFile(await backupFixture(directory, data));
      await checkWorkout('Original');
      final migrated = await backupData(service);
      expect(migrated['schemaVersion'], DatabaseSchemaV2.schemaVersion);
      expect(migrated['schemaRevision'], DatabaseSchemaV2.schemaRevision);
      final saved = migrated['tables'] as Map;
      expect(saved, isNot(contains('workout_session_group_selections')));
      expect(saved, isNot(contains('seeded_standards')));
      expect(saved['user_settings'].single['sync_enabled'], 0);
      expect(saved['user_settings'].single['last_sync_millis'], 0);
      await service.restoreZipFile(
        await service.exportZipFile(includeImages: false),
      );
      await checkWorkout('Original');
    },
  );

  test(
    'rejects retired data, malformed tables and unknown names before the swap',
    () async {
      previousSchema();
      final tables = data['tables'] as Map;
      tables['workouts'] = [
        {'id': 404, 'name': 'Unmapped'},
      ];
      await expectRejected();
      tables.remove('workouts');
      const retired = 'workout_session_group_selections';
      tables[retired] = [
        {'sessionId': 12, 'workoutGroupId': 5, 'groupVariantId': 2},
      ];
      await expectRejected();
      tables[retired] = null;
      await expectRejected();
      tables.remove(retired);
      tables['unrecognized'] = [];
      await expectRejected();
    },
  );

  test(
    'current backups must use current tables and include the sensor stream',
    () async {
      await expectRejected(sensors: false);
      data['tables']['cardio_sensor_samples'] = [
        {'sequence': 1},
      ];
      await expectRejected();
      data['tables'].remove('cardio_sensor_samples');
      data['tables']['workout_session_group_selections'] = [];
      await expectRejected();
      data['tables'] = {};
      await expectRejected();
      data.remove('tables');
      await expectRejected();
    },
  );

  test(
    'rejects older ZIP formats, unsupported schemas and invalid revisions',
    () async {
      previousSchema();
      await expectRejected(format: 2, sensors: false);
      data['schemaRevision'] = 'unknown';
      await expectRejected();
      data['schemaVersion'] = 10;
      data['schemaRevision'] = '2026-10-20.10';
      await expectRejected();
    },
  );

  test('duplicate workout IDs cannot replace a row during restore', () async {
    final rows = data['tables']['workout_templates'] as List;
    rows.add({...rows.single as Map, 'name': 'Duplicate'});
    await expectLater(
      service.restoreZipFile(await backupFixture(directory, data)),
      throwsA(isA<DatabaseException>()),
    );
    await checkWorkout('Local');
  });

  test(
    'a broken workout reference leaves the original database intact',
    () async {
      data['tables']['workout_variants_v2'] = [
        {'id': 'invalid', 'workout_id': 'missing', 'name': 'Gym'},
      ];
      await expectLater(
        service.restoreZipFile(await backupFixture(directory, data)),
        throwsA(isA<DatabaseException>()),
      );
      await checkWorkout('Local');
    },
  );
}
