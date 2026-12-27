import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:trainy/models/workout.dart';
import 'package:trainy/providers/active_workout_provider.dart';
import 'package:trainy/providers/progress_provider.dart';
import 'package:trainy/repositories/activity_repository.dart';
import 'package:trainy/services/app_database.dart';

void main() {
  test(
    'failed history insert keeps sets resumable and retry commits once',
    () async {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      final dir = await Directory.systemTemp.createTemp('trainy-finish-');
      await databaseFactory.setDatabasesPath(dir.path);
      final repository = ActivityRepository();
      final active = ActiveWorkoutProvider(activityRepository: repository);
      final progress = ProgressProvider();
      addTearDown(() async {
        active.dispose();
        progress.dispose();
        await AppDatabase.instance.close();
        await dir.delete(recursive: true);
      });
      final db = await AppDatabase.instance.database;
      await db.insert('workouts', {'id': 5, 'name': 'Strength'});
      await db.insert('workout_sessions', {
        'id': 12,
        'workoutId': 5,
        'startedAt': 1,
        'snapshotJson': '{}',
      });
      for (final id in [1, 2]) {
        await db.insert('exercises', {
          'id': id,
          'name': 'Movement $id',
          'trackedFields': '{}',
          'lastValues': '{}',
          'defaultValues': '{}',
          'units': '{}',
        });
      }
      final session = await repository.startWorkoutActivity(
        localWorkoutId: 5,
        nameSnapshot: 'Strength',
        activityType: 'strength',
        tags: const ['strength'],
        items: [
          for (final id in [1, 2])
            ActivityItemSnapshotInput(
              localExerciseId: id,
              displayName: 'Movement $id',
            ),
        ],
      );
      active.start(
        workout: Workout(id: 5, name: 'Strength'),
        exercises: const [],
        sessionId: 12,
        activitySessionId: session.sessionId,
        activityItemIds: session.activityItemIds,
      );
      active.persistPlan();
      active.addSet(1, {'reps': '8', 'weight': '37.5'});
      active.addSet(2, {'reps': '5'});
      Future<void> save() => progress.saveWorkoutEntries(
        workoutId: 5,
        durationSeconds: 30,
        setsByExercise: active.setsByExercise,
        sessionId: active.sessionId,
        entryTimestamp: 43,
        persist:
            (entry) => active.completePersistedSession(
              entry: entry,
              completion: const {
                'partial': true,
                'workSets': 2,
                'plannedSets': 4,
              },
            ),
      );
      await db.execute("""
      CREATE TRIGGER simulate_full_disk BEFORE INSERT ON workout_entries
      WHEN NEW.exerciseId=2 BEGIN SELECT RAISE(ABORT,'disk full'); END
    """);
      await expectLater(save(), throwsA(isA<DatabaseException>()));
      expect(await db.query('workout_entries'), isEmpty);
      expect(
        (await db.query('workout_sessions')).single['completedAt'],
        isNull,
      );
      final recovery = (await repository.latestActiveWorkout())!;
      expect(recovery.selection['legacySessionId'], 12);
      expect(recovery.efforts.map((r) => r['id']).toSet(), hasLength(2));
      await db.execute('DROP TRIGGER simulate_full_disk');
      await save();
      await save();
      expect(await repository.latestActiveWorkout(), isNull);
      expect(
        (await db.query('workout_sessions')).single['completedAt'],
        isNotNull,
      );
      expect(await db.query('workout_entries'), hasLength(2));
      expect(progress.entries.single.partial, isTrue);
      expect(progress.entries.single.results[1]!['weight'], 37.5);
      expect(await db.rawQuery('PRAGMA foreign_key_check'), isEmpty);
    },
  );
}
