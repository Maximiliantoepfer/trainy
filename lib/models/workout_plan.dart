import 'workout_planning.dart';

/// A session keeps the original group, variant, slot and exercise IDs even
/// when the template or its ordering changes later.
class WorkoutSessionPlanGroup {
  const WorkoutSessionPlanGroup({
    required this.workoutGroupId,
    required this.name,
    required this.selectedGroupVariantId,
    required this.variants,
    this.kind = WorkoutGroupKind.custom,
  });

  final String workoutGroupId;
  final String name;
  final String selectedGroupVariantId;
  final List<WorkoutSessionPlanGroupVariant> variants;
  final WorkoutGroupKind kind;

  Map<String, Object?> toJson() => {
    'id': workoutGroupId,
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
        workoutGroupId: json['id'] as String,
        name: json['name'] as String,
        kind: WorkoutGroupKind.fromCode(json['kind'] as String?),
        selectedGroupVariantId: json['selectedVariantId'] as String,
        variants: [
          for (final variant in json['variants'] as List)
            WorkoutSessionPlanGroupVariant(
              id: variant['id'] as String,
              name: variant['name'] as String,
              slots: [
                for (final slot in variant['slots'] as List)
                  WorkoutSessionPlanSlot(
                    id: slot['id'] as String,
                    exerciseId: slot['exerciseId'] as String,
                    isOptional: slot['optional'] as bool,
                    prescription:
                        slot['prescription'] == null
                            ? null
                            : StrengthPrescription.fromJson(
                              Map<String, dynamic>.from(
                                slot['prescription'] as Map,
                              ),
                            ),
                    alternativeExerciseIds: List<String>.from(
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

  final String id;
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

  final String id;
  final String exerciseId;
  final bool isOptional;
  final List<String> alternativeExerciseIds;
  final StrengthPrescription? prescription;
}
