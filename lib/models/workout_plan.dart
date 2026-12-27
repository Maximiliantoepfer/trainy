import 'workout_planning.dart';

/// Immutable plan data passed into a running workout. It contains only local
/// IDs and user-entered group names; exercises are resolved from the local
/// database before the session starts.
class WorkoutSessionPlanGroup {
  const WorkoutSessionPlanGroup({
    required this.workoutGroupId,
    required this.name,
    required this.selectedGroupVariantId,
    required this.variants,
    this.kind = WorkoutGroupKind.custom,
    this.sourceId,
  });

  final int workoutGroupId;
  final String name;
  final int selectedGroupVariantId;
  final List<WorkoutSessionPlanGroupVariant> variants;
  final WorkoutGroupKind kind;
  final String? sourceId;

  Map<String, Object?> toJson() => {
    'id': workoutGroupId,
    'sourceId': sourceId,
    'name': name,
    'kind': kind.code,
    'selectedVariantId': selectedGroupVariantId,
    'variants': [
      for (final variant in variants)
        {
          'id': variant.id,
          'name': variant.name,
          'slots': [
            for (final slot in variant.slots)
              {
                'id': slot.id,
                'exerciseId': slot.exerciseId,
                'optional': slot.isOptional,
                'alternatives': slot.alternativeExerciseIds,
                if (slot.prescription != null)
                  'prescription': slot.prescription!.toJson(),
              },
          ],
        },
    ],
  };

  factory WorkoutSessionPlanGroup.fromJson(Map<String, dynamic> json) =>
      WorkoutSessionPlanGroup(
        workoutGroupId: json['id'] as int,
        sourceId: json['sourceId'] as String?,
        name: json['name'] as String,
        kind: WorkoutGroupKind.fromCode(json['kind'] as String?),
        selectedGroupVariantId: json['selectedVariantId'] as int,
        variants: [
          for (final variant in json['variants'] as List)
            WorkoutSessionPlanGroupVariant(
              id: variant['id'] as int,
              name: variant['name'] as String,
              slots: [
                for (final slot in variant['slots'] as List)
                  WorkoutSessionPlanSlot(
                    id: slot['id'] as int,
                    exerciseId: slot['exerciseId'] as int,
                    isOptional: slot['optional'] as bool,
                    prescription:
                        slot['prescription'] == null
                            ? null
                            : StrengthPrescription.fromJson(
                              Map<String, dynamic>.from(
                                slot['prescription'] as Map,
                              ),
                            ),
                    alternativeExerciseIds: List<int>.from(
                      slot['alternatives'] as List? ?? [],
                    ),
                  ),
              ],
            ),
        ],
      );
}

class WorkoutSessionPlanGroupVariant {
  const WorkoutSessionPlanGroupVariant({
    required this.id,
    required this.name,
    required this.slots,
  });

  final int id;
  final String name;
  final List<WorkoutSessionPlanSlot> slots;
}

class WorkoutSessionPlanSlot {
  const WorkoutSessionPlanSlot({
    required this.id,
    required this.exerciseId,
    required this.isOptional,
    this.alternativeExerciseIds = const [],
    this.prescription,
  });

  final int id;
  final int exerciseId;
  final bool isOptional;
  final List<int> alternativeExerciseIds;
  final StrengthPrescription? prescription;
}
