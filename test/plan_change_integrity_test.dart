import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:trainy/models/cardio.dart';
import 'package:trainy/models/training_program.dart';
import 'package:trainy/repositories/cardio_repository.dart';
import 'package:trainy/repositories/training_program_repository.dart';
import 'package:trainy/services/cardio_training.dart';
import 'package:trainy/services/database_schema_v2.dart';
import 'package:trainy/services/database_service.dart';
import 'package:trainy/services/running_replan.dart';
import 'support/confirmed_profiles.dart';

void main() {
  DateTime day(int n) => DateTime(2030, 1, 7 + n);
  late Database db;
  late TrainingProgramRepository repo;
  late CardioRepository cardio;
  late TrainingProgram original;
  ProgramSlot slot(String id, String workout) =>
      ProgramSlot(id: id, weekday: 1, label: 'upper', workoutId: workout);
  Future<TrainingProgram> reload() async => (await repo.plans()).single;
  Future<List<ProgramEntry>> week(int index) async =>
      repo.entries(await reload(), day(index * 7), day(index * 7 + 7));
  CardioWorkout run(String name) =>
      CardioWorkout(name: name, steps: [CardioStep()]);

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
    repo = TrainingProgramRepository(database: service);
    cardio = CardioRepository(database: service);
    for (final id in ['before', 'after', 'custom']) {
      await db.insert('workout_templates', {
        'id': id,
        'name': id,
        'primary_goal_code': 'strength',
        'created_at_utc': 1,
        'updated_at_utc': 1,
      });
    }
    original = TrainingProgram(
      name: 'Test',
      start: day(0),
      slots: [slot('old', 'before')],
    );
    await repo.save(original);
  });
  tearDown(() async {
    expect(await db.rawQuery('PRAGMA foreign_key_check'), isEmpty);
    await db.close();
  });

  test(
    'changing the weekly strength day never doubles a moved session',
    () async {
      await repo.moveStrength(
        original,
        (await week(1)).single,
        day(9),
        future: false,
      );
      await repo.save(
        original.copyWith(slots: [original.slots.single.copyWith(weekday: 2)]),
        effectiveFrom: day(7),
      );
      final entries = await repo.entries(await reload(), day(0), day(21));
      expect(entries.map((e) => e.date), [day(0), day(9), day(15)]);
      expect(entries[1].originalDate, day(8));
    },
  );
  test(
    'an active run cannot be skipped, even when a legacy link is missing',
    () async {
      final workout = run('Active');
      await repo.addCardioOccurrence(original, day(0), workout);
      final current = (await cardio.occurrences()).single;
      await cardio.begin(workout, occurrenceId: current.id);
      await db.update('cardio_occurrences', {'session_id': null});
      await expectLater(cardio.skipOccurrence(current.id), throwsStateError);
      expect((await cardio.occurrences()).single.status, 'planned');
    },
  );
  test(
    'a manually targeted run stays fixed when rebuilding from the shared editor',
    () async {
      await seedProfiles(db);
      final mixed = original.copyWith(runningDays: [1, 3, 5]);
      RunningPlanProposal proposal(String id, CardioWorkout workout) =>
          RunningPlanProposal(
            id: mixed.id,
            request: RunningPlanRequest(startDate: day(0), targetMeters: 5000),
            occurrences: [
              ScheduledCardioWorkout(
                id: id,
                planId: mixed.id,
                date: day(0),
                workout: workout,
              ),
              ScheduledCardioWorkout(
                id: 'other-$id',
                planId: mixed.id,
                date: day(2),
                workout: CardioWorkout(
                  name: 'Auto',
                  steps: [CardioStep(targetSource: 'effort')],
                ),
              ),
            ],
            baseWeeks: 0,
            warnings: [],
          );
      await repo.save(mixed, running: proposal('fixed', run('Do not replace')));
      await repo.save(mixed, running: proposal('replacement', run('Wrong')));
      final rows = await cardio.occurrences();
      expect(rows.map((o) => o.id), ['fixed', 'other-replacement']);
    },
  );
  test(
    'standalone replan honors the latest plan budget and shorter weekdays',
    () async {
      await seedProfiles(db);
      await cardio.saveProfile(
        confirmedRunner({
          'planning': {
            ...confirmedPlanning.toJson(),
            'minutesPerSession': 60,
            'dayMinutes': {'3': 15, '5': 90},
          },
        }),
      );
      final mixed = original.copyWith(
        runningDays: [1, 3, 5],
        strengthSettings: {'runMinutes': 20, 'dailyLimit': 45},
      );
      final preview = await RunningReplan(
        cardio,
      ).preview(mixed, (s) => s, now: day(0));
      expect(preview.profile.planning.minutesPerSession, 20);
      expect(preview.profile.planning.dayMinutes, {1: 20, 3: 15, 5: 20});
      expect(preview.after, isNotEmpty);
      for (final next in preview.after) {
        expect(
          next.workout.estimatedSeconds,
          lessThanOrEqualTo((next.date.weekday == 3 ? 15 : 20) * 60),
        );
      }
      expect((await cardio.profile()).planning.minutesPerSession, 60);
    },
  );

  test(
    'a copied strength session keeps its completion link after a series move',
    () async {
      await repo.replaceStrengthOccurrence(
        original,
        (await week(0)).single,
        'custom',
      );
      final keep = await repo.carryOverOptions(original);
      final destination = TrainingProgram(
        name: 'New',
        start: day(0),
        slots: [slot('dest', 'after')],
      );
      await repo.save(destination, carryOver: keep);
      final created = (await repo.plans()).singleWhere(
        (p) => p.id == destination.id,
      );
      final copy = (await repo.entries(created, day(0), day(7))).single;
      await repo.moveStrength(created, copy, day(1), future: true);
      final saved = (await repo.plans()).singleWhere(
        (p) => p.id == destination.id,
      );
      final moved = (await repo.entries(saved, day(0), day(7))).single;
      expect(moved.date, day(1));
      expect(moved.workoutId, 'custom');
      expect((saved.strengthSettings['carryOverOrigins'] as Map).keys, [
        moved.id,
      ]);
    },
  );

  test('a stale undo will not return a run beyond a shortened plan', () async {
    await repo.addCardioOccurrence(original, day(10), run('Fixed'));
    final before = (await cardio.occurrences()).single;
    final receipt = await cardio.move(before, day(2));
    await repo.save(original.copyWith(endDate: day(6)));
    await expectLater(cardio.undoMove(receipt), throwsStateError);
    expect((await cardio.occurrences()).single.date, day(2));
  });

  test(
    'a regenerated series with a new ID starts at the selected cutoff',
    () async {
      await repo.save(
        original.copyWith(slots: [slot('new', 'after')]),
        effectiveFrom: day(7),
      );
      expect((await week(0)).map((e) => e.workoutId), ['before']);
      expect((await week(1)).map((e) => e.workoutId), ['after']);
    },
  );

  test(
    'a new strength series respects a moved appointment in that same week',
    () async {
      final e = (await week(1)).single;
      await repo.moveStrength(original, e, day(9), future: false);
      await repo.save(
        original.copyWith(slots: [slot('new', 'after')]),
        effectiveFrom: day(7),
      );
      expect((await week(1)).map((e) => e.date), [day(9)]);
      expect((await week(1)).single.workoutId, 'before');
      expect((await week(2)).single.workoutId, 'after');
    },
  );

  test(
    'a recurring edit preserves the first replacement and shifts later replacements',
    () async {
      for (final i in [0, 1]) {
        await repo.replaceStrengthOccurrence(
          original,
          (await week(i)).single,
          'custom',
        );
      }
      await repo.moveStrength(
        original,
        (await week(0)).single,
        day(1),
        future: true,
      );
      final after = await repo.entries(await reload(), day(0), day(21));
      expect(after.map((e) => e.date), [day(1), day(8), day(15)]);
      expect(after.map((e) => e.workoutId), ['custom', 'custom', 'before']);
    },
  );

  test(
    'a strength drag cannot change a date before a revised cutoff',
    () async {
      final e = (await week(0)).single;
      await expectLater(
        repo.save(
          original,
          effectiveFrom: day(7),
          strengthMoves: {e.id: dateKey(day(2))},
        ),
        throwsStateError,
      );
      expect((await week(0)).single.date, day(0));
    },
  );

  test(
    'an unresolved old run detail cannot overwrite a more recent edit or move it',
    () async {
      await repo.addCardioOccurrence(original, day(1), run('First'));
      final old = (await cardio.occurrences()).single;
      await cardio.editOccurrence(old, run('Latest'));
      await expectLater(
        cardio.editOccurrence(old, run('Stale')),
        throwsStateError,
      );
      await expectLater(cardio.move(old, day(2)), throwsStateError);
      expect((await cardio.occurrences()).single.workout.name, 'Latest');
    },
  );

  test(
    'a one-off run has no series, despite sharing a regular weekday',
    () async {
      await seedProfiles(db);
      final mixed = original.copyWith(runningDays: [1, 3, 5]);
      final proposal = RunningPlanGenerator().generate(
        confirmedRunner(),
        RunningPlanRequest(targetMeters: 5000, startDate: day(7)),
        (s) => s,
      );
      await repo.save(mixed, running: proposal);
      await repo.addCardioOccurrence(mixed, day(0), run('Manual'));
      final before = await cardio.occurrences();
      await expectLater(
        cardio.move(before.first, day(1), future: true),
        throwsStateError,
      );
      await expectLater(
        cardio.move(before[1], day(9), future: true),
        throwsStateError,
      );
      expect(
        (await cardio.occurrences()).map((e) => e.date),
        before.map((e) => e.date),
      );
      expect((await reload()).runningDays, [1, 3, 5]);
    },
  );
}
