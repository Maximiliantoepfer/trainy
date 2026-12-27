import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:trainy/models/workout.dart';
import 'package:trainy/models/workout_planning.dart';
import 'package:trainy/providers/active_workout_provider.dart';
import 'package:trainy/providers/exercise_provider.dart';
import 'package:trainy/repositories/activity_repository.dart';
import 'package:trainy/repositories/workout_planning_repository.dart';
import 'package:trainy/services/app_database.dart';
import 'package:trainy/services/catalog_repository.dart';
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
    for (final id in ['ex:1', 'ex:2', 'ex:3', 'ex:4', 'ex:5']) {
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
        exerciseIds: ['ex:1'],
      ),
    );
  });

  test(
    'archived and new templates have independent string identifiers',
    () async {
      await planning.archiveWorkout(workout);
      final next = await planning.createWorkout(
        const WorkoutEditorDraft(
          name: 'New plan',
          primaryGoal: WorkoutPrimaryGoal.strength,
          setupName: 'Home',
          profileId: 'home',
        ),
      );
      expect(next.id, isNot(workout.id));
      expect(next.id, matches(RegExp(r'^[a-f0-9-]{36}$')));
      final rows = await db.query('workout_templates');
      expect(
        rows.map((row) => row['id']),
        unorderedEquals([workout.id, next.id]),
      );
      expect(rows.every((row) => !row.containsKey('legacy_local_id')), isTrue);
      expect((await db.query('exercise_items')).single['id'], 'ex:1');
      expect((await planning.workouts()).single.id, next.id);
    },
  );

  test(
    'workout generation and the picker reuse new and existing catalog IDs',
    () async {
      final catalog = CatalogRepository.instance;
      expect(await catalog.load(), isTrue);
      final provider = ExerciseProvider();
      addTearDown(provider.dispose);
      final generated = catalog.localized('free:Pushups', 'de')!;
      final generatedId =
          await WorkoutPlanningRepository.materializeCatalogExercise(
            db,
            generated,
          );
      expect(generatedId, 'catalog:free:Pushups');
      expect(await provider.addCatalogExercise(generated), generatedId);

      // Older plans can reference a catalog item before its first local edit.
      final previous = catalog.localized('free:Zottman_Curl', 'en')!;
      const previousId = 'imported:exercise/previous';
      await db.insert('exercise_items', {
        'id': previousId,
        'source_type': 'catalog',
        'catalog_id': previous.definition.id,
        'tracking_mode': 'strength',
        'created_at_utc': 1,
        'updated_at_utc': 1,
      });
      expect(await provider.addCatalogExercise(previous), previousId);
      expect(
        await WorkoutPlanningRepository.materializeCatalogExercise(
          db,
          previous,
        ),
        previousId,
      );
      final setup = (await planning.setupsForWorkout(workout.id)).single;
      await planning.addExercisesToCore(
        setupId: setup.id,
        exerciseIds: [generatedId, previousId],
      );
      final launch = await planning.launchPlanForSetup(setup.id);
      expect(launch.exerciseIds, ['ex:1', generatedId, previousId]);
      for (final slot in launch.setup.groups.expand(
        (g) => g.selectedVariant.slots,
      )) {
        expect(slot.exerciseId, slot.localExerciseId);
      }
      expect(await db.query('exercise_items'), hasLength(3));
      await AppDatabase.instance.assertIntegrity();
    },
  );

  test(
    'a shared setup blocks direct and chained merges without losing prescriptions',
    () async {
      final setup = (await planning.setupsForWorkout(workout.id)).single;
      await planning.addExercisesToCore(
        setupId: setup.id,
        exerciseIds: ['ex:2'],
        prescriptions: const {'ex:2': StrengthPrescription(sets: 5)},
      );
      final conflict = throwsA(
        isA<ExerciseMergeConflict>().having(
          (error) => error.workoutName,
          'workout',
          'Strength',
        ),
      );
      await expectLater(exercises.mergeExercises('ex:1', 'ex:2'), conflict);
      expect(await db.query('exercise_redirects'), isEmpty);
      expect(await db.query('merge_history'), isEmpty);
      expect(await exercises.getAllExercises(), hasLength(5));
      await exercises.mergeExercises('ex:1', 'ex:3');
      await expectLater(exercises.mergeExercises('ex:3', 'ex:2'), conflict);
      await expectLater(exercises.mergeExercises('ex:2', 'ex:3'), conflict);
      await planning.addExercisesToCore(
        setupId: setup.id,
        exerciseIds: ['ex:3'],
      );
      expect((await planning.launchPlanForSetup(setup.id)).exerciseIds, [
        'ex:3',
        'ex:2',
      ]);
      final redirect =
          (await exercises.getActiveRedirectsForTarget('ex:3')).single;
      await exercises.undoMerge(redirect['id'] as String);
      final restored = await planning.launchPlanForSetup(setup.id);
      expect(restored.exerciseIds, ['ex:1', 'ex:2']);
      final slots = restored.setup.groups.expand(
        (g) => g.selectedVariant.slots,
      );
      expect(slots.last.prescription!.sets, 5);
      expect(await db.query('workout_slots_v2'), hasLength(2));
      await planning.archiveWorkout(workout);
      await exercises.mergeExercises('ex:1', 'ex:2');
      expect(await exercises.getActiveRedirectsForTarget('ex:2'), hasLength(1));
    },
  );

  test(
    'a pre-existing collision is listed and launched only once until undo',
    () async {
      final setup = (await planning.setupsForWorkout(workout.id)).single;
      await planning.addExercisesToCore(
        setupId: setup.id,
        exerciseIds: ['ex:2'],
      );
      const redirect = 'existing-redirect';
      await db.insert('exercise_redirects', {
        'id': redirect,
        'sourceExerciseId': 'ex:1',
        'targetExerciseId': 'ex:2',
        'sourceSnapshotJson': '{}',
        'changedWorkoutMappingsJson': '[]',
        'createdAt': 1,
      });
      expect((await planning.workouts()).single.exerciseIds, ['ex:2']);
      expect((await planning.launchPlanForSetup(setup.id)).exerciseIds, [
        'ex:2',
      ]);
      expect(await db.query('workout_slots_v2'), hasLength(2));
      await exercises.undoMerge(redirect);
      expect((await planning.launchPlanForSetup(setup.id)).exerciseIds, [
        'ex:1',
        'ex:2',
      ]);
    },
  );

  test(
    'resume uses the canonical template and the original session snapshot',
    () async {
      final session = await ActivityRepository().startWorkoutActivity(
        workoutId: workout.id,
        nameSnapshot: workout.name,
        activityType: 'strength',
        tags: const ['strength'],
        items: const [
          ActivityItemSnapshotInput(
            localExerciseId: 'ex:1',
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
      expect(active.workout!.id, workout.id);
      expect(active.workout!.name, 'Strength');
      expect(active.exercises.single.id, 'ex:1');
    },
  );

  test(
    'redirects resolve for lists, slots and alternatives and can be undone',
    () async {
      final setup = (await planning.setupsForWorkout(workout.id)).single;
      final slot = (await db.query('workout_slots_v2')).single;
      final alternate = await WorkoutPlanningRepository.ensureCanonicalExercise(
        db,
        'ex:4',
        1,
      );
      await db.insert('workout_slot_alternatives_v2', {
        'id': 'alternative',
        'workout_slot_id': slot['id'],
        'exercise_id': alternate,
      });
      await exercises.mergeExercises('ex:1', 'ex:2');
      await exercises.mergeExercises('ex:2', 'ex:3');
      await exercises.mergeExercises('ex:4', 'ex:5');

      Future<void> check(String exercise, String alternative) async {
        expect((await planning.workouts()).single.exerciseIds, [exercise]);
        final launch = await planning.launchPlanForSetup(setup.id);
        expect(launch.exerciseIds, [exercise]);
        final loaded =
            launch.setup.groups.expand((g) => g.selectedVariant.slots).single;
        expect(loaded.alternativeLocalExerciseIds, [alternative]);
        expect(loaded.exerciseId, slot['exercise_id']);
        expect((await db.query('workout_slots_v2')).single, slot);
      }

      await check('ex:3', 'ex:5');
      for (final target in ['ex:3', 'ex:5', 'ex:2']) {
        final redirect =
            (await exercises.getActiveRedirectsForTarget(target)).single;
        await exercises.undoMerge(redirect['id'] as String);
        if (target == 'ex:3') await check('ex:2', 'ex:5');
      }
      await check('ex:1', 'ex:4');
    },
  );
}
