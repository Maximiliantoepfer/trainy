import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:trainy/models/cardio.dart';
import 'package:trainy/models/training_program.dart';
import 'package:trainy/models/workout_planning.dart';
import 'package:trainy/repositories/cardio_repository.dart';
import 'package:trainy/repositories/training_program_repository.dart';
import 'package:trainy/repositories/workout_planning_repository.dart';
import 'package:trainy/services/app_database.dart';
import 'package:trainy/services/database_schema_v2.dart';
import 'package:trainy/services/local_backup_service.dart';

// Commit 7621209 shipped these same prescription rows without duration_seconds.
Uint8List _v10Archive(Map<String, dynamic> data) {
  const revision = '2026-10-20.10';
  data['schemaVersion'] = 10;
  data['schemaRevision'] = revision;
  for (final row in data['tables']['workout_slot_prescriptions']) {
    (row as Map).remove('duration_seconds');
  }
  final bytes = utf8.encode(jsonEncode(data));
  final manifest = utf8.encode(
    jsonEncode({
      'format': 'trainy-backup',
      'formatVersion': 2,
      'dataEpoch': 2,
      'schemaVersion': 10,
      'schemaRevision': revision,
      'images': {},
      'includesImages': false,
      'database': {
        'path': 'database.json',
        'size': bytes.length,
        'sha256': sha256.convert(bytes).toString(),
      },
    }),
  );
  return ZipEncoder().encodeBytes(
    Archive()
      ..addFile(ArchiveFile('manifest.json', manifest.length, manifest))
      ..addFile(ArchiveFile('database.json', bytes.length, bytes)),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'schema 10 backup, restart, current backup and cold start preserve one fixed appointment',
    () async {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      final directory = await Directory.systemTemp.createTemp(
        'trainy-v8-restart-',
      );
      await databaseFactory.setDatabasesPath(directory.path);
      final backup = LocalBackupService(
        documentsDirectory: () async => directory,
      );
      final programs = TrainingProgramRepository();
      final workouts = WorkoutPlanningRepository();
      final monday = DateTime(2030, 1, 7);
      final tuesday = DateTime(2030, 1, 8);
      final end = DateTime(2030, 1, 14);
      try {
        await programs.initialize();
        final db = await AppDatabase.instance.database;
        await db.insert('training_profiles_v2', {
          'id': 'gym',
          'name': 'Gym',
          'created_at_utc': 1,
          'updated_at_utc': 1,
        });
        await db.insert('exercises', {
          'id': 1,
          'name': 'Lift',
          'description': '',
          'trackedFields': '{}',
          'defaultValues': '{}',
          'lastValues': '{}',
          'units': '{}',
          'origin': 'custom',
        });
        final workout = await workouts.createWorkout(
          const WorkoutEditorDraft(
            name: 'Plan A',
            primaryGoal: WorkoutPrimaryGoal.strength,
            setupName: 'Gym',
            profileId: 'gym',
            exerciseIds: [1],
            prescriptions: {1: StrengthPrescription(sets: 3, restSeconds: 100)},
          ),
        );
        final source = TrainingProgram(
          name: 'Old',
          start: monday,
          slots: [
            ProgramSlot(
              weekday: 1,
              label: 'upper',
              workoutId: workout.canonicalId,
            ),
          ],
        );
        await programs.save(source);
        final entry = (await programs.entries(source, monday, end)).single;
        await programs.moveStrength(source, entry, tuesday, future: false);
        await programs.addCardioOccurrence(
          source,
          tuesday,
          CardioWorkout(name: 'Run', steps: [CardioStep()]),
        );
        await programs.saveDraft('plan:new', {
          'step': 2,
          'program': source.toJson(),
        });
        final archive = _v10Archive(await backup.exportAll());
        await programs.clearDraft('plan:new');
        await backup.restoreZip(archive);
        await programs.initialize();
        expect(await programs.activeId(), source.id);
        expect((await programs.draft('plan:new'))!['step'], 2);
        final setup =
            (await workouts.setupsForWorkout(workout.canonicalId)).single;
        final slot = setup.groups.expand((g) => g.selectedVariant.slots).single;
        expect(slot.prescription!.sets, 3);
        expect(slot.prescription!.restSeconds, 100);
        expect(slot.prescription!.durationSeconds, isNull);
        expect(LocalBackupService.isCompatibleSchema(10, 'unknown'), isFalse);
        final choices = await programs.carryOverOptions(source);
        expect(choices, hasLength(2));
        final next = TrainingProgram(
          name: 'Restart',
          start: monday,
          runningDays: [2],
        );
        final base = await programs.revision(next.id);
        Future<void> apply() => programs.save(
          next,
          expectedRevision: base,
          manualRunning: true,
          carryOver: choices.where((e) => e.cardio != null).toList(),
        );
        await apply();
        final file = await backup.exportZipFile(includeImages: false);
        await programs.activate(source.id);
        await backup.restoreZipFile(file);
        await AppDatabase.instance.close();
        await programs.initialize();
        await apply();
        expect(await programs.activeId(), next.id);
        final copied = (await programs.entries(next, monday, end)).single;
        expect(copied.date, tuesday);
        expect(copied.cardio!.locked, isTrue);
        expect((await CardioRepository().occurrences()), hasLength(2));
        expect(await programs.entries(source, monday, end), hasLength(2));
        expect(
          await (await AppDatabase.instance.database).getVersion(),
          DatabaseSchemaV2.schemaVersion,
        );
        await AppDatabase.instance.assertIntegrity();
      } finally {
        await AppDatabase.instance.close();
        await directory.delete(recursive: true);
      }
    },
  );
}
