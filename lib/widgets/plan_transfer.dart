import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import 'package:sqflite/sqflite.dart' show DatabaseExecutor;

import '../l10n/cardio_l10n.dart';
import '../l10n/plan_l10n.dart';
import '../l10n/planning_l10n.dart';
import '../models/cardio.dart';
import '../models/run_transfer.dart';
import '../models/training_program.dart';
import '../providers/cardio_provider.dart';
import '../providers/training_program_provider.dart';
import '../providers/workout_provider.dart';
import '../repositories/training_program_repository.dart';
import '../services/cardio_training.dart';
import '../services/plan_calendar_conflicts.dart';
import 'plan_controls.dart';

typedef _Choice<T> = ({String id, DateTime date, String change, T entry});

Future<bool> applyRunChange(
  BuildContext context,
  ScheduledCardioWorkout original,
  CardioWorkout changed,
) async {
  final edit = RunTransfer(original.workout, changed);
  if (edit.targetsOnly && edit.changedSteps.isEmpty) return false;
  final provider = context.read<CardioProvider>();
  final repository = provider.repository;
  final units = provider.profile.units;
  _Choice<ScheduledCardioWorkout> choice(RunChange run) {
    final edit = RunTransfer(run.original.workout, run.changed);
    final visible = CardioTraining.effectiveWorkout(
      edit.before,
      provider.profile,
    );
    String stepTitle(CardioStep s) {
      final duration =
          s.goal == StepGoal.time
              ? CardioUnits.clock(s.amount)
              : CardioUnits.distance(s.amount, units);
      return s.repeat > 1 ? '${s.repeat} × $duration' : duration;
    }

    String workoutTitle(CardioWorkout workout) =>
        '${workout.name} · ${workout.steps.map(stepTitle).join(' + ')}';
    String target(CardioStep s) =>
        CardioTraining.targetDescription(s, units, context.cardio);
    return (
      id: run.original.id,
      date: run.original.date,
      entry: run.original,
      change:
          edit.targetsOnly
              ? [
                for (final i in edit.changedSteps)
                  '${stepTitle(edit.before.steps[i])} · ${target(visible.steps[i])} → ${target(edit.after.steps[i])}',
              ].join('\n')
              : '${workoutTitle(edit.before)} → ${workoutTitle(edit.after)}',
    );
  }

  return _apply<ScheduledCardioWorkout>(
    context,
    original: choice((original: original, changed: changed)),
    load: () async {
      final matches = await repository.matchingRuns(original, changed);
      if (!context.mounted) return [];
      return matches.map(choice).toList();
    },
    save:
        (selected) =>
            repository.editOccurrence(original, changed, also: selected),
  );
}

Future<bool> applyStrengthChange(
  BuildContext context,
  TrainingProgram plan,
  ProgramEntry original,
  String workoutId, {
  String? changeLabel,
  int? editedSeconds,
  Future<String> Function(DatabaseExecutor txn)? createReplacement,
}) async {
  if (workoutId == original.workoutId && createReplacement == null) {
    return false;
  }
  final repository = context.read<TrainingProgramProvider>().repository;
  final replacement =
      context
          .read<WorkoutProvider?>()
          ?.workouts
          .where((w) => w.canonicalId == workoutId)
          .firstOrNull
          ?.name;
  final next = replacement ?? context.plan('replace');
  String? revision;
  final warnings = <String, String>{};
  _Choice<ProgramEntry> choice(ProgramEntry entry) => (
    id: entry.id,
    date: entry.date,
    entry: entry,
    change:
        changeLabel ??
        '${planLabel(context, entry.name)} → ${planLabel(context, next)}',
  );
  return _apply<ProgramEntry>(
    context,
    original: choice(original),
    weeks: TrainingProgramRepository.transferWeeks,
    confirmSingle: createReplacement != null,
    warning: (entry) => warnings[entry.id],
    load: () async {
      if (editedSeconds != null) revision = await repository.revision(plan.id);
      final matches = await repository.matchingStrengthOccurrences(original);
      if (editedSeconds != null) {
        warnings.clear();
        final current = (await repository.plans()).firstWhere(
          (p) => p.id == plan.id,
        );
        final last = matches.fold(
          original.date,
          (date, e) => e.date.isAfter(date) ? e.date : date,
        );
        final entries = await repository.entries(
          current,
          original.date,
          DateTime(last.year, last.month, last.day + 1),
        );
        if (!context.mounted) return [];
        for (final entry in [original, ...matches]) {
          final day = PlanCalendarConflicts.editedDay(
            current,
            entries,
            entry,
            editedSeconds,
          );
          if (day == null || (!day.heavyLegs && day.minutes <= day.limit)) {
            continue;
          }
          warnings[entry.id] = [
            '${day.durationLabel} / ${day.limit} min',
            context.planning(day.warningKey),
            if (day.fitsAtSomeLocations) day.shortestLocations.join(', '),
          ].join(' · ');
        }
      }
      if (!context.mounted) return [];
      return matches.map(choice).toList();
    },
    save:
        (selected) => repository.replaceStrengthOccurrence(
          plan,
          original,
          workoutId,
          also: selected,
          createReplacement:
              createReplacement == null
                  ? null
                  : (txn) async {
                    if (revision != null) {
                      await TrainingProgramRepository.requireCurrentCalendar(
                        txn,
                        plan.id,
                        revision!,
                      );
                    }
                    return createReplacement(txn);
                  },
        ),
  );
}

Future<bool> _apply<T>(
  BuildContext context, {
  required _Choice<T> original,
  required Future<List<_Choice<T>>> Function() load,
  required Future<void> Function(List<T>) save,
  int? weeks,
  bool confirmSingle = false,
  String? Function(T)? warning,
}) async {
  // Keep a choice on refresh only if the same date and change are still offered.
  (String, DateTime, String) key(_Choice<T> o) => (o.id, o.date, o.change);
  final selected = <(String, DateTime, String)>{};
  var refresh = false;
  while (context.mounted) {
    final options = await load();
    if (!context.mounted) return false;
    if (options.isNotEmpty || refresh || confirmSingle) {
      selected.retainAll(options.map(key));
      var closed = false;
      final confirmed = await showModalBottomSheet<bool>(
        context: context,
        showDragHandle: true,
        isScrollControlled: true,
        useSafeArea: true,
        builder:
            (_) => StatefulBuilder(
              builder: (context, setState) {
                final locale = Localizations.localeOf(context);
                final de = locale.languageCode == 'de';
                final date = DateFormat.yMMMEd(locale.toString()).format;
                final count = selected.length + 1;
                void close(bool approved) {
                  if (closed) return;
                  closed = true;
                  Navigator.pop(context, approved);
                }

                Widget subtitle(_Choice<T> choice) {
                  final message = warning?.call(choice.entry);
                  if (message == null) return Text(choice.change);
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(choice.change),
                      const SizedBox(height: 6),
                      Text(
                        message,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ],
                  );
                }

                return SafeArea(
                  minimum: const EdgeInsets.fromLTRB(20, 0, 20, 16),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Flexible(
                        child: SingleChildScrollView(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                de ? 'Änderung übernehmen' : 'Apply change',
                                style: Theme.of(context).textTheme.titleLarge,
                              ),
                              if (refresh)
                                Text(
                                  de
                                      ? 'Der Plan hat sich geändert. Prüfe die aktualisierte Auswahl.'
                                      : 'Your plan changed. Review the updated selection.',
                                  style: TextStyle(
                                    color: Theme.of(context).colorScheme.error,
                                  ),
                                ),
                              ListTile(
                                contentPadding: EdgeInsets.zero,
                                title: Text(date(original.date)),
                                subtitle: subtitle(original),
                              ),
                              if (options.isNotEmpty) ...[
                                const Divider(),
                                Text(
                                  weeks == null
                                      ? (de
                                          ? 'Auch auf diese Läufe anwenden'
                                          : 'Also apply to these runs')
                                      : (de
                                          ? 'Weitere Termine der nächsten $weeks Wochen'
                                          : 'Other sessions in the next $weeks weeks'),
                                  style:
                                      Theme.of(context).textTheme.titleMedium,
                                ),
                                for (final option in options)
                                  CheckboxListTile(
                                    contentPadding: EdgeInsets.zero,
                                    value: selected.contains(key(option)),
                                    onChanged:
                                        (v) => setState(() {
                                          if (v == true) {
                                            selected.add(key(option));
                                          } else {
                                            selected.remove(key(option));
                                          }
                                        }),
                                    title: Text(date(option.date)),
                                    subtitle: subtitle(option),
                                  ),
                              ],
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                      FilledButton(
                        onPressed: () => close(true),
                        child: Text(
                          count == 1
                              ? context.plan('onlyThis')
                              : (de
                                  ? '$count Termine ändern'
                                  : 'Change $count sessions'),
                        ),
                      ),
                      TextButton(
                        onPressed: () => close(false),
                        child: Text(context.plan('cancel')),
                      ),
                    ],
                  ),
                );
              },
            ),
      );
      if (confirmed != true || !context.mounted) return false;
    }
    try {
      await save([
        for (final option in options)
          if (selected.contains(key(option))) option.entry,
      ]);
      return true;
    } on StateError catch (error) {
      if (error.message != 'stale_proposal' || selected.isEmpty) rethrow;
      refresh = true;
    }
  }
  return false;
}
