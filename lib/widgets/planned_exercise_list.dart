import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../l10n/l10n.dart';
import '../models/workout_planning.dart';
import '../providers/exercise_provider.dart';
import '../repositories/planned_exercise_swap.dart';
import '../services/catalog_repository.dart';
import '../utils/exercise_localization.dart';
import '../utils/workout_group_localization.dart';
import 'workout_exercise_picker.dart';

/// Planned sessions intentionally have no drag/drop, global prescription
/// editor or "add exercise" affordances that would change the shared template.
class PlannedExerciseList extends StatelessWidget {
  const PlannedExerciseList({super.key, required this.setup, this.onSwap});

  final WorkoutSetup setup;
  final ValueChanged<WorkoutSetupSlot>? onSwap;

  @override
  Widget build(BuildContext context) {
    final exercises = {
      for (final e in context.watch<ExerciseProvider>().exercises) e.id: e,
    };
    final de = Localizations.localeOf(context).languageCode == 'de';
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final group in setup.groups)
          if (group.selectedVariant.slots.isNotEmpty)
            Card(
              margin: const EdgeInsets.only(bottom: 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
                    child: Text(
                      workoutGroupLabel(context, group.kind, group.name),
                      style: theme.textTheme.titleMedium,
                    ),
                  ),
                  for (final slot in group.selectedVariant.slots)
                    Builder(
                      builder: (context) {
                        final exercise = exercises[slot.localExerciseId];
                        final name =
                            exercise == null
                                ? context.l10n.exerciseLabel
                                : displayExerciseName(context, exercise);
                        final subtitle = [
                          if (slot.prescription case final p?)
                            '${p.label} · ${p.restSeconds} s',
                          if (slot.isOptional) context.l10n.optionalExercise,
                        ].join(' · ');
                        return ListTile(
                          title: Text(name),
                          subtitle: subtitle.isEmpty ? null : Text(subtitle),
                          trailing:
                              onSwap == null
                                  ? null
                                  : IconButton(
                                    key: ValueKey('swap:${slot.id}'),
                                    tooltip:
                                        de
                                            ? '$name austauschen'
                                            : 'Replace $name',
                                    icon: const Icon(Icons.swap_horiz_rounded),
                                    onPressed: () => onSwap!(slot),
                                  ),
                        );
                      },
                    ),
                ],
              ),
            ),
      ],
    );
  }
}

Future<({PlannedExerciseSwap swap, String label})?> pickPlannedExercise(
  BuildContext context,
  WorkoutSetup setup,
  WorkoutSetupSlot slot,
) async {
  final provider = context.read<ExerciseProvider>();
  final catalog = CatalogRepository.instance;
  final language = Localizations.localeOf(context).languageCode;
  final old =
      provider.exercises.where((e) => e.id == slot.localExerciseId).firstOrNull;
  final previous =
      old == null
          ? context.l10n.exerciseLabel
          : displayExerciseName(context, old);
  final group = setup.groups.firstWhere(
    (g) => g.selectedVariant.slots.contains(slot),
  );
  final result = await showModalBottomSheet<ExercisePickerResult>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder:
        (_) => WorkoutExercisePicker(
          single: true,
          initialGoal: switch (group.kind) {
            WorkoutGroupKind.warmup || WorkoutGroupKind.cooldown => 'mobility',
            _ => 'strength',
          },
          preferredFamily:
              slot.movementFamilyId ??
              catalog.byId(old?.catalogId)?.movementFamilyId,
          availableEquipment: setup.profile?.equipmentCodes,
          excludedIds: {
            for (final g in setup.groups)
              for (final s in g.selectedVariant.slots) s.localExerciseId,
          },
        ),
  );
  if (result == null || !context.mounted) return null;
  final ref = result.references.single;
  final local =
      provider.exercises.where((e) => e.id == ref.exerciseId).firstOrNull;
  final standard = catalog.localized(ref.catalogId, language);
  if (local == null && standard == null) {
    throw StateError('Exercise unavailable');
  }
  final swap = PlannedExerciseSwap(
    setup: setup,
    slot: slot,
    local: local,
    catalog: standard,
  );
  final next =
      local == null
          ? standard!.content.name
          : displayExerciseName(context, local);
  final label = [
    '$previous → $next',
    if (slot.prescription != null)
      swap.keepPrescription
          ? slot.prescription!.label
          : language == 'de'
          ? 'Ohne bisherige Satzvorgabe'
          : 'Previous set target removed',
  ].join(' · ');
  return (swap: swap, label: label);
}
