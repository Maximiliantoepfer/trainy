import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../models/cardio.dart';
import '../providers/cardio_provider.dart';
import '../services/cardio_training.dart';
import '../l10n/cardio_l10n.dart';
import '../l10n/plan_l10n.dart';
import '../l10n/strength_l10n.dart';
import '../l10n/running_editor_l10n.dart';
import '../widgets/workout_search.dart';
import 'cardio_editor_screen.dart';

/// Returns a detached running workout. Picking never edits a saved template.
class RunningWorkoutPicker extends StatefulWidget {
  const RunningWorkoutPicker({
    super.key,
    this.sport = CardioSport.running,
    this.profile,
    this.replacing = true,
    this.saveLabel,
    this.onSave,
    this.creatingTemplate = false,
  });
  final CardioSport sport;
  final AthleteRunningProfile? profile;
  final bool replacing, creatingTemplate;
  final String? saveLabel;
  final Future<void> Function(CardioWorkout)? onSave;

  @override
  State<RunningWorkoutPicker> createState() => _RunningWorkoutPickerState();
}

class _RunningWorkoutPickerState extends State<RunningWorkoutPicker> {
  final _search = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _pick(BuildContext context, CardioWorkout workout) async {
    final athlete = widget.profile ?? context.read<CardioProvider>().profile;
    final result = await Navigator.push<CardioWorkout>(
      context,
      MaterialPageRoute(
        builder:
            (_) => CardioEditorScreen(
              workout: CardioTraining.effectiveWorkout(workout, athlete),
              units: athlete.units,
              profile: athlete,
              lockSport: true,
              saveLabel: widget.saveLabel,
              onSave: widget.onSave,
            ),
      ),
    );
    if (result != null && context.mounted) Navigator.pop(context, result);
  }

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<CardioProvider>();
    final profile = widget.profile ?? provider.profile;
    final sport = widget.sport;
    final query = workoutQuery(_search.text);
    final own = provider.workouts.where(
      (w) =>
          !widget.creatingTemplate &&
          w.sport == sport &&
          matchesRunningWorkout(context, w, query),
    );
    String title(String code) => context.cardio(
      !widget.creatingTemplate && code == 'easy5k' ? 'easySession' : code,
    );
    final recommended =
        profile.returningAfterBreak || profile.continuousMinutes < 30
            ? {'runWalk', 'easy5k'}
            : {'easy5k', 'progression', 'fartlek', 'longRun'};
    final codes = [
      if (sport == CardioSport.running)
        for (final code in CardioTraining.templateCodes)
          if (query.isEmpty || workoutQuery(title(code)).contains(query)) code,
    ]..sort((a, b) {
      final order =
          (recommended.contains(b) ? 1 : 0) - (recommended.contains(a) ? 1 : 0);
      return order != 0
          ? order
          : CardioTraining.templateCodes
              .indexOf(a)
              .compareTo(CardioTraining.templateCodes.indexOf(b));
    });
    return Scaffold(
      appBar: AppBar(
        title: Text(
          widget.creatingTemplate
              ? context.plan('templates')
              : widget.replacing
              ? context.strength('replaceWorkout')
              : context.runEdit('add'),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          WorkoutSearch(controller: _search, onChanged: () => setState(() {})),
          if (query.isNotEmpty && codes.isEmpty && own.isEmpty)
            NoWorkoutMatches(onReset: () => setState(_search.clear)),
          if (query.isEmpty)
            ListTile(
              leading: const Icon(Icons.add_rounded),
              title: Text(
                sport == CardioSport.running
                    ? context.runEdit('new')
                    : context.strength('individualRoutine'),
              ),
              onTap:
                  () => _pick(
                    context,
                    CardioWorkout(
                      name: context.cardio(sport.name),
                      sport: sport,
                      steps: const [],
                    ),
                  ),
            ),
          if (own.isNotEmpty) ...[
            Text(
              context.plan('ownWorkouts'),
              style: Theme.of(context).textTheme.titleLarge,
            ),
            for (final w in own)
              ListTile(
                title: Text(w.name),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => _pick(context, w),
              ),
          ],
          if (codes.isNotEmpty) ...[
            const SizedBox(height: 16),
            Text(
              context.cardio('templates'),
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 12),
          ],
          for (final code in codes)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Card(
                child: ListTile(
                  leading: const Icon(Icons.directions_run),
                  title: Text(title(code)),
                  subtitle:
                      recommended.contains(code) && !widget.creatingTemplate
                          ? Text(context.strength('suggested'))
                          : null,
                  trailing: const Icon(Icons.chevron_right),
                  onTap:
                      () => _pick(
                        context,
                        widget.creatingTemplate
                            ? CardioTraining.template(
                              code,
                              profile,
                              context.cardio,
                            )
                            : CardioTraining.replacementTemplate(
                              code,
                              profile,
                              context.cardio,
                            ),
                      ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
