import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:trainy/l10n/l10n.dart';
import 'package:trainy/models/cardio.dart';
import 'package:trainy/models/run_transfer.dart';
import 'package:trainy/models/training_program.dart';
import 'package:trainy/providers/cardio_provider.dart';
import 'package:trainy/repositories/cardio_repository.dart';
import 'package:trainy/repositories/training_program_repository.dart';
import 'package:trainy/services/cardio_training.dart';
import 'package:trainy/services/database_schema_v2.dart';
import 'package:trainy/services/database_service.dart';
import 'package:trainy/services/running_workout_edit.dart';
import 'package:trainy/widgets/plan_transfer.dart';

import 'support/confirmed_profiles.dart';

DateTime _day(int offset) => DateTime(2030, 1, 7 + offset);

CardioWorkout _workout(
  String id, {
  int repeat = 4,
  double amount = 240,
  String phase = 'build',
  StepGoal goal = StepGoal.time,
  String template = 'intervals',
  String? route,
  String variant = '',
  bool ambiguous = false,
}) {
  final effort = CardioStep(
    id: '$id-effort',
    intensity: CardioIntensity.interval,
    goal: goal,
    amount: amount,
    minSpeed: 3,
    repeat: repeat,
    recoverySeconds: 60,
    targetVariant: variant,
    targetSource: 'benchmark',
  );
  return CardioWorkout(
    id: id,
    name: 'Intervalle',
    trainingPhase: phase,
    templateCode: template,
    routeName: route,
    steps: [
      CardioStep(id: '$id-warmup', targetSource: 'easyReported'),
      effort,
      if (ambiguous) effort.copyWith(id: '$id-another'),
      CardioStep(id: '$id-cooldown', targetSource: 'easyReported'),
    ],
  );
}

CardioWorkout _target(CardioWorkout workout, {int index = 1}) =>
    CardioWorkout.fromJson({
      ...workout.toJson(),
      'steps': [
        for (final (i, step) in workout.steps.indexed)
          (index == i
                  ? step.copyWith(minSpeed: 3.2, targetSource: 'manual')
                  : step)
              .toJson(),
      ],
    });

ScheduledCardioWorkout _run(
  int week, {
  CardioWorkout? workout,
  bool locked = false,
}) => ScheduledCardioWorkout(
  id: 'run$week',
  date: _day(week * 7 + 2),
  workout: workout ?? _workout('w$week'),
  planId: 'plan',
  locked: locked,
);

class _Runs extends CardioRepository {
  List<ScheduledCardioWorkout> options = [_run(1), _run(2)];
  final writes = <List<String>>[];
  bool stale = false;

  @override
  Future<List<RunChange>> matchingRuns(
    ScheduledCardioWorkout original,
    CardioWorkout changed,
  ) async => [
    for (final o in options) (original: o, changed: _target(o.workout)),
  ];

  @override
  Future<void> editOccurrence(
    ScheduledCardioWorkout occurrence,
    CardioWorkout workout, {
    List<ScheduledCardioWorkout> also = const [],
  }) async {
    if (stale) {
      stale = false;
      options.removeLast();
      throw StateError('stale_proposal');
    }
    writes.add([occurrence.id, ...also.map((o) => o.id)]);
  }
}

Future<void> _open(
  WidgetTester tester,
  _Runs repo, {
  String language = 'de',
}) async {
  await tester.pumpWidget(
    ChangeNotifierProvider(
      create: (_) => CardioProvider(repository: repo),
      child: MaterialApp(
        locale: Locale(language),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: Scaffold(
          body: Builder(
            builder:
                (context) => TextButton(
                  onPressed: () async {
                    final run = _run(0);
                    await applyRunChange(context, run, _target(run.workout));
                  },
                  child: const Text('Open'),
                ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Open'));
  await tester.pumpAndSettle();
}

void main() {
  test(
    'matching respects phase, variant, distance, duration and unique role',
    () {
      final source = _workout('source');
      final edit = RunTransfer(source, _target(source));
      for (final other in [
        _workout('phase', phase: 'recovery'),
        _workout('code', template: 'somethingElse'),
        _workout('variant', variant: 'gentle'),
        _workout('duration', amount: 180),
        _workout('distance', goal: StepGoal.distance),
        _workout('ambiguous', ambiguous: true),
        _target(_workout('manual'), index: 0),
      ]) {
        expect(edit.project(other), isNull, reason: other.id);
      }
      final kilometer = _workout('1k', goal: StepGoal.distance, amount: 1000);
      expect(
        RunTransfer(
          kilometer,
          _target(kilometer),
        ).project(_workout('400m', goal: StepGoal.distance, amount: 400)),
        isNull,
      );
      final repeated = _workout('source', ambiguous: true);
      expect(RunTransfer(repeated, _target(repeated)).project(source), isNull);
      final warmup = RunTransfer(source, _target(source, index: 0));
      final projected = warmup.project(_workout('future'))!;
      expect(projected.steps.first.targetSource, 'manual');
      expect(projected.steps.last.targetSource, 'easyReported');
    },
  );

  test('masked suggestions cannot erase another date’s targets', () {
    final old = _workout('source');
    final hidden = CardioTraining.effectiveWorkout(
      old,
      const AthleteRunningProfile(),
    );
    expect(RunTransfer(old, hidden).changedSteps, isEmpty);
    final change = RunTransfer(old, _target(hidden, index: 0));
    final other = _workout('other');
    final next = change.project(other)!;
    expect(next.steps[1].minSpeed, other.steps[1].minSpeed);
    expect(next.steps.first.targetSource, 'manual');
    final explicit = withRunningStep(
      hidden,
      1,
      hidden.steps[1].copyWith(targetSource: 'manual'),
    );
    final manual = RunTransfer(old, explicit).project(other)!;
    expect(manual.steps[1].minSpeed, isNull);
    expect(manual.steps[1].targetSource, 'manual');
  });

  test('a structural edit requires matching original structure', () {
    final replacement = _workout('replaced', repeat: 6);
    final edit = RunTransfer(_workout('source'), replacement);
    expect(edit.targetsOnly, isFalse);
    expect(edit.project(_workout('next')), same(replacement));
    expect(edit.project(_workout('short', repeat: 3)), isNull);
    expect(edit.project(_workout('route', route: 'Track')), isNull);
  });

  group('calendar transactions', () {
    late Database db;
    late TrainingProgramRepository plans;
    late CardioRepository cardio;
    final plan = TrainingProgram(
      id: 'plan',
      name: 'Mixed',
      start: _day(0),
      slots: [
        ProgramSlot(id: 'series', weekday: 1, label: 'upper', workoutId: 'one'),
        ProgramSlot(id: 'other', weekday: 2, label: 'upper', workoutId: 'one'),
      ],
      runningDays: [3],
    );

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
      plans = TrainingProgramRepository(database: service);
      cardio = CardioRepository(database: service);
      await seedProfiles(db);
      for (final id in ['one', 'two']) {
        await db.insert('workout_templates', {
          'id': id,
          'name': id,
          'primary_goal_code': 'strength',
          'created_at_utc': 1,
          'updated_at_utc': 1,
        });
      }
      await plans.save(
        plan,
        running: RunningPlanProposal(
          id: plan.id,
          request: RunningPlanRequest(startDate: _day(0), targetMeters: 5000),
          occurrences: [
            _run(0),
            _run(1, workout: _workout('w1', repeat: 5, route: 'Park')),
            _run(2),
            _run(3, locked: true),
            _run(4, workout: _target(_workout('w4'))),
          ],
          baseWeeks: 0,
          warnings: [],
        ),
      );
    });
    tearDown(() => db.close());

    test(
      'only selected dates receive targets, existing locks remain intact',
      () async {
        final runs = await cardio.occurrences();
        final source = runs.first;
        final change = _target(source.workout);
        final options = await cardio.matchingRuns(source, change);
        expect(options.map((e) => e.original.id), ['run1', 'run2']);
        await cardio.editOccurrence(
          source,
          change,
          also: [options.first.original],
        );
        final result = await cardio.occurrences();
        expect(result[0].locked, isFalse);
        expect(result[1].locked, isFalse);
        expect(result[1].workout.routeName, 'Park');
        expect(result[1].workout.steps[1].repeat, 5);
        expect(result[1].workout.steps[1].minSpeed, 3.2);
        expect(result[1].workout.steps[1].targetSource, 'manual');
        expect(result[1].workout.steps.first.targetSource, 'easyReported');
        expect(result[2].workout.steps[1].minSpeed, 3);
        await cardio.editOccurrence(result[3], _target(result[3].workout));
        expect((await cardio.occurrences())[3].locked, isTrue);
      },
    );

    test('an archived plan rejects insertions from an open editor', () async {
      final count = (await cardio.occurrences()).length;
      await db.update(
        'training_plans',
        {'status': 'archived'},
        where: 'id=?',
        whereArgs: [plan.id],
      );
      await expectLater(
        plans.addCardioOccurrence(plan, _day(3), _workout('late')),
        throwsStateError,
      );
      expect((await cardio.occurrences()).length, count);
    });

    test(
      'a stale selection cancels every write, including the selected day',
      () async {
        final runs = await cardio.occurrences();
        final change = _target(runs.first.workout);
        await cardio.skipOccurrence(runs[2].id);
        await expectLater(
          cardio.editOccurrence(runs.first, change, also: [runs[1], runs[2]]),
          throwsStateError,
        );
        final after = await cardio.occurrences();
        expect(after[0].workout.steps[1].minSpeed, 3);
        expect(after[1].workout.steps[1].minSpeed, 3);
        await cardio.editOccurrence(after[0], _workout('new', repeat: 6));
        expect((await cardio.occurrences()).first.locked, isTrue);
      },
    );

    test(
      'a newly activated plan invalidates both kinds of calendar preview',
      () async {
        final source = (await plans.entries(plan, _day(0), _day(1))).single;
        final run = (await cardio.occurrences()).first;
        final next = (await plans.matchingStrengthOccurrences(source)).first;
        final change = _target(run.workout);
        final later = (await cardio.matchingRuns(run, change)).first.original;
        await plans.save(
          TrainingProgram(
            id: 'new',
            name: 'New plan',
            start: _day(0),
            slots: [
              ProgramSlot(
                id: 'another',
                weekday: 1,
                label: 'upper',
                workoutId: 'one',
              ),
            ],
          ),
        );
        await expectLater(
          plans.replaceStrengthOccurrence(plan, source, 'two', also: [next]),
          throwsStateError,
        );
        await expectLater(
          cardio.editOccurrence(run, change, also: [later]),
          throwsStateError,
        );
        expect(await db.query('plan_slot_overrides'), isEmpty);
        expect((await cardio.occurrences()).first.workout.steps[1].minSpeed, 3);
      },
    );

    test(
      'a detached replacement and every selected date are one transaction',
      () async {
        final source = (await plans.entries(plan, _day(0), _day(1))).single;
        final next = (await plans.matchingStrengthOccurrences(source)).first;
        var creations = 0;
        Future<String> create(DatabaseExecutor txn) async {
          creations++;
          await txn.insert('workout_templates', {
            'id': 'detached',
            'name': 'Detached',
            'primary_goal_code': 'strength',
            'created_at_utc': 2,
            'updated_at_utc': 2,
          });
          return 'detached';
        }

        Future<void> apply(String expected) => plans.replaceStrengthOccurrence(
          plan,
          source,
          expected,
          also: [next],
          createReplacement: create,
        );
        await expectLater(apply('two'), throwsStateError);
        expect(creations, 0);
        await db.execute("""
          CREATE TRIGGER reject_second_date BEFORE INSERT ON plan_slot_overrides
          WHEN NEW.original_date='2030-01-14'
          BEGIN SELECT RAISE(ABORT, 'rejected'); END
        """);
        await expectLater(apply('one'), throwsA(isA<DatabaseException>()));
        expect(await db.query('plan_slot_overrides'), isEmpty);
        expect(
          await db.query('workout_templates', where: "id='detached'"),
          isEmpty,
        );
        await db.execute('DROP TRIGGER reject_second_date');
        await apply('one');
        final rows = await db.query('plan_slot_overrides');
        expect(rows.map((r) => r['workout_id']), ['detached', 'detached']);
        expect(creations, 2);
      },
    );

    test(
      'strength changes use individual dates, never the whole series',
      () async {
        final original = (await plans.entries(plan, _day(0), _day(1))).single;
        final options = await plans.matchingStrengthOccurrences(original);
        expect(options, hasLength(TrainingProgramRepository.transferWeeks));
        expect(options.every((e) => e.slotId == 'series'), isTrue);
        await plans.replaceStrengthOccurrence(plan, options.first, 'two');
        await expectLater(
          plans.replaceStrengthOccurrence(
            plan,
            original,
            'two',
            also: [options[1], options.first],
          ),
          throwsStateError,
        );
        expect(await db.query('plan_slot_overrides'), hasLength(1));
        final refreshed = await plans.matchingStrengthOccurrences(original);
        expect(refreshed.first.id, options[1].id);
        await plans.replaceStrengthOccurrence(
          plan,
          original,
          'two',
          also: [refreshed.first],
        );
        final entries = await plans.entries(plan, _day(0), _day(28));
        expect(
          entries.where((e) => e.slotId == 'series').map((e) => e.workoutId),
          ['two', 'two', 'two', 'one'],
        );
        expect(
          entries
              .where((e) => e.slotId == 'other')
              .every((e) => e.workoutId == 'one'),
          isTrue,
        );
        expect(await plans.matchingStrengthOccurrences(entries.first), isEmpty);
      },
    );
  });

  testWidgets(
    'a changed calendar refreshes choices and requires reconfirmation',
    (tester) async {
      final repo = _Runs()..stale = true;
      await _open(tester, repo);
      expect(find.text('Änderung übernehmen'), findsOneWidget);
      final boxes = find.byType(CheckboxListTile);
      for (final box in [boxes.first, boxes.last]) {
        expect(tester.widget<CheckboxListTile>(box).value, isFalse);
        await tester.ensureVisible(box);
        await tester.tap(box);
        await tester.pumpAndSettle();
      }
      await tester.tap(find.text('3 Termine ändern'));
      await tester.pumpAndSettle();
      expect(repo.writes, isEmpty);
      expect(find.textContaining('Der Plan hat sich geändert'), findsOneWidget);
      expect(tester.widget<CheckboxListTile>(boxes).value, isTrue);
      await tester.tap(find.text('2 Termine ändern'));
      await tester.pumpAndSettle();
      expect(repo.writes.single, ['run0', 'run1']);
    },
  );

  testWidgets(
    'cancel is harmless, no compatible date saves the original directly',
    (tester) async {
      final repo = _Runs();
      await _open(tester, repo, language: 'en');
      expect(find.text('Apply change'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(repo.writes, isEmpty);
      repo.options.clear();
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(repo.writes.single, ['run0']);
    },
  );
}
