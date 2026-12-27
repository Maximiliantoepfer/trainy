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
      onConfigure: (db) => db.execute('PRAGMA foreign_keys=ON'),
      onCreate: _createPrevious,
      onUpgrade: DatabaseSchemaV2.upgrade,
    ),
  );

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('trainy-upgrade-');
    file = '${directory.path}/trainy_v2.db';
    await (await open(11)).close();
  });
  tearDown(() => directory.delete(recursive: true));

  test(
    'upgrade keeps history and replaces the mirror FK with the real workout',
    () async {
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
        expect(history['id'], 17);
        expect(history['workoutId'], 42);
        expect(history['valuesJson'], '{"reps":8}');
        expect(await db.rawQuery('PRAGMA foreign_key_check'), isEmpty);
        await expectLater(
          db.delete('workout_templates'),
          throwsA(isA<DatabaseException>()),
        );
        expect((await db.query('workout_templates')).single['id'], 'template');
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

  for (final (label, sql) in [
    ('missing current table', 'DROP TABLE pinned_charts'),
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
  await db.update('app_meta', {'value': '11'}, where: "key='schema_version'");
  await db.update('app_meta', {
    'value': DatabaseSchemaV2.previousRevision,
  }, where: "key='schema_revision'");
  await db.execute('DROP TABLE workout_entries');
  await db.execute('DROP INDEX idx_workout_templates_legacy_local');
  await db.execute(
    'CREATE UNIQUE INDEX idx_workout_templates_legacy_local ON workout_templates(legacy_local_id) WHERE legacy_local_id IS NOT NULL',
  );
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
  await db.execute('INSERT INTO workouts VALUES(42)');
  await db.execute('INSERT INTO exercises_in_workouts VALUES(42,5)');
  await db.insert('workout_entries', {
    'id': 17,
    'workoutId': 42,
    'exerciseId': 5,
    'timestamp': 1,
    'valuesJson': '{"reps":8}',
    'durationSeconds': 90,
  });
}
