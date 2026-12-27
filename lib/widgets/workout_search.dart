import 'package:flutter/material.dart';
import '../services/catalog_repository.dart';
import '../l10n/planning_l10n.dart';
import '../l10n/l10n.dart';
import '../l10n/cardio_l10n.dart';
import '../models/cardio.dart';

bool matchesRunningWorkout(
  BuildContext context,
  CardioWorkout workout,
  String query,
) {
  bool matches(String value) => workoutQuery(value).contains(query);
  return query.isEmpty ||
      matches(workout.name) ||
      matches(context.cardio(workout.sport.name)) ||
      matches(workout.routeName ?? '') ||
      workout.steps.any(
        (step) =>
            matches(step.name) || matches(context.cardio(step.intensity.name)),
      );
}

String workoutQuery(String value) {
  final normalized = CatalogRepository.normalizeSearchText(value);
  return normalized.isEmpty ? value.trim().toLowerCase() : normalized;
}

class WorkoutSearch extends StatelessWidget {
  const WorkoutSearch({
    super.key,
    required this.controller,
    required this.onChanged,
  });
  final TextEditingController controller;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) => TextField(
    controller: controller,
    textInputAction: TextInputAction.search,
    onChanged: (_) => onChanged(),
    decoration: InputDecoration(
      hintText:
          MediaQuery.textScalerOf(context).scale(16) > 21
              ? context.l10n.search
              : context.planning('searchWorkouts'),
      prefixIcon: const Icon(Icons.search_rounded),
      suffixIcon:
          controller.text.isEmpty
              ? null
              : IconButton(
                tooltip: context.planning('clearSearch'),
                icon: const Icon(Icons.close_rounded),
                onPressed: () {
                  controller.clear();
                  onChanged();
                },
              ),
    ),
  );
}

class NoWorkoutMatches extends StatelessWidget {
  const NoWorkoutMatches({super.key, required this.onReset});
  final VoidCallback onReset;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 24),
    child: Column(
      children: [
        Text(context.planning('noResults')),
        TextButton(
          onPressed: onReset,
          child: Text(context.planning('resetSearch')),
        ),
      ],
    ),
  );
}
