import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:trainy/services/database_schema_v2.dart';

void main() {
  setUpAll(sqfliteFfiInit);
  late Directory directory;
  late String file;

  Future<Database> open(int version) => databaseFactoryFfi.openDatabase(
    file,
    options: OpenDatabaseOptions(
      version: version,
      onConfigure: DatabaseSchemaV2.configure,
      onOpen: (db) => db.execute('PRAGMA foreign_keys=ON'),
      onCreate: _createPrevious,
      onUpgrade: DatabaseSchemaV2.upgrade,
    ),
  );

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('trainy-upgrade-');
    file = '${directory.path}/trainy_v2.db';
  });
  tearDown(() => directory.delete(recursive: true));

  for (final version in [11, 12]) {
    test(
      'schema $version preserves plans and history on canonical IDs',
      () async {
        await (await open(version)).close();
        final db = await open(DatabaseSchemaV2.schemaVersion);
        try {
          expect(await db.getVersion(), DatabaseSchemaV2.schemaVersion);
          final tables = await db.rawQuery(
            "SELECT name FROM sqlite_master WHERE type='table'",
          );
          expect(
            tables
                .map((row) => row['name'])
                .toSet()
                .intersection(DatabaseSchemaV2.retiredTables.toSet()),
            isEmpty,
          );
          final history = (await db.query('workout_entries')).single;
          expect(history['id'], '17');
          expect(history['workoutId'], 'template');
          expect(history['exerciseId'], 'squat');
          expect(history['sessionId'], 'session');
          final item = (await db.query('activity_items')).single;
          expect(item['source_local_id'], 'squat');
          expect(item['session_group_id'], 'session:group:core');
          final snapshot = (await db.query('activity_session_groups')).single;
          expect(snapshot['id'], item['session_group_id']);
          expect(snapshot['plan_snapshot'], contains('"exerciseId":"squat"'));
          expect(
            (await db.query('activity_sessions')).single['source_local_id'],
            'template',
          );
          expect(
            (await db.query('workout_variants_v2')).single['workout_id'],
            'template',
          );
          expect((await db.query('exercises')).single['id'], 'squat');
          for (final name in ['exercise_items', 'workout_templates']) {
            expect(
              (await db.query(name)).single,
              isNot(contains('legacy_local_id')),
            );
          }
          final fresh = await databaseFactoryFfi.openDatabase(
            inMemoryDatabasePath,
            options: OpenDatabaseOptions(
              version: DatabaseSchemaV2.schemaVersion,
              onCreate: (db, _) => DatabaseSchemaV2.create(db),
            ),
          );
          try {
            const objects =
                "SELECT type, name, sql FROM sqlite_master WHERE name NOT LIKE 'sqlite_%' ORDER BY name";
            expect(await db.rawQuery(objects), await fresh.rawQuery(objects));
          } finally {
            await fresh.close();
          }
          expect(history['valuesJson'], '{"reps":8}');
          expect(await db.rawQuery('PRAGMA foreign_key_check'), isEmpty);
          await expectLater(
            db.delete('workout_templates'),
            throwsA(isA<DatabaseException>()),
          );
          expect(
            (await db.query('workout_templates')).single['id'],
            'template',
          );
          expect(
            (await db.query(
              'app_meta',
              where: "key='schema_revision'",
            )).single['value'],
            DatabaseSchemaV2.schemaRevision,
          );
        } finally {
          await db.close();
        }
      },
    );
  }

  for (final (label, sql) in [
    ('missing current table', 'DROP TABLE pinned_charts'),
    (
      'invalid snapshot',
      "UPDATE activity_session_groups SET plan_snapshot='not-json'",
    ),
    ('unmapped workout', 'INSERT INTO workouts(id) VALUES(99)'),
    (
      'historical selections',
      'INSERT INTO workout_session_slot_selections VALUES(2)',
    ),
    (
      'different revision',
      "UPDATE app_meta SET value='unknown' WHERE key='schema_revision'",
    ),
  ]) {
    test('unsupported data preserves the previous database: $label', () async {
      final original = await open(11);
      await original.execute(sql);
      await original.close();
      await expectLater(
        open(DatabaseSchemaV2.schemaVersion),
        throwsA(anything),
      );
      final preserved = await open(11);
      try {
        expect(await preserved.getVersion(), 11);
        expect((await preserved.query('workout_entries')).single['id'], 17);
        expect(await preserved.query('exercises_in_workouts'), hasLength(1));
        expect(await preserved.rawQuery('PRAGMA foreign_key_check'), isEmpty);
      } finally {
        await preserved.close();
      }
    });
  }
}

// Reproduce the old references without carrying another full copy of the schema.
Future<void> _createPrevious(Database db, int version) async {
  await DatabaseSchemaV2.create(db);
  await db.update('app_meta', {
    'value': '$version',
  }, where: "key='schema_version'");
  await db.update('app_meta', {
    'value':
        version == 11
            ? DatabaseSchemaV2.schema11Revision
            : DatabaseSchemaV2.schema12Revision,
  }, where: "key='schema_revision'");
  await db.execute('DROP TABLE workout_entries');
  await db.execute('DROP TABLE exercises');
  await db.execute(
    '''CREATE TABLE exercises(id INTEGER PRIMARY KEY,
     name TEXT,trackedFields TEXT,defaultValues TEXT,lastValues TEXT,units TEXT)''',
  );
  await db.execute(
    'ALTER TABLE workout_templates ADD COLUMN legacy_local_id INTEGER',
  );
  await db.execute(
    'ALTER TABLE exercise_items ADD COLUMN legacy_local_id INTEGER',
  );
  await db.execute(
    'CREATE UNIQUE INDEX idx_workout_templates_legacy_local ON workout_templates(legacy_local_id)',
  );
  if (version == 11) {
    for (final name in DatabaseSchemaV2.retiredTables) {
      if (name != 'exercises_in_workouts') {
        await db.execute('CREATE TABLE $name(id INTEGER PRIMARY KEY)');
      }
    }
    await db.execute(
      'CREATE TABLE exercises_in_workouts(workoutId INTEGER REFERENCES workouts(id), exerciseId INTEGER REFERENCES exercises(id))',
    );
    await db.execute(
      '''CREATE TABLE workout_entries(
    id INTEGER PRIMARY KEY, workoutId INTEGER REFERENCES workouts(id) ON DELETE RESTRICT,
    exerciseId INTEGER REFERENCES exercises(id), timestamp INTEGER, valuesJson TEXT,
    durationSeconds INTEGER, sessionId INTEGER REFERENCES workout_sessions(id) ON DELETE SET NULL)''',
    );
    await db.execute(
      'CREATE INDEX idx_entries_workout ON workout_entries(workoutId)',
    );
  } else {
    await db.execute('''CREATE TABLE workout_entries(
      id INTEGER PRIMARY KEY, workoutId INTEGER REFERENCES workout_templates(legacy_local_id) ON DELETE RESTRICT,
      exerciseId INTEGER REFERENCES exercises(id), timestamp INTEGER, valuesJson TEXT,
      durationSeconds INTEGER, sessionId INTEGER)''');
  }
  await db.insert('exercise_items', {
    'id': 'squat',
    'legacy_local_id': 5,
    'source_type': 'custom',
    'custom_name': 'Squat',
    'tracking_mode': 'strength',
    'created_at_utc': 1,
    'updated_at_utc': 1,
  });
  await db.insert('exercises', {
    'id': 5,
    'name': 'Squat',
    for (final key in ['trackedFields', 'defaultValues', 'lastValues', 'units'])
      key: '{}',
  });
  await db.insert('workout_templates', {
    'id': 'template',
    'legacy_local_id': 42,
    'name': 'Strength',
    'created_at_utc': 1,
    'updated_at_utc': 1,
  });
  await db.insert('workout_variants_v2', {
    'id': 'variant',
    'name': 'Variant',
    'workout_id': 'template',
  });
  if (version == 11) {
    await db.execute('INSERT INTO workouts VALUES(42)');
    await db.execute('INSERT INTO exercises_in_workouts VALUES(42,5)');
  }
  await db.insert('activity_sessions', {
    'id': 'session',
    'source_local_id': '42',
    'workout_id': 'template',
    'status': 'completed',
    'activity_type': 'strength',
    'name_snapshot': 'Strength',
    'created_at_utc': 1,
    'started_at_utc': 1,
    'timezone_offset_minutes': 0,
    'selection_snapshot':
        '{"entryTimestamp":1,"groups":{"1":2},"slots":{"3":5}}',
  });
  await db.insert('activity_session_groups', {
    'id': 'session:group:1',
    'session_id': 'session',
    'name_snapshot': 'Core',
    'plan_snapshot':
        '{"id":1,"sourceId":"core","selectedVariantId":2,"name":"Core",'
        '"variants":[{"id":2,"name":"Home","slots":[{"id":3,"exerciseId":5,"optional":false}]}]}',
  });
  await db.insert('activity_items', {
    'id': 'item',
    'source_local_id': '5',
    'session_id': 'session',
    'session_group_id': 'session:group:1',
    'display_name_snapshot': 'Squat',
  });
  await db.insert('workout_entries', {
    'id': 17,
    'workoutId': 42,
    'exerciseId': 5,
    'timestamp': 1,
    'valuesJson': '{"reps":8}',
    'durationSeconds': 90,
  });
}
