import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:trainy/l10n/generated/app_localizations.dart';
import 'package:trainy/models/exercise.dart';
import 'package:trainy/models/training_program.dart';
import 'package:trainy/models/workout_planning.dart';
import 'package:trainy/providers/exercise_provider.dart';
import 'package:trainy/providers/training_program_provider.dart';
import 'package:trainy/providers/workout_provider.dart';
import 'package:trainy/repositories/planned_exercise_swap.dart';
import 'package:trainy/repositories/training_program_repository.dart';
import 'package:trainy/repositories/workout_planning_repository.dart';
import 'package:trainy/screens/workout_detail_screen.dart';
import 'package:trainy/services/database_schema_v2.dart';
import 'package:trainy/services/database_service.dart';
import 'package:trainy/widgets/workout_group_editor.dart';

import 'support/confirmed_profiles.dart';
import 'workout_editor_v5_widget_test.dart' as v5;

class _Exercises extends ExerciseProvider {
  @override
  List<Exercise> get exercises => [
    for (final (index, label) in ['Squat', 'Dip', 'Press'].indexed)
      v5
          .exercise(index + 1, label)
          .copyWith(goal: 'strength', goalCodes: ['strength']),
  ];
}

class _PlanStore extends TrainingProgramRepository {
  int writes = 0;
  @override
  Future<List<ProgramEntry>> matchingStrengthOccurrences(
    ProgramEntry original,
  ) async => [];
  @override
  Future<void> replaceStrengthOccurrence(
    TrainingProgram p,
    ProgramEntry e,
    String workoutId, {
    List<ProgramEntry> also = const [],
    Future<String> Function(DatabaseExecutor txn)? createReplacement,
  }) async {
    writes++;
  }
}

void main() {
  final monday = DateTime(2035, 1, 1);
  group('detached strength occurrence', () {
    late Database db;
    late TrainingProgramRepository programs;
    late WorkoutPlanningRepository workouts;
    late TrainingProgram plan;
    late WorkoutSetup setup;
    late ProgramEntry source;
    late PlannedExerciseSwap swap;
    Future<List<ProgramEntry>> entries() =>
        programs.entries(plan, monday, monday.add(const Duration(days: 21)));
    Future<void> apply(
      PlannedExerciseSwap change, {
      List<ProgramEntry> also = const [],
    }) => programs.replaceStrengthOccurrence(
      plan,
      source,
      source.workoutId!,
      also: also,
      createReplacement: change.createReplacement,
    );
    Future<WorkoutLaunchPlan> launch(ProgramEntry entry) async {
      final setup = (await workouts.setupsForWorkout(entry.workoutId!)).single;
      return workouts.launchPlanForSetup(setup.id);
    }

    setUpAll(sqfliteFfiInit);
    setUp(() async {
      db = await databaseFactoryFfi.openDatabase(
        inMemoryDatabasePath,
        options: OpenDatabaseOptions(
          version: DatabaseSchemaV2.schemaVersion,
          onConfigure: (d) => d.execute('PRAGMA foreign_keys=ON'),
          onCreate: (d, _) => DatabaseSchemaV2.create(d),
        ),
      );
      final service = DatabaseService(database: db);
      programs = TrainingProgramRepository(database: service);
      workouts = WorkoutPlanningRepository(database: service);
      await seedProfiles(db);
      for (var i = 1; i <= 4; i++) {
        await db.insert('exercises', {
          'id': i,
          'name': 'Exercise $i',
          'description': '',
          'trackedFields': '{}',
          'defaultValues': '{}',
          'lastValues': '{}',
          'units': '{}',
        });
      }
      final original = await workouts.createWorkout(
        const WorkoutEditorDraft(
          name: 'Upper body',
          primaryGoal: WorkoutPrimaryGoal.strength,
          setupName: 'Home',
          profileId: 'confirmed-home',
          exerciseIds: [1, 2],
          optionalExerciseIds: {2},
          prescriptions: {
            1: StrengthPrescription(sets: 4),
            2: StrengthPrescription(sets: 2),
          },
        ),
      );
      setup = (await workouts.setupsForWorkout(original.canonicalId)).single;
      plan = TrainingProgram(
        name: 'Shared library workout',
        start: monday,
        slots: [
          for (final day in [1, 4])
            ProgramSlot(
              id: 'series-$day',
              weekday: day,
              label: 'Upper',
              workoutId: original.canonicalId,
            ),
        ],
      );
      await programs.save(plan);
      source = (await entries()).first;
      swap = PlannedExerciseSwap(
        setup: setup,
        slot: setup.groups.expand((g) => g.selectedVariant.slots).first,
        local: v5.exercise(3, 'Press'),
      );
    });
    tearDown(() async {
      expect(await db.rawQuery('PRAGMA foreign_key_check'), isEmpty);
      await db.close();
    });

    test(
      'single date changes the actual launch without altering the library or either series',
      () async {
        await apply(swap);
        final result = await entries();
        final changed = result.first;
        expect(changed.id, source.id);
        expect(changed.workoutId, isNot(source.workoutId));
        expect(
          result.skip(1).map((e) => e.workoutId),
          everyElement(source.workoutId),
        );
        final start = await launch(changed);
        expect(start.exerciseIds, [3, 2]);
        expect(start.optionalSlotIds, hasLength(1));
        expect(start.setup.profile?.id, 'confirmed-home');
        expect(
          start.setup.groups
              .expand((g) => g.selectedVariant.slots)
              .map((s) => s.prescription?.sets),
          [4, 2],
        );
        final all = await workouts.workouts();
        expect(all.singleWhere((w) => !w.isOccurrencePart).exerciseIds, [1, 2]);
        final copy = all.singleWhere((w) => w.isOccurrencePart);
        expect(copy.canonicalId, changed.workoutId);
        expect(
          (await db.query(
            'exercises_in_workouts',
            where: 'workoutId=?',
            whereArgs: [copy.id],
            orderBy: 'sort',
          )).map((r) => r['exerciseId']),
          [3, 2],
        );
        expect(await programs.matchingStrengthOccurrences(changed), isEmpty);
      },
    );

    test(
      'only selected dates share a snapshot, a second edit remains independent',
      () async {
        final options = await programs.matchingStrengthOccurrences(source);
        expect(options.map((e) => e.slotId), everyElement(source.slotId));
        await apply(swap, also: [options.first]);
        final dates = await entries();
        expect(
          dates.where((e) => e.workoutId != source.workoutId).map((e) => e.id),
          [source.id, options.first.id],
        );
        final first = await launch(dates.first);
        final second = PlannedExerciseSwap(
          setup: first.setup,
          slot: first.setup.groups.expand((g) => g.selectedVariant.slots).first,
          local: v5
              .exercise(4, 'Hold')
              .copyWith(trackDuration: true, trackReps: false),
        );
        expect(second.keepPrescription, isFalse);
        await programs.replaceStrengthOccurrence(
          plan,
          dates.first,
          dates.first.workoutId!,
          createReplacement: second.createReplacement,
        );
        final after = await entries();
        final updated = await launch(after.first);
        expect(updated.exerciseIds, [4, 2]);
        expect(
          updated.setup.groups
              .expand((g) => g.selectedVariant.slots)
              .first
              .prescription,
          isNull,
        );
        expect(
          (await launch(
            after.firstWhere((e) => e.id == options.first.id),
          )).exerciseIds,
          [3, 2],
        );
        expect((await launch(after[1])).exerciseIds, [1, 2]);
      },
    );

    test(
      'undo after replacing a split never hides or deletes a library template',
      () async {
        await programs.splitStrength(source, {
          swap.slot.id,
        }, monday.add(const Duration(days: 1)));
        final part = (await entries()).firstWhere(
          (e) => e.splitSourceId == source.id,
        );
        await programs.replaceStrengthOccurrence(plan, part, source.workoutId!);
        final all = await workouts.workouts();
        expect(
          all.singleWhere((w) => !w.isOccurrencePart).canonicalId,
          source.workoutId,
        );
        expect(all.where((w) => w.isOccurrencePart), hasLength(1));
        await programs.undoSplit(source.id);
        expect(
          (await workouts.workouts()).single.canonicalId,
          source.workoutId,
        );
        expect((await launch((await entries()).first)).exerciseIds, [1, 2]);
      },
    );

    test(
      'a changed prescription or a stale date prevents any partial copy',
      () async {
        final options = await programs.matchingStrengthOccurrences(source);
        await workouts.setPrescription(
          swap.slot.id,
          const StrengthPrescription(sets: 5),
        );
        await expectLater(apply(swap, also: [options.first]), throwsStateError);
        expect(await db.query('workout_templates'), hasLength(1));
        expect(await db.query('plan_slot_overrides'), isEmpty);
        await programs.moveStrength(
          plan,
          options.first,
          options.first.date.add(const Duration(days: 1)),
          future: false,
        );
        await expectLater(apply(swap, also: [options.first]), throwsStateError);
        expect(await db.query('workout_templates'), hasLength(1));
        expect((await entries()).first.workoutId, source.workoutId);
      },
    );

    test(
      'a failed override rolls back the launch copy and canonical exercise',
      () async {
        await db.execute(
          """CREATE TRIGGER reject_swap BEFORE INSERT ON plan_slot_overrides
        BEGIN SELECT RAISE(ABORT, 'simulate failed override'); END""",
        );
        await expectLater(apply(swap), throwsA(isA<DatabaseException>()));
        expect(await db.query('workout_templates'), hasLength(1));
        expect(await db.query('workouts'), hasLength(1));
        expect(await db.query('exercise_items'), hasLength(2));
        expect(await db.query('plan_slot_overrides'), isEmpty);
      },
    );
  });

  for (final de in [true, false]) {
    testWidgets(
      'planned exercises have an isolated picker and cancellable preview (de=$de)',
      (tester) async {
        final planning = v5.Planning();
        final store = _PlanStore();
        final workouts = WorkoutProvider(repository: planning);
        await workouts.loadWorkouts();
        final plans = TrainingProgramProvider(repository: store)
          ..plans = [TrainingProgram(id: 'plan', name: 'A', start: monday)];
        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider.value(value: workouts),
              ChangeNotifierProvider.value(value: plans),
              ChangeNotifierProvider<ExerciseProvider>(
                create: (_) => _Exercises(),
              ),
            ],
            child: MaterialApp(
              locale: Locale(de ? 'de' : 'en'),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: WorkoutDetailScreen(
                workout: planning.workout,
                repository: planning,
                plannedOccurrenceId: 'day',
                trainingProgramId: 'plan',
                plannedEntry: ProgramEntry(
                  id: 'day',
                  planId: 'plan',
                  date: monday,
                  name: 'A',
                  kind: 'strength',
                  workoutId: planning.workout.canonicalId,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(WorkoutGroupEditor), findsNothing);
        expect(find.byIcon(Icons.edit_outlined), findsNothing);
        await tester.tap(
          find.byTooltip(de ? 'Squat austauschen' : 'Replace Squat'),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Press'));
        await tester.pumpAndSettle();
        expect(find.text('Squat → Press'), findsOneWidget);
        await tester.tap(find.text(de ? 'Abbrechen' : 'Cancel'));
        await tester.pumpAndSettle();
        expect(store.writes, 0);
        expect(find.text('Squat'), findsOneWidget);
        plans.dispose();
        workouts.dispose();
      },
    );
  }
}
