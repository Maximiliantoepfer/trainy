import 'package:sqflite/sqflite.dart';

import '../models/catalog_exercise.dart';
import '../models/exercise.dart';
import '../models/workout_planning.dart';
import '../services/catalog_repository.dart';
import 'training_program_repository.dart';
import 'workout_planning_repository.dart';

/// Snapshot of exactly what was shown in the picker. Materialization happens
/// inside replaceStrengthOccurrence, after confirmation and date validation.
class PlannedExerciseSwap {
  const PlannedExerciseSwap({
    required this.setup,
    required this.slot,
    this.local,
    this.catalog,
  }) : assert((local == null) != (catalog == null));

  final WorkoutSetup setup;
  final WorkoutSetupSlot slot;
  final Exercise? local;
  final LocalizedCatalogExercise? catalog;

  bool get keepPrescription {
    final target = slot.prescription;
    if (target == null) return true;
    final tracking = catalog?.definition.tracking;
    return target.durationSeconds == null
        ? local?.trackReps ?? tracking!.reps
        : local?.trackDuration ?? tracking!.duration;
  }

  Future<String> createReplacement(DatabaseExecutor txn) async {
    final current = await txn.rawQuery(
      '''
      SELECT v.* FROM workout_variants_v2 v
      JOIN workout_templates w ON w.id=v.workout_id
      WHERE v.id=? AND w.id=? AND w.is_archived=0 AND w.primary_goal_code='strength'
    ''',
      [setup.id, setup.workoutId],
    );
    if (current.isEmpty || current.single['profile_id'] != setup.profile?.id) {
      throw StateError('stale_setup');
    }
    // A library edit does not necessarily change the occurrence ID or the
    // workout ID. Never clone a stale selection or drop a newly added slot.
    final expected = {
      for (final group in setup.groups)
        for (final s in group.selectedVariant.slots) s.id: (group, s),
    };
    final slots = await txn.rawQuery(
      '''
      SELECT s.*, g.id AS group_id, g.sort_order AS group_order,
        p.sets, p.min_reps, p.max_reps, p.rest_seconds, p.duration_seconds
      FROM workout_variant_group_selections_v2 x
      JOIN workout_groups_v2 g ON g.id=x.workout_group_id
      JOIN workout_slots_v2 s ON s.group_variant_id=x.group_variant_id
      LEFT JOIN workout_slot_prescriptions p ON p.slot_id=s.id
      WHERE x.workout_variant_id=? AND g.workout_id=?
    ''',
      [setup.id, setup.workoutId],
    );
    if (slots.length != expected.length || expected[slot.id]?.$2 != slot) {
      throw StateError('stale_setup');
    }
    for (final row in slots) {
      final item = expected[row['id']];
      if (item == null) throw StateError('stale_setup');
      final (group, s) = item;
      final p = s.prescription;
      if (row['exercise_id'] != s.exerciseId ||
          row['group_id'] != group.id ||
          row['group_order'] != group.sortOrder ||
          row['group_variant_id'] != group.selectedVariantId ||
          row['sort_order'] != s.sortOrder ||
          (row['slot_kind'] == 'optional') != s.isOptional ||
          row['sets'] != p?.sets ||
          row['min_reps'] != p?.minReps ||
          row['max_reps'] != p?.maxReps ||
          row['duration_seconds'] != p?.durationSeconds ||
          row['rest_seconds'] != p?.restSeconds) {
        throw StateError('stale_setup');
      }
    }

    final localId = local?.id ?? await _catalogId(txn, catalog!);
    final exerciseId = await WorkoutPlanningRepository.ensureCanonicalExercise(
      txn,
      localId,
      DateTime.now().toUtc().millisecondsSinceEpoch,
    );
    if (exerciseId == null ||
        slots.any((s) => s['exercise_id'] == exerciseId) ||
        (await txn.rawQuery(
          '''
          SELECT 1 FROM exercise_items i JOIN exercises e ON i.legacy_local_id=e.id
          WHERE i.id=? AND i.is_archived=0 AND e.id=? AND e.isArchived=0
        ''',
          [exerciseId, localId],
        )).isEmpty) {
      throw StateError('Exercise unavailable');
    }
    return TrainingProgramRepository.cloneStrengthPart(
      txn,
      setup.workoutId,
      current.single,
      expected.keys.toSet(),
      null,
      replacement: (
        slotId: slot.id,
        exerciseId: exerciseId,
        family:
            catalog?.definition.movementFamilyId ??
            CatalogRepository.instance.byId(local?.catalogId)?.movementFamilyId,
        keepPrescription: keepPrescription,
      ),
    );
  }

  Future<int> _catalogId(
    DatabaseExecutor txn,
    LocalizedCatalogExercise item,
  ) async {
    final definition = item.definition;
    final existing = await txn.query(
      'exercises',
      columns: ['id'],
      where: 'catalogId=?',
      whereArgs: [definition.id],
    );
    if (existing.isNotEmpty) return existing.single['id'] as int;
    return txn.insert('exercises', {
      'name': item.content.name,
      'description': item.content.description,
      'trackedFields': definition.tracking.toTrackedFieldsJson(),
      'defaultValues': '{}',
      'lastValues': '{}',
      'units': '{}',
      'goal': definition.goalCodes.firstOrNull ?? 'strength',
      'catalogId': definition.id,
      'origin': 'catalog',
      'isNameCustom': 0,
    });
  }
}
