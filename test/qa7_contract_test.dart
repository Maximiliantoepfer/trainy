import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:trainy/models/cardio.dart';
import 'package:trainy/models/training_program.dart';
import 'package:trainy/repositories/cardio_repository.dart';
import 'package:trainy/repositories/training_program_repository.dart';
import 'package:trainy/services/database_schema_v2.dart';
import 'package:trainy/services/database_service.dart';

void main() {
  setUpAll(sqfliteFfiInit);
  late Database db;
  late TrainingProgramRepository programs;
  late CardioRepository runs;
  final today = DateTime.now();
  final day = DateTime(today.year, today.month, today.day);
  final next = DateTime(today.year, today.month, today.day + 1);
  final plan = TrainingProgram(
    name: 'Easy 5 km',
    start: day,
    runningDays: [day.weekday],
  );
  CardioWorkout run(double meters) => CardioWorkout(
    name: 'Easy run',
    templateCode: 'easy5k',
    steps: [CardioStep(goal: StepGoal.distance, amount: meters)],
  );
  setUp(() async {
    db = await databaseFactoryFfi.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        version: DatabaseSchemaV2.schemaVersion,
        onConfigure: (db) => db.execute('PRAGMA foreign_keys=ON'),
        onCreate: (db, _) => DatabaseSchemaV2.create(db),
      ),
    );
    final service = DatabaseService(database: db);
    programs = TrainingProgramRepository(database: service);
    runs = CardioRepository(database: service);
    await programs.save(plan, manualRunning: true);
    await programs.addCardioOccurrence(plan, day, run(5000));
  });
  tearDown(() async => db.close());

  Future<String> saveFree(double meters) async {
    final workout = run(meters);
    final id = await runs.begin(workout);
    await runs.saveRuntime({
      'sessionId': id,
      'sport': 'running',
      'status': 'completed',
      'goalReached': true,
      'finishedEarly': false,
      'distanceMeters': meters,
      'activeSeconds': 1800,
      'gps': 'gpsReady',
      'results': [
        {
          'id': workout.expandedSteps().single.id,
          'meters': meters,
          'seconds': 1800,
        },
      ],
    });
    return id;
  }

  test(
    'a completed 3 km run assigned to 5 km cannot justify an increase',
    () async {
      final id = await saveFree(3000);
      expect((await runs.fitness()).sourceIds, contains(id));
      final choice = (await programs.matchingAppointments(id)).single;
      await programs.assignSession(id, choice);
      final entry = (await programs.entries(plan, day, next)).single;
      expect(entry.progress, .6);
      expect(entry.partial, isTrue);
      await programs.confirmPartial(entry);
      final raw = (await runs.history()).single['runtime_json'] as String;
      expect(jsonDecode(raw)['goalReached'], isTrue);
      final fitness = await runs.fitness();
      expect(fitness.excluded[id], 'incomplete');
      expect(fitness.actualWeeklySeconds, greaterThan(0));
      expect(fitness.weeklySeconds, 0);
      expect(fitness.longestSeconds, 0);
      expect(fitness.sourceIds, isNot(contains(id)));
    },
  );

  test('matching the full target retains normal evidence', () async {
    final id = await saveFree(5000);
    final choice = (await programs.matchingAppointments(id)).single;
    await programs.assignSession(id, choice);
    final entry = (await programs.entries(plan, day, next)).single;
    expect(entry.completed, isTrue);
    expect(entry.progress, 1);
    expect((await runs.fitness()).sourceIds, contains(id));
  });

  test('a shared template code alone does not link time to distance', () async {
    final timeRun = CardioWorkout(
      name: 'Easy 20 min',
      templateCode: 'easy5k',
      steps: [CardioStep(amount: 1200)],
    );
    final id = await runs.begin(timeRun);
    await runs.saveRuntime({
      'sessionId': id,
      'sport': 'running',
      'status': 'completed',
      'goalReached': true,
      'activeSeconds': 1200,
    });
    expect(await programs.matchingAppointments(id), isEmpty);
    final entries = await programs.weekEntries(plan, day, next);
    expect(entries.where((e) => e.isFree).single.sessionId, id);
    expect(entries.where((e) => !e.isFree).single.sessionId, isNull);
  });

  test('partial assignments do not inflate the next plan profile', () async {
    for (final ago in [6, 13, 20]) {
      final older = await saveFree(2000);
      await db.update(
        'activity_sessions',
        {
          'started_at_utc':
              day.subtract(Duration(days: ago)).millisecondsSinceEpoch,
        },
        where: 'id=?',
        whereArgs: [older],
      );
    }
    final id = await saveFree(3000);
    final choice = (await programs.matchingAppointments(id)).single;
    await programs.assignSession(id, choice);
    final nextProfile = await programs.withRecentLoad(
      const AthleteRunningProfile(),
      DateTime.now(),
    );
    expect(nextProfile.longestMeters, 2000);
    expect(nextProfile.weeklyMeters, 1500);
  });
}
