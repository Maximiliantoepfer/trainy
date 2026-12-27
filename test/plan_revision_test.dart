import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:trainy/models/training_program.dart';
import 'package:trainy/repositories/cardio_repository.dart';
import 'package:trainy/repositories/training_program_repository.dart';
import 'package:trainy/services/cardio_training.dart';
import 'package:trainy/services/database_schema_v2.dart';
import 'package:trainy/services/database_service.dart';

import 'support/confirmed_profiles.dart';

import 'package:trainy/services/running_replan.dart';

void main() {
  late Database db;
  late TrainingProgramRepository repo;
  late CardioRepository cardio;
  final start = DateTime(2030, 1, 7); // Monday, safely in the future.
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
    await seedProfiles(db);
  });
  tearDown(() async {
    expect(await db.rawQuery('PRAGMA foreign_key_check'), isEmpty);
    await db.close();
  });
  TrainingProgram strength(String name) => TrainingProgram(
    name: name,
    start: start,
    slots: ProgramSplits.slots([2, 4], 'fullBody'),
  );

  RunningPlanProposal proposal() => RunningPlanGenerator().generate(
    confirmedRunner(),
    RunningPlanRequest(targetMeters: 5000, startDate: start),
    (s) => s,
  );
  Future<TrainingProgram> mixed({bool bounded = false}) async {
    await repo.initialize();
    final p = strength('Mixed').copyWith(
      runningDays: [1, 3, 5],
      endDate: bounded ? DateTime(2030, 1, 20) : null,
    );
    await repo.save(p, running: proposal());
    return p;
  }

  test('B: invalid edit reference rolls back and preserves draft', () async {
    final p = await mixed();
    final old = (await cardio.occurrences()).first;
    final draft = 'plan:${p.id}';
    await repo.saveDraft(draft, {'step': 3});
    await expectLater(
      repo.save(
        p.copyWith(name: 'New'),
        running: proposal(),
        runningEdits: {'missing'},
      ),
      throwsStateError,
    );
    expect((await repo.plans()).single.name, 'Mixed');
    expect((await cardio.occurrences()).first.id, old.id);
    expect(await repo.draft(draft), {'step': 3});
  });
  test('C: replan respects the inclusive two week window', () async {
    final p = await mixed(bounded: true);
    final engine = RunningReplan(cardio);
    final preview = await engine.preview(
      p,
      (s) => s,
      now: DateTime(2029, 12, 31),
    );
    await engine.apply(preview);
    for (final rows in [preview.after, await cardio.occurrences()]) {
      expect(rows, hasLength(6));
      expect(
        rows.every(
          (e) => !e.date.isBefore(start) && !e.date.isAfter(p.endDate!),
        ),
        isTrue,
      );
    }
  });
  test(
    'D: undo restores origin and automatic status, protects a later edit',
    () async {
      await mixed();
      final origins = await db.query('cardio_occurrence_origins');
      final first = (await cardio.occurrences()).first;
      final receipt = await cardio.move(first, DateTime(2030, 1, 8));
      await cardio.undoMove(receipt);
      final restored = (await cardio.occurrences()).first;
      expect(restored.date, first.date);
      expect(restored.locked, first.locked);
      expect(await db.query('cardio_occurrence_origins'), origins);
      final second = await cardio.move(restored, DateTime(2030, 1, 8));
      await cardio.move(
        (await cardio.occurrences()).first,
        DateTime(2030, 1, 9),
      );
      await expectLater(cardio.undoMove(second), throwsStateError);
    },
  );
  test('E: a series crossing plan end is rejected atomically', () async {
    await mixed(bounded: true);
    final origins = await db.query('cardio_occurrence_origins');
    final saved = await cardio.occurrences();
    await expectLater(
      cardio.move(saved.first, DateTime(2030, 1, 14), future: true),
      throwsStateError,
    );
    expect(
      (await cardio.occurrences()).map((e) => e.date),
      saved.map((e) => e.date),
    );
    expect(await db.query('cardio_occurrence_origins'), origins);
  });
  test('F: rebuilding from a historic start cannot erase the future', () async {
    await repo.initialize();
    final old = DateTime(2023, 1, 2);
    final p = strength('Mixed').copyWith(start: old, runningDays: [1, 3, 5]);
    await repo.save(p, running: proposal());
    final before = await cardio.occurrences();
    expect(before, isNotEmpty);
    final past = RunningPlanGenerator().generate(
      confirmedRunner(),
      RunningPlanRequest(targetMeters: 5000, startDate: old),
      (s) => s,
    );
    await expectLater(repo.save(p, running: past), throwsStateError);
    expect(
      (await cardio.occurrences()).map((e) => e.id),
      before.map((e) => e.id),
    );
  });
  test('G: moved Monday counts once without changing the next week', () async {
    final p = await mixed(bounded: true);
    await cardio.move((await cardio.occurrences()).first, DateTime(2030, 1, 8));
    final engine = RunningReplan(cardio);
    final preview = await engine.preview(p, (s) => s, now: start);
    await engine.apply(preview);
    expect(preview.after.map((e) => e.date.weekday), [2, 3, 5, 1, 3, 5]);
    expect((await cardio.occurrences()).map((e) => e.date.weekday), [
      2,
      3,
      5,
      1,
      3,
      5,
    ]);
  });
}
