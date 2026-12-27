import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:trainy/models/cardio.dart';
import 'package:trainy/models/training_program.dart';
import 'package:trainy/repositories/activity_repository.dart';
import 'package:trainy/repositories/cardio_repository.dart';
import 'package:trainy/repositories/training_program_repository.dart';
import 'package:trainy/services/database_schema_v2.dart';
import 'package:trainy/services/database_service.dart';
import 'package:trainy/services/training_completion.dart';

void main() {
  test('work sets are capped per exercise; no credit for extra movements', () {
    final work = TrainingCompletion.strength({1: 4, 2: 4}, {1: 7, 2: 1, 3: 5});
    expect(work.done / work.planned, .625);
  });
  test(
    'interval rings exclude warmup, recovery, cooldown and continuation',
    () {
      final workout = CardioWorkout(
        name: '4x4',
        steps: [
          CardioStep(role: CardioStepRole.warmup, amount: 600),
          CardioStep(
            intensity: CardioIntensity.interval,
            amount: 240,
            repeat: 4,
            recoverySeconds: 180,
          ),
          CardioStep(role: CardioStepRole.cooldown, amount: 300),
        ],
      );
      final expanded = workout.expandedSteps();
      final results = <Map>[
        for (final step in expanded.take(5))
          {'id': step.id, 'seconds': step.amount},
        {'id': expanded[5].id, 'seconds': 900, 'continuation': true},
      ];
      final runtime = {'activeSeconds': 1440, 'results': results};
      expect(TrainingCompletion.running(workout, runtime), .5);
      results.add({'id': expanded[5].id, 'seconds': 120, 'partial': true});
      expect(TrainingCompletion.running(workout, runtime), .625);
      expect(
        TrainingCompletion.running(
          CardioWorkout.fromJson(workout.toJson()),
          runtime,
        ),
        .625,
      );
    },
  );
  test(
    'no invented progress for unknown sections, mixed goals, or lost GPS',
    () {
      final distance = CardioStep(
        goal: StepGoal.distance,
        amount: 5000,
        role: CardioStepRole.work,
      );
      final run = CardioWorkout(name: '5k', steps: [distance]);
      expect(TrainingCompletion.running(run, {'distanceMeters': 3000}), .6);
      expect(
        TrainingCompletion.running(run, {
          'distanceMeters': 3000,
          'gps': 'gpsLost',
        }),
        isNull,
      );
      final time = CardioStep(amount: 1800, role: CardioStepRole.work);
      expect(
        TrainingCompletion.running(CardioWorkout(name: '30', steps: [time]), {
          'activeSeconds': 900,
        }),
        .5,
      );
      for (final first in [CardioStep(), distance]) {
        expect(
          TrainingCompletion.running(
            CardioWorkout(name: '?', steps: [first, time]),
            {'activeSeconds': 900},
          ),
          isNull,
        );
      }
    },
  );

  final now = DateTime.now();
  final start = DateTime(now.year, now.month, now.day);
  final tomorrow = DateTime(now.year, now.month, now.day + 1);
  late Database db;
  late DatabaseService store;
  late TrainingProgramRepository repo;
  late CardioRepository runs;
  late ActivityRepository lifts;
  late TrainingProgram plan;
  final five = CardioWorkout(
    name: '5 km',
    steps: [CardioStep(goal: StepGoal.distance, amount: 5000)],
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
    store = DatabaseService(database: db);
    repo = TrainingProgramRepository(database: store);
    runs = CardioRepository(database: store);
    lifts = ActivityRepository(databaseService: store);
    await db.insert('workout_templates', {
      'id': 'home',
      'name': 'Full body',
      'primary_goal_code': 'strength',
      'created_at_utc': 1,
      'updated_at_utc': 1,
    });
    plan = TrainingProgram(
      name: 'Mixed',
      start: start,
      slots: [
        ProgramSlot(weekday: start.weekday, label: 'upper', workoutId: 'home'),
      ],
    );
    await repo.save(plan);
  });
  tearDown(() async {
    expect(await db.rawQuery('PRAGMA foreign_key_check'), isEmpty);
    await db.close();
  });
  Future<String> lift({ProgramEntry? planned}) async {
    final session = await lifts.startWorkoutActivity(
      localWorkoutId: 42,
      nameSnapshot: 'Full body',
      activityType: 'strength',
      tags: ['strength'],
      items: [],
      workoutId: 'home',
      plannedOccurrenceId: planned?.id,
      trainingProgramId: planned?.planId,
    );
    await lifts.finishWorkout(
      session.sessionId,
      completion: {
        'plannedSets': 8,
        'workSets': 5,
        'recordedSets': 5,
        'partial': true,
        'legacySessionId': 22,
        'entryTimestamp': 123,
      },
    );
    return session.sessionId;
  }

  Future<String> run({String? occurrence}) async {
    final id = await runs.begin(five, occurrenceId: occurrence);
    await runs.saveRuntime({
      'sessionId': id,
      'status': 'completed',
      'distanceMeters': 3000.0,
      'activeSeconds': 1000.0,
      'finishedEarly': true,
      'goalReached': false,
      'gps': 'gpsReady',
      'results': [
        {
          'id': five.expandedSteps().single.id,
          'partial': true,
          'meters': 3000.0,
          'seconds': 1000.0,
        },
      ],
    });
    return id;
  }

  test(
    'free strength never auto-completes, opt-in and confirmation preserve five of eight sets',
    () async {
      final id = await lift();
      final option = (await repo.matchingAppointments(id)).single;
      final week = await repo.weekEntries(plan, start, tomorrow);
      expect(week.where((e) => e.isFree).single.strengthSessionId, 22);
      expect(week.where((e) => !e.isFree).single.sessionId, isNull);
      expect(week.where((e) => e.isFree).single.strengthTimestamp, 123);
      expect(
        (await TrainingProgramRepository(
          database: store,
        ).entries(plan, start, tomorrow)).single.completed,
        isFalse,
      );
      await repo.assignSession(id, option);
      await expectLater(repo.assignSession(id, option), throwsStateError);
      final saved = (await repo.weekEntries(plan, start, tomorrow)).single;
      expect(saved.partial, isTrue);
      expect(saved.completed, isFalse);
      expect(saved.progress, .625);
      expect(saved.sessionId, id);
      await repo.confirmPartial(saved);
      final confirmed = (await repo.entries(plan, start, tomorrow)).single;
      expect(confirmed.completed, isTrue);
      expect(confirmed.progress, .625);
      expect(await db.query('activity_sessions'), hasLength(1));
    },
  );
  test('historical inferred strength completions remain available', () async {
    final id = await lift();
    await db.update(
      'activity_sessions',
      {'selection_snapshot': null},
      where: 'id=?',
      whereArgs: [id],
    );
    final entry = (await repo.weekEntries(plan, start, tomorrow)).single;
    expect(entry.isFree, isFalse);
    expect(entry.completed, isTrue);
  });
  test(
    'another session claiming a slot before consent cannot be overwritten',
    () async {
      final id = await lift();
      final option = (await repo.matchingAppointments(id)).single;
      final other = await lift(planned: option);
      await expectLater(repo.assignSession(id, option), throwsStateError);
      expect(
        (await repo.entries(plan, start, tomorrow)).single.sessionId,
        other,
      );
      expect(
        (await repo.weekEntries(
          plan,
          start,
          tomorrow,
        )).where((e) => e.isFree).single.sessionId,
        id,
      );
    },
  );
  test(
    'an early run never becomes a second free workout in a shorter date range',
    () async {
      final end = DateTime(start.year, start.month, start.day + 2);
      await repo.addCardioOccurrence(plan, tomorrow, five);
      final appointment = (await repo.entries(plan, tomorrow, end)).single;
      final id = await run(occurrence: appointment.id);
      final today = await repo.weekEntries(plan, start, tomorrow);
      expect(today.where((entry) => entry.sessionId == id), isEmpty);
      final week = await repo.weekEntries(plan, start, end);
      final linked = week.where((entry) => entry.sessionId == id).single;
      expect(linked.date, tomorrow);
      expect(linked.isFree, isFalse);
      expect(linked.partial, isTrue);
      expect(linked.progress, .6);
      expect((await runs.history()).single['id'], id);
    },
  );

  test(
    'two same-day running options, dismissal, consent, double tap, replay and confirmation',
    () async {
      await repo.addCardioOccurrence(plan, start, five);
      await repo.addCardioOccurrence(plan, start, five);
      final id = await run();
      expect(
        (await repo.weekEntries(null, start, tomorrow)).single.progress,
        .6,
      );
      final choices = await repo.matchingAppointments(id);
      expect(choices, hasLength(2));
      expect(
        (await repo.entries(
          plan,
          start,
          tomorrow,
        )).every((e) => e.sessionId == null),
        isTrue,
      );
      await repo.assignSession(id, choices.last);
      await expectLater(
        repo.assignSession(id, choices.first),
        throwsStateError,
      );
      await runs.saveRuntime({
        'sessionId': id,
        'status': 'completed',
        'distanceMeters': 6000,
      });
      final saved =
          (await repo.weekEntries(
            plan,
            start,
            tomorrow,
          )).where((e) => e.sessionId == id).single;
      expect(saved.id, choices.last.id);
      expect(saved.progress, .6);
      expect(saved.partial, isTrue);
      expect(saved.completed, isFalse);
      await repo.confirmPartial(saved);
      final confirmed =
          (await repo.entries(
            plan,
            start,
            tomorrow,
          )).where((e) => e.sessionId == id).single;
      expect(confirmed.completed, isTrue);
      expect(confirmed.progress, .6);
      final row = (await runs.history()).single;
      expect(
        jsonDecode(row['runtime_json'] as String)['finishedEarly'],
        isTrue,
      );
      expect(
        jsonDecode(row['snapshot_json'] as String)['occurrenceId'],
        choices.last.id,
      );
    },
  );
  test(
    'failure after linking rolls back both records, recording survives',
    () async {
      await repo.addCardioOccurrence(plan, start, five);
      final id = await run();
      final option = (await repo.matchingAppointments(id)).single;
      await db.execute(
        "CREATE TRIGGER reject_update BEFORE UPDATE ON cardio_session_details BEGIN SELECT RAISE(ABORT,'full'); END",
      );
      await expectLater(
        repo.assignSession(id, option),
        throwsA(isA<DatabaseException>()),
      );
      expect((await repo.matchingAppointments(id)).single.id, option.id);
      expect(await runs.history(), hasLength(1));
    },
  );
}
