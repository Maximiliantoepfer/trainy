import 'package:sqflite/sqflite.dart';

import '../models/catalog_exercise.dart';
import '../models/exercise.dart';
import '../models/strength_plan.dart';
import '../models/workout_planning.dart';
import '../services/catalog_repository.dart';
import '../services/strength_planning.dart';
import '../utils/uuid_v4.dart';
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

  bool get keepPrescription => _change.prescription == slot.prescription;

  PlannedSlot get _change => PlannedSlot.picked(
    local: local,
    catalog: catalog,
    replacing: PlannedSlot.original(slot),
  );

  Future<String> createReplacement(DatabaseExecutor txn) {
    final draft = PlannedSessionDraft(setup);
    final group = draft.groups.values.firstWhere(
      (slots) => slots.any((s) => s.original == slot),
      orElse: () => throw StateError('stale_setup'),
    );
    group[group.indexWhere((s) => s.original == slot)] = _change;
    return draft.createReplacement(txn);
  }
}

/// A selection remains an in-memory reference until the whole change is approved.
class PlannedSlot {
  PlannedSlot.original(WorkoutSetupSlot slot)
    : original = slot,
      prescription = slot.prescription,
      local = null,
      catalog = null;

  PlannedSlot.picked({this.local, this.catalog, PlannedSlot? replacing})
    : assert((local == null) != (catalog == null)),
      original = replacing?.original {
    final target = replacing?.prescription;
    if (replacing == null) {
      prescription = defaultTarget;
    } else if (target != null &&
        (target.durationSeconds == null ? reps : duration)) {
      prescription = target;
    }
  }

  final WorkoutSetupSlot? original;
  final Exercise? local;
  final LocalizedCatalogExercise? catalog;
  StrengthPrescription? prescription;
  int? get localId =>
      catalog == null ? local?.id ?? original?.localExerciseId : null;
  bool get reps =>
      local?.trackReps ?? catalog?.definition.tracking.reps ?? false;
  bool get duration =>
      local?.trackDuration ?? catalog?.definition.tracking.duration ?? false;
  StrengthPrescription? get defaultTarget =>
      reps
          ? const StrengthPrescription(sets: 3)
          : duration
          ? const StrengthPrescription(
            sets: 1,
            durationSeconds: 30,
            restSeconds: 0,
          )
          : null;
  bool get changed => local != null || catalog != null;
}

class PlannedSessionDraft {
  PlannedSessionDraft(this.setup)
    : groups = {
        for (final g in setup.groups)
          g: g.selectedVariant.slots.map(PlannedSlot.original).toList(),
      };
  final WorkoutSetup setup;
  final Map<WorkoutSetupGroup, List<PlannedSlot>> groups;

  Iterable<PlannedSlot> get slots => groups.values.expand((items) => items);

  bool get hasWork {
    final work = groups.entries.where(
      (group) =>
          group.key.kind == WorkoutGroupKind.core ||
          group.key.kind == WorkoutGroupKind.custom,
    );
    // Older split sessions may contain only one routine.
    return work.isEmpty
        ? slots.isNotEmpty
        : work.any((g) => g.value.isNotEmpty);
  }

  int estimateSeconds(Map<int, Exercise> exercises) {
    final work = <StrengthExerciseDraft>[],
        routines = <StrengthExerciseDraft>[];
    for (final group in groups.entries) {
      final routine =
          group.key.kind == WorkoutGroupKind.warmup ||
          group.key.kind == WorkoutGroupKind.cooldown;
      for (final slot in group.value) {
        final local = exercises[slot.localId];
        final id = slot.catalog?.definition.id ?? local?.catalogId ?? '';
        (routine ? routines : work).add(
          StrengthExerciseDraft(
            catalogId: id,
            unilateral: StrengthPlanning.candidates.any(
              (c) => c.id == id && c.unilateral,
            ),
            prescription:
                slot.prescription ??
                (routine
                    ? const StrengthPrescription(sets: 1, durationSeconds: 30)
                    : const StrengthPrescription(sets: 3)),
          ),
        );
      }
    }
    return StrengthVariantDraft(
      profileId: setup.profile?.id ?? '',
      name: setup.name,
      exercises: work,
      warmup: routines,
    ).estimatedSeconds;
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
    final selected = await txn.rawQuery(
      '''
      SELECT x.workout_group_id, x.group_variant_id, g.sort_order, g.group_kind
      FROM workout_variant_group_selections_v2 x
      JOIN workout_groups_v2 g ON g.id=x.workout_group_id
      WHERE x.workout_variant_id=? AND g.workout_id=?
    ''',
      [setup.id, setup.workoutId],
    );
    if (slots.length != expected.length ||
        selected.length != setup.groups.length ||
        !setup.groups.every(
          (g) => selected.any(
            (r) =>
                r['workout_group_id'] == g.id &&
                r['group_variant_id'] == g.selectedVariantId &&
                r['sort_order'] == g.sortOrder &&
                r['group_kind'] == g.kind.code,
          ),
        )) {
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

    if (!hasWork) throw StateError('empty_session');
    final edits = <String, List<WorkoutSetupSlot>>{};
    final used =
        this.slots
            .where((s) => !s.changed)
            .map((s) => s.original!.exerciseId)
            .toSet();
    for (final group in groups.entries) {
      final items = edits[group.key.id] = [];
      for (final slot in group.value) {
        final source = slot.original;
        if (source != null && expected[source.id]?.$1 != group.key) {
          throw StateError('stale_setup');
        }
        final localId = slot.localId ?? await _catalogId(txn, slot.catalog!);
        final id =
            slot.changed ? await _exerciseId(txn, localId) : source!.exerciseId;
        if (slot.changed && !used.add(id)) {
          throw StateError('duplicate_exercise');
        }
        items.add(
          WorkoutSetupSlot(
            id: source?.id ?? UuidV4.generate(),
            exerciseId: id,
            localExerciseId: localId,
            isOptional: source?.isOptional ?? false,
            sortOrder: items.length,
            prescription: slot.prescription,
            movementFamilyId:
                slot.changed
                    ? slot.catalog?.definition.movementFamilyId ??
                        CatalogRepository.instance
                            .byId(slot.local?.catalogId)
                            ?.movementFamilyId
                    : source?.movementFamilyId,
          ),
        );
      }
    }
    return TrainingProgramRepository.cloneStrengthPart(
      txn,
      setup.workoutId,
      current.single,
      expected.keys.toSet(),
      null,
      editedGroups: edits,
    );
  }

  Future<String> _exerciseId(DatabaseExecutor txn, int localId) async {
    final exerciseId = await WorkoutPlanningRepository.ensureCanonicalExercise(
      txn,
      localId,
      DateTime.now().toUtc().millisecondsSinceEpoch,
    );
    if (exerciseId == null ||
        (await txn.rawQuery(
          '''
          SELECT 1 FROM exercise_items i JOIN exercises e ON i.legacy_local_id=e.id
          WHERE i.id=? AND i.is_archived=0 AND e.id=? AND e.isArchived=0
        ''',
          [exerciseId, localId],
        )).isEmpty) {
      throw StateError('Exercise unavailable');
    }
    return exerciseId;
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
