import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:trainy/models/cardio.dart';
import 'package:trainy/models/training_program.dart';
import 'package:trainy/repositories/cardio_repository.dart';
import 'package:trainy/repositories/training_program_repository.dart';
import 'package:trainy/services/cardio_training.dart';
import 'package:trainy/services/database_schema_v2.dart';
import 'package:trainy/services/database_service.dart';

void main() {
  final start = DateTime(2030, 1, 7);
  DateTime day(int offset) => DateTime(2030, 1, 7 + offset);
  late Database db;
  late TrainingProgramRepository repo;
  late CardioRepository cardio;
  final run = CardioWorkout(name: 'Solo', steps: [CardioStep()]);
  TrainingProgram plan(String name, {String workout = 'home'}) =>
      TrainingProgram(
        name: name,
        start: start,
        slots: [ProgramSlot(weekday: 1, label: 'upper', workoutId: workout)],
      );
  setUpAll(sqfliteFfiInit);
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
    repo = TrainingProgramRepository(database: service);
    cardio = CardioRepository(database: service);
    for (final id in ['home', 'gym']) {
      await db.insert('workout_templates', {
        'id': id,
        'name': id,
        'primary_goal_code': 'strength',
        'created_at_utc': 1,
        'updated_at_utc': 1,
      });
    }
  });
  tearDown(() async {
    expect(await db.rawQuery('PRAGMA foreign_key_check'), isEmpty);
    await db.close();
  });

  test(
    'manual workout and run need no generator profile or recurrence',
    () async {
      final p = plan('Manual');
      await repo.save(p);
      await repo.addCardioOccurrence(p, day(1), run);
      final saved = (await repo.plans()).single;
      expect(saved.runningDays, isEmpty);
      final entries = await repo.entries(saved, start, day(14));
      expect(entries.where((e) => e.cardio != null).single.date, day(1));
      expect(entries.where((e) => e.kind == 'strength'), hasLength(2));
      await repo.save(plan('Another'));
      await repo.activate(p.id);
      expect(await repo.activeId(), p.id);
    },
  );

  test(
    'manual running proposal preserves explicit dates and preview origins without a profile',
    () async {
      final p = TrainingProgram(name: 'Manual', start: start, runningDays: [3]);
      final proposal = RunningPlanProposal(
        id: p.id,
        request: RunningPlanRequest(startDate: start, targetMeters: 5000),
        occurrences: [
          ScheduledCardioWorkout(
            id: 'own',
            planId: p.id,
            date: day(2),
            workout: run,
            locked: true,
          ),
        ],
        baseWeeks: 0,
        warnings: [],
      );
      await repo.save(
        p,
        manualRunning: true,
        running: proposal,
        runningEdits: {'own'},
        runningOrigins: {'own': day(1)},
      );
      final item = (await cardio.occurrences()).single;
      expect(item.locked, isTrue);
      expect(item.date, day(2));
      expect(
        (await db.query('cardio_occurrence_origins')).single['original_date'],
        dateKey(day(1)),
      );
      await repo.save(plan('Another'));
      await repo.activate(p.id);
      expect((await repo.entries(p, start, day(21))).single.id, item.id);
    },
  );

  test(
    'only the committed draft is removed and a stale save cannot undo a move',
    () async {
      final p = plan('Original');
      final base = await repo.revision(p.id);
      await repo.saveDraft('plan:new', {'program': plan('Other').toJson()});
      await repo.saveDraft('edit', {'program': p.toJson()});
      await repo.save(p, expectedRevision: base, draftId: 'edit');
      expect(await repo.draft('edit'), isNull);
      expect(await repo.draft('plan:new'), isNotNull);
      final current = await repo.revision(p.id);
      await repo.save(p, expectedRevision: base, draftId: 'edit');
      expect(await repo.revision(p.id), current);
      final e = (await repo.entries(p, start, day(7))).single;
      await repo.moveStrength(p, e, day(1), future: false);
      await repo.saveDraft('edit', {'program': p.toJson()});
      await expectLater(
        repo.save(
          p.copyWith(name: 'Stale'),
          expectedRevision: current,
          draftId: 'edit',
        ),
        throwsStateError,
      );
      expect(await repo.draft('edit'), isNotNull);
      expect((await repo.plans()).single.name, 'Original');
      await expectLater(
        repo.moveStrength(p, e, day(2), future: false),
        throwsStateError,
      );
      final moved = (await repo.entries(p, start, day(7))).single;
      expect(moved.date, day(1));
      await repo.moveStrength(p, moved, start, future: false);
      expect(await db.query('plan_slot_overrides'), isEmpty);
      expect(await repo.carryOverOptions(p), isEmpty);
    },
  );

  test(
    'restart copies only selected exceptions once and shares their completion',
    () async {
      final old = plan('Original');
      await repo.save(old);
      final entry = (await repo.entries(old, start, day(7))).single;
      await repo.moveStrength(old, entry, day(1), future: false);
      await repo.addCardioOccurrence(old, day(2), run);
      await repo.addCardioOccurrence(old, day(5), run);
      final options = await repo.carryOverOptions(old);
      expect(options.map((e) => e.date), [day(1), day(2), day(5)]);
      final next = plan('New', workout: 'gym').copyWith(runningDays: [3]);
      final base = await repo.revision(next.id);
      for (var i = 0; i < 2; i++) {
        await repo.save(
          next,
          carryOver: options.take(2).toList(),
          expectedRevision: base,
          manualRunning: true,
        );
      }
      final current = (await repo.plans()).singleWhere((p) => p.id == next.id);
      final saved = await repo.entries(current, start, day(14));
      expect(saved.map((e) => e.date), [day(1), day(2), day(7)]);
      expect(saved.first.workoutId, 'home');
      expect(saved.last.workoutId, 'gym');
      final copied = saved.singleWhere((e) => e.cardio != null);
      expect(copied.id, isNot(options[1].id));
      expect(copied.cardio!.locked, isTrue);
      expect(
        (await repo.entries(old, start, day(7))).map((e) => e.id),
        options.map((e) => e.id),
      );
      await db.update(
        'cardio_occurrences',
        {'status': 'completed'},
        where: 'id=?',
        whereArgs: [copied.id],
      );
      await db.insert('activity_sessions', {
        'id': 'done',
        'workout_id': saved.first.workoutId,
        'activity_type': 'strength',
        'status': 'completed',
        'name_snapshot': 'Training',
        'started_at_utc': day(1).millisecondsSinceEpoch,
        'ended_at_utc': day(1).millisecondsSinceEpoch + 60000,
        'timezone_offset_minutes': 0,
        'created_at_utc': 1,
      });
      await db.insert('strength_session_links', {
        'occurrence_id': saved.first.id,
        'plan_id': next.id,
        'session_id': 'done',
      });
      await repo.activate(old.id);
      final original = (await repo.entries(
        old,
        start,
        day(7),
      )).singleWhere((e) => e.id == options[1].id);
      expect(original.completed, isTrue);
      final restored = await repo.weekEntries(old, start, day(7));
      final strength = restored.singleWhere((e) => e.kind == 'strength');
      expect(strength.completed, isTrue);
      expect(strength.sessionId, 'done');
      expect((await repo.carryOverOptions(old)).map((e) => e.id), [
        options[2].id,
      ]);
      expect(await db.query('activity_sessions'), hasLength(1));
      expect(
        (await db.query('strength_session_links')).single['plan_id'],
        next.id,
      );
    },
  );

  test(
    'restart rejects out of range and stale selections atomically',
    () async {
      final old = plan('Old');
      await repo.save(old);
      await repo.addCardioOccurrence(old, day(6), run);
      final options = await repo.carryOverOptions(old);
      final next = plan('New').copyWith(runningDays: [7]);
      await expectLater(
        repo.save(
          next.copyWith(endDate: day(5)),
          manualRunning: true,
          carryOver: options,
        ),
        throwsStateError,
      );
      await cardio.move(options.single.cardio!, day(4));
      await expectLater(
        repo.save(next, manualRunning: true, carryOver: options),
        throwsStateError,
      );
      expect(await repo.activeId(), old.id);
      expect((await repo.plans()).single.id, old.id);
      expect((await cardio.occurrences()).single.date, day(4));
    },
  );

  test(
    'an old active run without a foreign key blocks swapping or switching',
    () async {
      final old = plan('Old');
      await repo.save(old);
      await repo.addCardioOccurrence(old, day(1), run);
      final entries = await repo.entries(old, start, day(7));
      final id = await cardio.begin(run, occurrenceId: entries.last.id);
      await db.update('cardio_occurrences', {'session_id': null});
      final refreshed = await repo.entries(old, start, day(7));
      expect(refreshed.last.sessionId, id);
      await expectLater(
        repo.swapEntries(entries.first, entries.last),
        throwsStateError,
      );
      await expectLater(repo.save(plan('New')), throwsStateError);
      expect((await repo.plans()).single.id, old.id);
      expect(await db.query('plan_slot_overrides'), isEmpty);
    },
  );

  test(
    'a series cannot silently lose its last day when shifted past plan end',
    () async {
      final p = plan('Two weeks').copyWith(endDate: day(13));
      await repo.save(p);
      final list = await repo.entries(p, start, day(21));
      await expectLater(
        repo.moveStrength(p, list.first, day(7), future: true),
        throwsStateError,
      );
      final restored = (await repo.plans()).single;
      expect(
        (await repo.entries(restored, start, day(21))).map((e) => e.date),
        [day(0), day(7)],
      );
    },
  );
}
