import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:trainy/models/cardio.dart';
import 'package:trainy/models/training_program.dart';
import 'package:trainy/providers/cardio_provider.dart';
import 'package:trainy/repositories/cardio_repository.dart';
import 'package:trainy/repositories/training_program_repository.dart';
import 'package:trainy/services/automatic_run_adjustment.dart';
import 'package:trainy/services/cardio_health_service.dart';
import 'package:trainy/services/cardio_training.dart';
import 'package:trainy/services/database_schema_v2.dart';
import 'package:trainy/services/database_service.dart';
import 'package:trainy/services/generated/cardio_api.g.dart';
import 'package:trainy/services/running_fitness.dart';

import 'support/confirmed_profiles.dart';

class _Recorder extends CardioHostApi {
  Map<String, dynamic>? current;
  var acks = 0;
  @override
  Future<String?> state() async => current == null ? null : jsonEncode(current);
  @override
  Future<String> samples(int afterSequence) async => '[]';
  @override
  Future<void> acknowledge(String sessionId) async {
    current = null;
    acks++;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final now = DateTime.now();
  final nextDay = DateTime(now.year, now.month, now.day + 1);
  final run = CardioWorkout(
    name: 'Easy',
    ruleVersion: 6,
    trainingPhase: 'build',
    templateCode: 'easySession',
    steps: [
      CardioStep(amount: 1200, targetSource: 'estimated', maxSpeed: 1.75),
    ],
    estimatedSeconds: 1200,
  );
  late Database db;
  late CardioRepository repo;
  late TrainingProgramRepository programs;
  late CardioProvider provider;
  late _Recorder recorder;
  setUpAll(sqfliteFfiInit);
  setUp(() async {
    db = await databaseFactoryFfi.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        version: DatabaseSchemaV2.schemaVersion,
        onCreate: (db, _) => DatabaseSchemaV2.create(db),
        onConfigure: (db) => db.execute('PRAGMA foreign_keys=ON'),
      ),
    );
    final service = DatabaseService(database: db);
    repo = CardioRepository(database: service);
    programs = TrainingProgramRepository(database: service);
    recorder = _Recorder();
    provider = CardioProvider(repository: repo, api: recorder);
    await repo.saveProfile(
      confirmedRunner({
        'planning': {
          ...confirmedPlanning.toJson(),
          'easySpeed': 1.75,
          'desiredDays': 1,
        },
      }),
    );
    final p = TrainingProgram(
      name: 'Run',
      start: nextDay,
      runningDays: [nextDay.weekday],
    );
    await programs.save(
      p,
      running: RunningPlanProposal(
        id: p.id,
        request: RunningPlanRequest(startDate: nextDay, targetMeters: 5000),
        baseWeeks: 0,
        warnings: [],
        occurrences: [
          ScheduledCardioWorkout(
            id: 'next',
            planId: p.id,
            date: nextDay,
            workout: run,
          ),
        ],
      ),
    );
  });
  tearDown(() async {
    provider.dispose();
    expect(await db.rawQuery('PRAGMA foreign_key_check'), isEmpty);
    await db.close();
  });

  Future<String> complete(
    int days, {
    String? occurrenceId,
    bool early = false,
  }) async {
    final id = await repo.begin(run, occurrenceId: occurrenceId);
    final time = now.subtract(Duration(days: days)).millisecondsSinceEpoch;
    await db.update(
      'activity_sessions',
      {'started_at_utc': time},
      where: 'id=?',
      whereArgs: [id],
    );
    await repo.saveRuntime({
      'sessionId': id,
      'status': 'completed',
      'sport': 'running',
      'startedAt': time,
      'endedAt': time + 1800000,
      'activeSeconds': 1800,
      'distanceMeters': 3204,
      'measurementVersion': 2,
      'distanceMeasured': true,
      'gpsCoveredSeconds': 1800,
      'plannedGpsCoveredSeconds': 1800,
      'goalReached': !early,
      'finishedEarly': early,
      'results': [
        {'id': 'part', 'seconds': 1800, 'meters': 3204},
      ],
    });
    return id;
  }

  test(
    'a failed completion never displays an unsaved summary and can retry',
    () async {
      final id = await repo.begin(run);
      recorder.current = {
        'sessionId': id,
        'status': 'completed',
        'activeSeconds': 100,
      };
      await db.execute(
        """CREATE TRIGGER full_disk BEFORE UPDATE ON activity_sessions
        BEGIN SELECT RAISE(ABORT, 'full'); END""",
      );
      await provider.poll();
      expect(provider.saveFailed, isTrue);
      expect(provider.runtime!['status'], isNot('completed'));
      expect(recorder.acks, 0);
      expect(await repo.history(), isEmpty);
      await db.execute('DROP TRIGGER full_disk');
      await provider.finish();
      expect(provider.runtime!['status'], 'completed');
      expect(provider.saveFailed, isFalse);
      expect(recorder.acks, 1);
      expect(await repo.history(), hasLength(1));
    },
  );

  test(
    'partial completion and feedback survive concurrent watch import',
    () async {
      final id = await complete(1, occurrenceId: 'next', early: true);
      final time = now.subtract(const Duration(days: 1)).millisecondsSinceEpoch;
      await Future.wait([
        repo.feedback(id, null, null, recovery: 'ready'),
        CardioHealthService(repo).accept(
          {
            'provider': 'health_connect',
            'sourceId': 'watch',
            'externalId': 'record',
            'sport': 'running',
            'start': time,
            'end': time + 1800000,
            'distance': 3250,
            'activeSeconds': 1800,
          },
          linkSessionId: id,
          name: 'Run',
          includeRoute: false,
        ),
      ]);
      final item = (await repo.occurrences()).single;
      expect(item.status, 'skipped');
      expect(item.sessionId, id);
      final data = (await repo.history()).single;
      final snapshot = jsonDecode(data['snapshot_json'] as String);
      expect(snapshot['feedback']['discomfort'], isNull);
      expect(snapshot['feedback']['rpe'], isNull);
      expect(snapshot['feedback']['recovery'], 'ready');
      expect(snapshot['recordings'], hasLength(1));
      final fitness = await repo.fitness();
      expect(fitness.excluded[id], 'incomplete');
      expect(fitness.actualWeeklySeconds, 450);
      expect(fitness.toleratedRuns, 0);
    },
  );

  test('the planned part needs its own 85% coverage and explicit feedback', () {
    RunningFitnessSnapshot fitness(
      double covered, {
      bool? discomfort = false,
    }) => RunningFitness().evaluate([
      for (final days in [1, 3, 5])
        {
          'id': 's$days',
          'started_at_utc':
              now.subtract(Duration(days: days)).millisecondsSinceEpoch,
          'runtime_json': jsonEncode({
            'sport': 'running',
            'status': 'completed',
            'activeSeconds': 1800,
            'measurementVersion': 2,
            'distanceMeters': 3204,
            'plannedGpsCoveredSeconds': covered,
            'gpsCoveredSeconds': covered + 600,
            'goalReached': true,
            'results': [
              {'seconds': 1200, 'meters': 2100},
              {'seconds': 600, 'meters': 1104, 'continuation': true},
            ],
          }),
          'snapshot_json': jsonEncode({
            'workout': run.toJson(),
            'feedback': {
              'rpe': 4,
              'discomfort': discomfort,
              'talkComfort': true,
              'recovery': 'ready',
            },
          }),
        },
    ], now);
    expect(fitness(960).easySpeed, isNull);
    expect(fitness(1019).easySpeed, isNull);
    expect(fitness(1020).easySpeed, 1.75);
    expect(fitness(1020, discomfort: null).easySpeed, isNull);
    expect(AutomaticRunAdjustment.withinPaceLimit(2, 2.04), isTrue);
    expect(AutomaticRunAdjustment.withinPaceLimit(2, 2.041), isFalse);
    expect(AutomaticRunAdjustment.withinPaceLimit(2, 1.959), isFalse);
  });

  test(
    'high effort in planned intervals alone does not reduce future load',
    () {
      RunningFitnessSnapshot fitness(String template) =>
          RunningFitness().evaluate([
            {
              'id': 'interval',
              'started_at_utc': now.millisecondsSinceEpoch,
              'runtime_json': jsonEncode({
                'sport': 'running',
                'status': 'completed',
                'activeSeconds': 1200,
                'distanceMeters': 2500,
              }),
              'snapshot_json': jsonEncode({
                'workout': {'templateCode': template},
                'feedback': {
                  'rpe': 8,
                  'discomfort': false,
                  'recovery': 'ready',
                },
              }),
            },
          ], now);
      expect(fitness('intervalSession').difficult, isFalse);
      expect(fitness('easySession').difficult, isTrue);
    },
  );

  test(
    'one automatic pace update preserves other current conversational targets',
    () async {
      final p = await repo.profile();
      await repo.saveProfile(
        AthleteRunningProfile.fromJson({
          ...p.toJson(),
          'referenceKind': 'easy',
          'referenceSeconds': 5000 / 1.75,
          'referenceDate':
              now.subtract(const Duration(days: 8)).toIso8601String(),
        }),
      );
      final reported = jsonEncode({
        ...run.toJson(),
        'steps': [
          run.steps.single.copyWith(targetSource: 'easyReported').toJson(),
        ],
      });
      await db.update('cardio_occurrences', {'workout_json': reported});
      await db.insert('cardio_occurrences', {
        'id': 'later',
        'plan_id': (await repo.occurrences()).single.planId,
        'local_date': dateKey(DateTime(now.year, now.month, now.day + 3)),
        'workout_json': reported,
      });
      for (final days in [5, 3, 1]) {
        final id = await complete(days);
        await repo.feedback(id, 4, false, talkComfort: true, recovery: 'ready');
      }

      final saved = await repo.profile();
      final dates = await repo.occurrences();
      expect(saved.planning.easySpeed, closeTo(1.78, .00001));
      expect(saved.planning.paceUpdatedAt, isNotNull);
      expect(dates, hasLength(2));
      for (final date in dates) {
        final first = date.id == 'next';
        final step = date.workout.steps.single;
        expect(step.targetSource, first ? 'easyHistory' : 'easyReported');
        expect(step.maxSpeed, closeTo(first ? 1.78 : 1.75, .00001));
        final active = CardioTraining.effectiveWorkout(
          date.workout,
          saved,
          now: date.date,
        );
        expect(active.steps.single.hasPace, isTrue);
        final spoken =
            CardioTraining.recordingSteps(
              active,
              DistanceSystem.metric,
              (s) => s,
              'de',
            ).single;
        expect(spoken['startCue'], contains('pro Kilometer'));
      }
    },
  );

  test(
    'pace adjustment and undo restore calendar and profile exactly once',
    () async {
      final stale = await repo.profile();
      for (final days in [5, 3, 1]) {
        final id = await complete(days);
        await repo.feedback(id, 4, false, talkComfort: true, recovery: 'ready');
      }
      await provider.load();
      final adjustment = provider.automaticAdjustment!;
      expect(adjustment['reason'], 'easyPaceEvidence');
      await repo.saveProfile(stale);
      final beforeUndo = await repo.profile();
      expect(beforeUndo.planning.adaptationHistory, hasLength(1));
      expect(beforeUndo.planning.easySpeed, closeTo(1.78, .00001));
      final step = (await repo.occurrences()).single.workout.steps.single;
      expect(step.amount, 1200);
      expect(step.maxSpeed, closeTo(1.78, .00001));
      final key = adjustment['evidenceKey'] as String;
      await repo.undoAutomaticAdaptation(key);
      await repo.undoAutomaticAdaptation(key);
      await repo.saveProfile(beforeUndo);
      await provider.load();
      expect(provider.automaticAdjustment, isNull);
      expect(provider.profile.planning.easySpeed, 1.75);
      expect(provider.profile.planning.paceUpdatedAt, isNull);
      expect((await repo.occurrences()).single.workout.toJson(), run.toJson());
      final id = provider.history.first['id'] as String;
      await repo.feedback(id, 4, false, talkComfort: true, recovery: 'ready');
      await repo.feedback(id, 3, false, talkComfort: true, recovery: 'ready');
      expect((await repo.profile()).planning.adaptationHistory, hasLength(1));
      expect((await repo.occurrences()).single.workout.toJson(), run.toJson());
      final newId = await complete(2);
      await repo.feedback(
        newId,
        4,
        false,
        talkComfort: true,
        recovery: 'ready',
      );
      expect((await repo.profile()).planning.adaptationHistory, hasLength(2));
    },
  );

  test(
    'duration increases at most five percent when the week has capacity',
    () async {
      for (final days in [5, 3, 1]) {
        await repo.feedback(await complete(days), 4, false, recovery: 'ready');
      }
      final next = (await repo.occurrences()).single.workout;
      expect(next.steps.single.amount, 1260);
      expect(next.estimatedSeconds, 1260);
      expect(next.steps.single.maxSpeed, 1.75);
      expect(
        (await repo.profile()).planning.adaptationHistory.single['reason'],
        'buildLoad',
      );
    },
  );
  test('a strength appointment can exhaust the same day budget', () async {
    await db.insert('workout_templates', {
      'id': 'gym',
      'name': 'Gym',
      'primary_goal_code': 'strength',
      'created_at_utc': 1,
      'updated_at_utc': 1,
    });
    final plan = (await programs.plans()).single;
    await programs.save(
      plan.copyWith(
        slots: [
          ProgramSlot(
            weekday: nextDay.weekday,
            label: 'upper',
            workoutId: 'gym',
          ),
        ],
        strengthSettings: {'minutes': 40, 'dailyLimit': 60},
      ),
    );
    for (final days in [5, 3, 1]) {
      await repo.feedback(await complete(days), 4, false, recovery: 'ready');
    }
    expect((await repo.occurrences()).single.workout.toJson(), run.toJson());
    expect((await repo.profile()).planning.adaptationHistory, isEmpty);
  });
  test(
    'recovery never silently removes routes or changes manual targets',
    () async {
      for (final replacement in [
        CardioWorkout.fromJson({
          ...run.toJson(),
          'routeName': 'Park',
          'routeMeters': 4000,
        }),
        CardioWorkout.fromJson({
          ...run.toJson(),
          'steps': [CardioStep().toJson()],
        }),
      ]) {
        await db.update('cardio_occurrences', {
          'workout_json': jsonEncode(replacement.toJson()),
        });
        final id = await complete(replacement.routeName == null ? 3 : 1);
        await repo.feedback(id, 4, false, recovery: 'poor');
        expect(
          (await repo.occurrences()).single.workout.toJson(),
          replacement.toJson(),
        );
      }
      expect((await repo.profile()).planning.adaptationHistory, isEmpty);
    },
  );
  test(
    'poor recovery changes duration alone, protected once started',
    () async {
      final id = await complete(1);
      await repo.feedback(id, null, null, recovery: 'poor');
      await provider.load();
      final key = provider.automaticAdjustment!['evidenceKey'] as String;
      final next = (await repo.occurrences()).single.workout;
      expect(next.steps.single.amount, 960);
      expect(next.steps.single.maxSpeed, 1.75);
      await repo.begin(next, occurrenceId: 'next');
      await expectLater(repo.undoAutomaticAdaptation(key), throwsStateError);
      expect(
        (await repo.occurrences()).single.workout.steps.single.amount,
        960,
      );
    },
  );
}
