import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:trainy/models/cardio.dart';
import 'package:trainy/models/training_program.dart';
import 'package:trainy/models/workout_planning.dart';
import 'package:trainy/providers/cardio_provider.dart';
import 'package:trainy/providers/training_program_provider.dart';
import 'package:trainy/repositories/cardio_repository.dart';
import 'package:trainy/repositories/training_program_repository.dart';
import 'package:trainy/repositories/workout_planning_repository.dart';
import 'package:trainy/services/database_schema_v2.dart';
import 'package:trainy/services/database_service.dart';
import 'package:trainy/services/generated/cardio_api.g.dart';

class _CountingDatabase extends DatabaseService {
  _CountingDatabase(Database db) : super(database: db);
  int reads = 0;

  @override
  Future<List<Map<String, Object?>>> query(
    String table, {
    bool? distinct,
    List<String>? columns,
    String? where,
    List<Object?>? whereArgs,
    String? groupBy,
    String? having,
    String? orderBy,
    int? limit,
  }) {
    reads++;
    return super.query(
      table,
      distinct: distinct,
      columns: columns,
      where: where,
      whereArgs: whereArgs,
      groupBy: groupBy,
      having: having,
      orderBy: orderBy,
      limit: limit,
    );
  }

  @override
  Future<List<Map<String, Object?>>> rawQuery(
    String sql, [
    List<Object?>? arguments,
  ]) {
    reads++;
    return super.rawQuery(sql, arguments);
  }
}

class _Recorder extends CardioHostApi {
  int reads = 0;
  String? current;
  int acknowledgements = 0;
  @override
  Future<String> capabilities() async => '{}';
  @override
  Future<String?> state() async {
    reads++;
    return current;
  }

  @override
  Future<String> samples(int afterSequence) async => '[]';
  @override
  Future<void> acknowledge(String sessionId) async {
    if (++acknowledgements == 1) throw StateError('lost_ack');
    current = null;
  }
}

class _CardioData extends CardioRepository {
  int recoveryReads = 0;
  int saves = 0;
  Completer<List<Map<String, Object?>>>? pendingHistory;
  @override
  Future<void> saveRuntime(Map<String, dynamic> runtime) async {
    saves++;
  }

  @override
  Future<AthleteRunningProfile> profile() async =>
      const AthleteRunningProfile();
  @override
  Future<List<CardioWorkout>> workouts() async => [];
  @override
  Future<List<ScheduledCardioWorkout>> occurrences() async => [];
  @override
  Future<List<Map<String, Object?>>> history() async =>
      pendingHistory == null
          ? [
            {'id': 'new'},
          ]
          : await pendingHistory!.future;
  @override
  Future<List<Map<String, Object?>>> recoverable() async {
    recoveryReads++;
    return [];
  }
}

class _Calendar extends TrainingProgramRepository {
  int reads = 0;
  @override
  Future<List<ProgramEntry>> weekEntries(
    TrainingProgram? p,
    DateTime from,
    DateTime to,
  ) async {
    reads++;
    return [
      for (
        var date = from;
        date.isBefore(to);
        date = DateTime(date.year, date.month, date.day + 7)
      )
        ProgramEntry(
          id: dateKey(date),
          planId: '',
          date: date,
          name: 'Run',
          kind: 'running',
        ),
    ];
  }
}

void main() {
  test(
    'four neighboring weeks share one read, later refresh reloads',
    () async {
      final repo = _Calendar();
      final plans = TrainingProgramProvider(repository: repo);
      addTearDown(plans.dispose);
      final dates = List.generate(4, (i) => DateTime(2026, 3, 16 + 7 * i));
      final weeks = await Future.wait(
        dates.map((date) => plans.calendarWeek(null, date)),
      );
      expect(weeks.map((week) => week.single.date), dates);
      expect(repo.reads, 1);
      await plans.calendarWeek(null, dates.first);
      expect(repo.reads, 2);
    },
  );

  testWidgets('a deferred startup read cannot overwrite a newer save', (
    tester,
  ) async {
    final delayed = Completer<List<Map<String, Object?>>>();
    final repo = _CardioData()..pendingHistory = delayed;
    final cardio = CardioProvider(repository: repo, api: _Recorder());
    addTearDown(cardio.dispose);
    await cardio.initialize(deferHistory: true);
    expect(cardio.loaded, isTrue);
    expect(cardio.history, isEmpty);
    repo.pendingHistory = null;
    await cardio.load();
    delayed.complete([
      {'id': 'stale'},
    ]);
    await tester.pump();
    expect(cardio.history.single['id'], 'new');
  });

  testWidgets(
    'resume, recording and pending acknowledgement keep polling until durable',
    (tester) async {
      final api = _Recorder();
      final repo = _CardioData();
      final cardio = CardioProvider(repository: repo, api: api);
      addTearDown(cardio.dispose);
      await cardio.initialize();
      api.current = '{"sessionId":"run","status":"active"}';
      await cardio.onAppResumed();
      expect(cardio.active, isTrue);
      await tester.pump(const Duration(seconds: 1));
      expect(repo.saves, 2);
      api.current = '{"sessionId":"run","status":"completed"}';
      await tester.pump(const Duration(seconds: 1));
      expect(api.acknowledgements, 1);
      expect(repo.saves, 3);
      await tester.pump(const Duration(seconds: 1));
      expect(api.acknowledgements, 2);
      expect(repo.saves, 3);
      final reads = api.reads;
      await tester.pump(const Duration(seconds: 5));
      expect(api.reads, reads);
    },
  );
  testWidgets('a minute idle does not poll the recorder or SQL checkpoints', (
    tester,
  ) async {
    final api = _Recorder();
    final repo = _CardioData();
    final cardio = CardioProvider(repository: repo, api: api);
    addTearDown(cardio.dispose);
    await cardio.initialize();
    expect(api.reads, 1);
    expect(repo.recoveryReads, 1);
    for (var i = 0; i < 60; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    debugPrint(
      'Idle 60 s: ${api.reads - 1} state / ${repo.recoveryReads - 1} recovery calls',
    );
    expect(api.reads, 1);
    expect(repo.recoveryReads, 1);
  });

  test('workout list uses a bounded number of reads', () async {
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
    await db.insert('training_profiles_v2', {
      'id': 'home',
      'name': 'Home',
      'created_at_utc': 1,
      'updated_at_utc': 1,
    });
    for (var i = 1; i <= 3; i++) {
      await db.insert('exercises', {
        'id': 'ex:$i',
        'name': 'Exercise $i',
        'description': '',
        'trackedFields': '{}',
        'defaultValues': '{}',
        'lastValues': '{}',
        'units': '{}',
        'origin': 'custom',
      });
    }
    final data = _CountingDatabase(db);
    final repository = WorkoutPlanningRepository(database: data);
    final counts = <int>[];
    var created = 0;
    for (final n in [1, 20, 100]) {
      data.reads = 0;
      while (created < n) {
        await repository.createWorkout(
          WorkoutEditorDraft(
            creationId: 'draft-$created',
            name: 'Workout ${++created}',
            primaryGoal: WorkoutPrimaryGoal.strength,
            setupName: 'Home',
            profileId: 'home',
            exerciseIds: const ['ex:3', 'ex:1', 'ex:2'],
            optionalExerciseIds: const {'ex:1'},
          ),
        );
      }
      expect(data.reads, 0, reason: 'A new draft must not reload the library');
      final duration = Stopwatch()..start();
      final list = await repository.workouts();
      duration.stop();
      counts.add(data.reads);
      debugPrint(
        '$n workouts: ${data.reads} reads, ${duration.elapsedMicroseconds} µs',
      );
      expect(list, hasLength(n));
      for (final item in list) {
        expect(item.exerciseIds, ['ex:3', 'ex:1', 'ex:2']);
      }
    }
    expect(counts, everyElement(lessThanOrEqualTo(3)));
  });
}
