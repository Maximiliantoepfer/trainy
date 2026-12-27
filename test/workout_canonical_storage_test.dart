import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:trainy/models/workout.dart';
import 'package:trainy/models/workout_planning.dart';
import 'package:trainy/providers/active_workout_provider.dart';
import 'package:trainy/repositories/activity_repository.dart';
import 'package:trainy/repositories/workout_planning_repository.dart';
import 'package:trainy/services/app_database.dart';
import 'package:trainy/services/exercise_database.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
  final planning = WorkoutPlanningRepository();
  final exercises = ExerciseDatabase.instance;
  late Database db;
  late Workout workout;

  setUp(() async {
    final dir = await Directory.systemTemp.createTemp('trainy-template-');
    await databaseFactory.setDatabasesPath(dir.path);
    addTearDown(() async {
      await AppDatabase.instance.close();
      await dir.delete(recursive: true);
    });
    db = await AppDatabase.instance.database;
    await db.insert('training_profiles_v2', {
      'id': 'home',
      'name': 'Home',
      'created_at_utc': 1,
      'updated_at_utc': 1,
    });
    for (final id in [1, 2, 3, 4, 5]) {
      await exercises.addOrUpdateExercise(
        id: id,
        name: 'Movement $id',
        trackSets: true,
        trackReps: true,
        trackWeight: false,
        trackDuration: false,
      );
    }
    workout = await planning.createWorkout(
      const WorkoutEditorDraft(
        name: 'Strength',
        primaryGoal: WorkoutPrimaryGoal.strength,
        setupName: 'Home',
        profileId: 'home',
        exerciseIds: [1],
      ),
    );
  });

  test('a clock rollback cannot reuse an archived template ID', () async {
    final oldId = DateTime.utc(2100).microsecondsSinceEpoch;
    await db.update(
      'workout_templates',
      {'legacy_local_id': oldId, 'is_archived': 1},
      where: 'id = ?',
      whereArgs: [workout.canonicalId],
    );
    final next = await planning.createWorkout(
      const WorkoutEditorDraft(
        name: 'New plan',
        primaryGoal: WorkoutPrimaryGoal.strength,
        setupName: 'Home',
        profileId: 'home',
      ),
    );
    expect(next.id, oldId + 1);
    expect((await planning.workouts()).single.canonicalId, next.canonicalId);
  });

  test(
    'a shared setup blocks direct and chained merges without losing prescriptions',
    () async {
      final setup =
          (await planning.setupsForWorkout(workout.canonicalId)).single;
      await planning.addExercisesToCore(
        setupId: setup.id,
        exerciseIds: [2],
        prescriptions: const {2: StrengthPrescription(sets: 5)},
      );
      final conflict = throwsA(
        isA<ExerciseMergeConflict>().having(
          (error) => error.workoutName,
          'workout',
          'Strength',
        ),
      );
      await expectLater(exercises.mergeExercises(1, 2), conflict);
      expect(await db.query('exercise_redirects'), isEmpty);
      expect(await db.query('merge_history'), isEmpty);
      expect(await exercises.getAllExercises(), hasLength(5));
      await exercises.mergeExercises(1, 3);
      await expectLater(exercises.mergeExercises(3, 2), conflict);
      await expectLater(exercises.mergeExercises(2, 3), conflict);
      await planning.addExercisesToCore(setupId: setup.id, exerciseIds: [3]);
      expect((await planning.launchPlanForSetup(setup.id)).exerciseIds, [3, 2]);
      final redirect = (await exercises.getActiveRedirectsForTarget(3)).single;
      await exercises.undoMerge(redirect['id'] as int);
      final restored = await planning.launchPlanForSetup(setup.id);
      expect(restored.exerciseIds, [1, 2]);
      final slots = restored.setup.groups.expand(
        (g) => g.selectedVariant.slots,
      );
      expect(slots.last.prescription!.sets, 5);
      expect(await db.query('workout_slots_v2'), hasLength(2));
      await planning.archiveWorkout(workout);
      await exercises.mergeExercises(1, 2);
      expect(await exercises.getActiveRedirectsForTarget(2), hasLength(1));
    },
  );

  test(
    'a pre-existing collision is listed and launched only once until undo',
    () async {
      final setup =
          (await planning.setupsForWorkout(workout.canonicalId)).single;
      await planning.addExercisesToCore(setupId: setup.id, exerciseIds: [2]);
      final redirect = await db.insert('exercise_redirects', {
        'sourceExerciseId': 1,
        'targetExerciseId': 2,
        'sourceSnapshotJson': '{}',
        'changedWorkoutMappingsJson': '[]',
        'createdAt': 1,
      });
      expect((await planning.workouts()).single.exerciseIds, [2]);
      expect((await planning.launchPlanForSetup(setup.id)).exerciseIds, [2]);
      expect(await db.query('workout_slots_v2'), hasLength(2));
      await exercises.undoMerge(redirect);
      expect((await planning.launchPlanForSetup(setup.id)).exerciseIds, [1, 2]);
    },
  );

  test(
    'resume uses the canonical template and the original session snapshot',
    () async {
      final session = await ActivityRepository().startWorkoutActivity(
        localWorkoutId: workout.id,
        workoutId: workout.canonicalId,
        nameSnapshot: workout.name,
        activityType: 'strength',
        tags: const ['strength'],
        items: const [
          ActivityItemSnapshotInput(
            localExerciseId: 1,
            displayName: 'Movement 1',
          ),
        ],
      );
      await planning.updateBasics(workout: workout, name: 'Renamed');
      await AppDatabase.instance.close();
      final active = ActiveWorkoutProvider();
      addTearDown(active.dispose);
      await active.restorePersistedWorkout();
      expect(active.activitySessionId, session.sessionId);
      expect(active.workout!.canonicalId, workout.canonicalId);
      expect(active.workout!.name, 'Strength');
      expect(active.exercises.single.id, 1);
    },
  );

  test(
    'redirects resolve for lists, slots and alternatives and can be undone',
    () async {
      final setup =
          (await planning.setupsForWorkout(workout.canonicalId)).single;
      final slot = (await db.query('workout_slots_v2')).single;
      final alternate = await WorkoutPlanningRepository.ensureCanonicalExercise(
        db,
        4,
        1,
      );
      await db.insert('workout_slot_alternatives_v2', {
        'id': 'alternative',
        'workout_slot_id': slot['id'],
        'exercise_id': alternate,
      });
      await exercises.mergeExercises(1, 2);
      await exercises.mergeExercises(2, 3);
      await exercises.mergeExercises(4, 5);

      Future<void> check(int exercise, int alternative) async {
        expect((await planning.workouts()).single.exerciseIds, [exercise]);
        final launch = await planning.launchPlanForSetup(setup.id);
        expect(launch.exerciseIds, [exercise]);
        final loaded =
            launch.setup.groups.expand((g) => g.selectedVariant.slots).single;
        expect(loaded.alternativeLocalExerciseIds, [alternative]);
        expect(loaded.exerciseId, slot['exercise_id']);
        expect((await db.query('workout_slots_v2')).single, slot);
      }

      await check(3, 5);
      for (final target in [3, 5, 2]) {
        final redirect =
            (await exercises.getActiveRedirectsForTarget(target)).single;
        await exercises.undoMerge(redirect['id'] as int);
        if (target == 3) await check(2, 5);
      }
      await check(1, 4);
    },
  );
}
