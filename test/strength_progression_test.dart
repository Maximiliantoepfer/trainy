import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:trainy/l10n/generated/app_localizations.dart';
import 'package:trainy/models/exercise.dart';
import 'package:trainy/models/workout.dart';
import 'package:trainy/models/workout_plan.dart';
import 'package:trainy/models/workout_planning.dart';
import 'package:trainy/providers/active_workout_provider.dart';
import 'package:trainy/repositories/activity_repository.dart';
import 'package:trainy/screens/workout_run_screen.dart';
import 'package:trainy/services/database_schema_v2.dart';
import 'package:trainy/services/database_service.dart';
import 'package:trainy/services/strength_progression.dart';

const _exercise = Exercise(
  id: '1',
  name: 'Rudern',
  description: '',
  trackSets: true,
  trackReps: true,
  trackWeight: true,
  trackDuration: false,
  trackDistance: false,
  icon: null,
  units: {},
  defaultValues: {},
  lastValues: {'weight': '99'},
);
const _target = StrengthPrescription(sets: 3, minReps: 8, maxReps: 12);
const _groups = [
  WorkoutSessionPlanGroup(
    workoutGroupId: '1',
    name: 'Rücken',
    selectedGroupVariantId: '2',
    variants: [
      WorkoutSessionPlanGroupVariant(
        id: '2',
        name: 'Studio',
        slots: [
          WorkoutSessionPlanSlot(
            id: '3',
            exerciseId: '1',
            isOptional: false,
            prescription: _target,
          ),
          WorkoutSessionPlanSlot(
            id: '4',
            exerciseId: '2',
            isOptional: true,
            prescription: StrengthPrescription(sets: 2, durationSeconds: 30),
          ),
        ],
      ),
    ],
  ),
];

StrengthAttempt _attempt(
  int days, {
  bool controlled = true,
  String reps = '12',
  String kg = '20',
  int count = 3,
}) => StrengthAttempt(
  date: DateTime.now().subtract(Duration(days: days)),
  controlled: controlled,
  sets: List.generate(count, (_) => {'reps': reps, 'weight': kg}),
);

class _Active extends ActiveWorkoutProvider {
  @override
  Future<List<StrengthAttempt>> recentStrengthAttempts(
    Exercise exercise,
  ) async => [_attempt(3), _attempt(6)];
}

void main() {
  test('only two verified recent sessions at the same upper load qualify', () {
    double? eligible(List<StrengthAttempt> attempts) =>
        StrengthProgression.eligibleLoad(attempts, _target, DateTime.now());
    expect(eligible([_attempt(1), _attempt(4)]), 20);
    expect(eligible([_attempt(1)]), isNull);
    for (final invalid in [
      _attempt(5, controlled: false),
      _attempt(5, reps: '11'),
      _attempt(5, kg: '22.5'),
      _attempt(5, kg: 'NaN'),
      _attempt(5, count: 2),
      _attempt(29),
    ]) {
      expect(eligible([_attempt(1), invalid]), isNull);
    }
    expect(
      StrengthProgression.finished(recorded: 1, target: 3, closed: false),
      false,
    );
    expect(
      StrengthProgression.finished(recorded: 1, target: 3, closed: true),
      true,
    );
    expect(
      StrengthProgression.finished(recorded: 3, target: 3, closed: false),
      true,
    );
    expect(
      StrengthProgression.finished(recorded: 10, target: null, closed: false),
      false,
    );
  });

  test(
    'history isolates setups and profiles, feedback and timed prescription survive restore',
    () async {
      sqfliteFfiInit();
      final db = await databaseFactoryFfi.openDatabase(
        inMemoryDatabasePath,
        options: OpenDatabaseOptions(
          onConfigure: (db) => db.execute('PRAGMA foreign_keys = ON'),
          version: DatabaseSchemaV2.schemaVersion,
          onCreate: (db, _) => DatabaseSchemaV2.create(db),
        ),
      );
      addTearDown(db.close);
      const dates = {'created_at_utc': 1, 'updated_at_utc': 1};
      await db.insert('workout_templates', {
        'id': 'w',
        'name': 'Workout',
        ...dates,
      });
      for (final id in ['gym', 'home']) {
        await db.insert('training_profiles_v2', {
          'id': id,
          'name': id,
          ...dates,
        });
        await db.insert('workout_variants_v2', {
          'id': id,
          'workout_id': 'w',
          'name': id,
          'profile_id': id,
        });
      }
      final repository = ActivityRepository(
        databaseService: DatabaseService(database: db),
      );
      final workout = Workout(id: 'w', name: 'Workout');
      ActiveWorkoutProvider provider() => ActiveWorkoutProvider(
        activityRepository: repository,
        loadWorkouts: () async => [workout],
        loadExercises: () async => [_exercise],
      );
      for (final id in ['gym', 'home']) {
        final session = await repository.startWorkoutActivity(
          workoutId: 'w',
          nameSnapshot: 'Workout',
          activityType: 'strength',
          tags: ['strength'],
          workoutVariantId: id,
          profileId: id,
          groups: _groups,
          items: const [
            ActivityItemSnapshotInput(
              localExerciseId: '1',
              displayName: 'Rudern',
            ),
          ],
          selectionSnapshot: const {
            'exercises': ['1'],
            'slots': {'3': '1'},
            'groups': {'1': '2'},
          },
        );
        final active = provider();
        await active.restorePersistedWorkout();
        expect(
          active
              .sessionPlanGroups
              .single
              .variants
              .single
              .slots
              .last
              .prescription
              ?.durationSeconds,
          30,
        );
        for (var i = 0; i < 3; i++) {
          active.addSet('1', {
            'reps': '12',
            'weight': id == 'gym' ? '20' : '5',
          });
        }
        active.confirmControlled('1', true);
        await active.flushPendingWrites();
        active.dispose();
        final restored = provider();
        await restored.restorePersistedWorkout();
        expect(restored.controlled('1'), isTrue);
        if (id == 'home') {
          restored.removeLastSet('1');
          expect(restored.controlled('1'), isFalse);
          restored.closeExercise('1', true);
          await restored.flushPendingWrites();
          final snapshot = await repository.latestActiveWorkout();
          expect(snapshot!.selection['closedExercises'], ['1']);
        }
        expect(restored.activitySessionId, session.sessionId);
        await restored.completePersistedSession();
        restored.dispose();
      }
      Future<List<StrengthAttempt>> previous(String setup, String place) =>
          repository.recentStrengthAttempts(
            workoutId: 'w',
            exerciseId: '1',
            catalogId: null,
            profileId: place,
            setupId: setup,
          );
      final gym = (await previous('gym', 'gym')).single;
      expect(gym.controlled, isTrue);
      expect(gym.sets, hasLength(3));
      expect(gym.sets.last, {'weight': '20', 'reps': '12'});
      final home = (await previous('home', 'home')).single;
      expect(home.controlled, isFalse);
      expect(home.sets.last['weight'], '5');
      expect(await previous('gym', 'home'), isEmpty);
      expect(await db.rawQuery('PRAGMA foreign_key_check'), isEmpty);
    },
  );

  testWidgets(
    'small screen keeps pause and set input reachable at double text scale',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 568);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final workout = Workout(id: 'w', name: 'Krafttraining');
      final active = _Active()..start(workout: workout, exercises: [_exercise]);
      addTearDown(active.dispose);
      await tester.pumpWidget(
        ChangeNotifierProvider<ActiveWorkoutProvider>.value(
          value: active,
          child: MaterialApp(
            locale: const Locale('de'),
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            builder:
                (context, child) => MediaQuery(
                  data: MediaQuery.of(
                    context,
                  ).copyWith(textScaler: TextScaler.linear(2)),
                  child: child!,
                ),
            home: WorkoutRunScreen(
              workout: workout,
              exercises: const [_exercise],
              sessionPlanGroups: _groups,
              initialSlotSelections: const {'3': '1'},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byIcon(Icons.pause_rounded).hitTestable(), findsOneWidget);
      final record = find.byKey(const ValueKey('record_1'));
      await tester.ensureVisible(record);
      await tester.pumpAndSettle();
      await tester.tap(record);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final save = find.widgetWithText(FilledButton, 'Satz speichern');
      await tester.ensureVisible(save);
      await tester.pumpAndSettle();
      expect(save.hitTestable(), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      active.clearCompleted();
    },
  );

  testWidgets(
    'one of three is in progress, an early finish is explicit and weight needs consent',
    (tester) async {
      final workout = Workout(id: 'w', name: 'Workout');
      final active = _Active()..start(workout: workout, exercises: [_exercise]);
      addTearDown(active.dispose);
      await tester.pumpWidget(
        ChangeNotifierProvider<ActiveWorkoutProvider>.value(
          value: active,
          child: MaterialApp(
            locale: const Locale('de'),
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            home: WorkoutRunScreen(
              workout: workout,
              exercises: const [_exercise],
              sessionPlanGroups: _groups,
              initialSlotSelections: const {'3': '1'},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('20 kg'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('record_1')));
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(find.byType(TextField).last).controller!.text,
        '20',
      );
      expect(find.textContaining('2 RIR bedeutet'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('weightSuggestion')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextField),
        ),
        '2,5',
      );
      await tester.pumpAndSettle();
      expect(find.text('20 → 22.5 kg'), findsOneWidget);
      await tester.tap(find.text('Gewicht übernehmen'));
      await tester.pumpAndSettle();
      expect(active.setsByExercise, isEmpty);
      expect(
        tester.widget<TextField>(find.byType(TextField).last).controller!.text,
        '22.5',
      );
      final save = find.widgetWithText(FilledButton, 'Satz speichern');
      await tester.ensureVisible(save);
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(active.setsByExercise['1']!.single['weight'], '22.5');
      expect(find.text('Sätze · 1 von 3'), findsWidgets);
      expect(active.closed('1'), isFalse);
      expect(find.byKey(const ValueKey('done_1')), findsNothing);
      final close = find.text('Übung abschließen');
      await tester.ensureVisible(close);
      await tester.tap(close);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('done_1')), findsOneWidget);
      expect(active.closed('1'), isTrue);
      active.addSet('1', {'reps': '12'});
      await tester.pumpAndSettle();
      expect(active.closed('1'), isFalse);
      expect(find.byKey(const ValueKey('done_1')), findsNothing);
      active.addSet('1', {'reps': '12'});
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('done_1')), findsOneWidget);
      expect(active.controlled('1'), isFalse);
      await tester.pumpWidget(const SizedBox());
      active.clearCompleted();
    },
  );
}
