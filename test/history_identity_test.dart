import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:trainy/providers/progress_provider.dart';
import 'package:trainy/repositories/activity_repository.dart';
import 'package:trainy/services/app_database.dart';
import 'package:trainy/services/workout_entry_database.dart';

void main() {
  const workout = 'generated:plan|week:1';
  const exercise = 'catalog:press|left';
  const stamp = 1743818226000;
  final history = WorkoutEntryDatabase.instance;
  final activities = ActivityRepository();
  late ProgressProvider progress;
  late Database db;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    final dir = await Directory.systemTemp.createTemp('trainy-history-');
    await databaseFactory.setDatabasesPath(dir.path);
    progress = ProgressProvider();
    addTearDown(() async {
      progress.dispose();
      await AppDatabase.instance.close();
      await dir.delete(recursive: true);
    });
    db = await AppDatabase.instance.database;
    await db.insert('workout_templates', {
      'id': workout,
      'name': 'Strength',
      'created_at_utc': 1,
      'updated_at_utc': 1,
    });
    for (final id in [exercise, 'row']) {
      await db.insert('exercises', {
        'id': id,
        'name': id,
        for (final key in [
          'trackedFields',
          'lastValues',
          'defaultValues',
          'units',
        ])
          key: '{}',
      });
    }
  });

  Future<String> record(String name, {bool linked = true}) async {
    final session = await activities.startWorkoutActivity(
      workoutId: workout,
      nameSnapshot: name,
      activityType: 'strength',
      tags: const ['strength'],
      items: const [],
    );
    final id = session.sessionId;
    if (linked) {
      await progress.saveWorkoutEntries(
        workoutId: workout,
        sessionId: id,
        entryTimestamp: stamp,
        durationSeconds: 30,
        setsByExercise: const {
          exercise: [
            {'reps': '8'},
          ],
          'row': [
            {'reps': '6'},
          ],
        },
        persist: (entry) => activities.finishWorkout(id, entry: entry),
      );
    } else {
      await activities.finishWorkout(
        id,
        completion: const {'entryTimestamp': stamp},
      );
    }
    return id;
  }

  Future<void> saveUnlinked() => progress.saveWorkoutEntries(
    workoutId: workout,
    entryTimestamp: stamp,
    durationSeconds: 60,
    setsByExercise: const {
      exercise: [
        {'reps': '12'},
      ],
    },
  );

  Future<String> status(String id) async =>
      (await db.query(
            'activity_sessions',
            where: 'id=?',
            whereArgs: [id],
          )).single['status']
          as String;

  test(
    'same workout and timestamp keep edits and deletions isolated by session',
    () async {
      final first = await record('First');
      final second = await record('Second');
      await saveUnlinked();
      expect(progress.entries, hasLength(3));
      final unlinked = progress.entries.singleWhere((e) => e.sessionId == null);
      expect(unlinked.nameSnapshot, isNull);
      expect(unlinked.results[exercise]!['reps'], 12);
      await history.updateSessionDuration(
        workoutId: workout,
        timestamp: stamp,
        sessionId: first,
        durationSeconds: 45,
      );
      await history.updateMetric(
        workoutId: workout,
        timestamp: stamp,
        sessionId: first,
        exerciseId: exercise,
        field: 'reps',
        value: 10,
      );
      await history.updateExerciseValues(
        workoutId: workout,
        timestamp: stamp,
        sessionId: second,
        exerciseId: 'row',
        values: {'reps': 7},
      );
      await progress.refreshEntries();
      final a = progress.entries.singleWhere((e) => e.sessionId == first);
      final b = progress.entries.singleWhere((e) => e.sessionId == second);
      expect((a.nameSnapshot, a.durationSeconds), ('First', 45));
      expect((b.nameSnapshot, b.durationSeconds), ('Second', 30));
      expect(
        [a.results[exercise]!['reps'], a.results['row']!['reps']],
        [10, 6],
      );
      expect([b.results[exercise]!['reps'], b.results['row']!['reps']], [8, 7]);
      expect(
        progress.entries
            .singleWhere((e) => e.sessionId == null)
            .results[exercise]!['reps'],
        12,
      );
      await progress.deleteEntry(a);
      expect(await status(first), 'discarded');
      expect(await status(second), 'completed');
      expect(progress.entries, hasLength(2));
      await progress.deleteEntry(unlinked);
      expect(await status(second), 'completed');
      expect(progress.entries.single.sessionId, second);
      expect(await db.rawQuery('PRAGMA foreign_key_check'), isEmpty);
    },
  );

  test('unlinked history matches only the sole unclaimed snapshot', () async {
    final linked = await record('Linked');
    final old = await record('Old', linked: false);
    await saveUnlinked();
    final entry = progress.entries.singleWhere((e) => e.sessionId == null);
    expect(entry.nameSnapshot, 'Old');
    await progress.deleteEntry(entry);
    expect(await status(old), 'discarded');
    expect(await status(linked), 'completed');
    expect(progress.entries.single.sessionId, linked);
  });

  test('ambiguous unlinked history leaves both activities intact', () async {
    final a = await record('A', linked: false);
    final b = await record('B', linked: false);
    await saveUnlinked();
    expect(progress.entries.single.nameSnapshot, isNull);
    await progress.deleteEntry(progress.entries.single);
    expect(await status(a), 'completed');
    expect(await status(b), 'completed');
    expect(progress.entries, isEmpty);
  });
}
