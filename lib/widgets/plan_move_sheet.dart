import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../models/training_program.dart';
import '../services/plan_calendar_conflicts.dart';
import '../l10n/planning_l10n.dart';
import 'plan_controls.dart';
import 'plan_drag_target.dart';

/// The caller commits a single operation only after a concrete choice.
Future<ProgramEntry?> chooseMoveTarget(
  BuildContext context,
  TrainingProgram program,
  ProgramEntry entry,
  DateTime date,
  List<ProgramEntry> neighbors, {
  Set<String> protectedIds = const {},
}) {
  final others = neighbors.where((e) => e.id != entry.id).toList();
  final occupied =
      others.where((e) => DateUtils.isSameDay(e.date, date)).toList();
  final warning = planPlacementWarning(program, entry, date, others);
  if (occupied.isEmpty && warning == null) return Future.value(entry);
  final format = DateFormat.MMMEd(Localizations.localeOf(context).toString());
  int? minutes(ProgramEntry e) {
    if (e.cardio != null) {
      return (e.cardio!.workout.estimatedSeconds ?? 0) > 0
          ? (e.cardio!.workout.estimatedSeconds! / 60).ceil()
          : null;
    }
    return program.strengthSettings['minutes'] as int?;
  }

  final together = [entry, ...occupied];
  final mix = PlanCalendarConflicts.mixedDay(program, together, date);
  final total =
      mix?.minutes ??
      together.fold<int>(0, (sum, e) => sum + (minutes(e) ?? 0));
  final limit = mix?.limit ?? program.strengthSettings['dailyLimit'] as int?;
  final fits =
      mix?.heavyLegs != true &&
      (limit == null || total <= limit || mix?.fitsAtSomeLocations == true);
  final swapConflicts = {
    for (final other in occupied)
      other.id: PlanCalendarConflicts.first(
        program,
        [
          entry,
          ...occupied,
          ...others.where((e) => DateUtils.isSameDay(e.date, entry.date)),
        ],
        moved: {entry.id: date, other.id: entry.date},
      ),
  };
  return showModalBottomSheet<ProgramEntry>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    useSafeArea: true,
    builder:
        (c) => SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  format.format(date),
                  style: Theme.of(c).textTheme.titleLarge,
                ),
                Text(c.planning(warning ?? 'moveConflict')),
                for (final other in occupied.where(
                  (o) => movablePlanEntry(o) && !protectedIds.contains(o.id),
                ))
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    enabled: swapConflicts[other.id] == null,
                    leading: const Icon(Icons.swap_horiz),
                    title: Text(
                      '${c.planning('swapWith')} ${planLabel(c, other.name)}',
                    ),
                    subtitle: Text(
                      [
                        '${planLabel(c, entry.name)} → ${format.format(date)}',
                        '${planLabel(c, other.name)} → ${format.format(entry.date)}',
                        if (swapConflicts[other.id]
                            case final CalendarConflict conflict)
                          c.planning(conflict.warningKey),
                        if (planPlacementWarning(
                              program,
                              other,
                              entry.date,
                              others,
                              excluded: {entry.id},
                            )
                            case final String key)
                          c.planning(key),
                      ].join('\n'),
                    ),
                    onTap:
                        swapConflicts[other.id] == null
                            ? () => Navigator.pop(c, other)
                            : null,
                  ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  enabled: fits,
                  leading: const Icon(Icons.add),
                  title: Text(c.planning('addAlongside')),
                  subtitle: Text(
                    [
                      for (final e in occupied) planLabel(c, e.name),
                      if (total > 0 && limit != null)
                        '${mix?.durationLabel ?? total} / $limit min',
                      if (mix != null && mix.fitsAtSomeLocations)
                        '${c.planning('mixByLocation')} ${mix.shortestLocations.join(' · ')} · ${mix.minimumMinutes} min',
                      if (mix?.heavyLegs == true) c.planning('mixHeavy'),
                    ].join(' · '),
                  ),
                  onTap: fits ? () => Navigator.pop(c, entry) : null,
                ),
                TextButton(
                  onPressed: () => Navigator.pop(c),
                  child: Text(c.planning('cancel')),
                ),
              ],
            ),
          ),
        ),
  );
}

bool canMoveRunSeries(TrainingProgram program, ProgramEntry entry) =>
    entry.cardio != null &&
    !entry.cardio!.locked &&
    !entry.cardio!.workout.steps.any((step) => step.targetSource == 'manual') &&
    program.strengthSettings['manualRunning'] != true &&
    program.runningDays.contains(entry.date.weekday);

Future<bool> confirmSeriesMove(
  BuildContext context,
  TrainingProgram program,
  ProgramEntry entry,
  DateTime target,
  List<ProgramEntry> rows,
) async {
  final difference = calendarDays(target, entry.date);
  final series =
      rows
          .where(
            (e) =>
                movablePlanEntry(e) &&
                !e.date.isBefore(entry.date) &&
                (entry.cardio != null
                    ? e.cardio != null &&
                        (!e.cardio!.locked || e.id == entry.id) &&
                        e.date.weekday == entry.date.weekday
                    : e.slotId == entry.slotId &&
                        e.splitSourceId == null &&
                        (e.id == entry.id ||
                            e.originalDate == null ||
                            e.originalDate == e.date)),
          )
          .toList()
        ..sort((a, b) => a.date.compareTo(b.date));
  DateTime shifted(ProgramEntry e) =>
      DateTime(e.date.year, e.date.month, e.date.day + difference);
  final ambiguous =
      series.map((e) => dateKey(e.date)).toSet().length != series.length;
  final outside =
      entry.cardio != null &&
          (!canMoveRunSeries(program, entry) ||
              target.weekday != entry.date.weekday &&
                  program.runningDays.contains(target.weekday)) ||
      series.isEmpty ||
      ambiguous ||
      series.any(
        (e) =>
            shifted(e).isBefore(program.start) ||
            (program.endDate?.isBefore(shifted(e)) ?? false),
      );
  final ids = series.map((e) => e.id).toSet();
  final collisions =
      series
          .where(
            (e) => rows.any((o) => !ids.contains(o.id) && o.date == shifted(e)),
          )
          .length;
  final format = DateFormat.yMMMd(Localizations.localeOf(context).toString());
  final affected = series.map(shifted).toSet();
  final conflict =
      collisions == 0
          ? null
          : PlanCalendarConflicts.first(
            program,
            rows
                .where((e) => ids.contains(e.id) || affected.contains(e.date))
                .toList(),
            moved: {for (final e in series) e.id: shifted(e)},
          );
  return await showDialog<bool>(
        context: context,
        builder:
            (c) => AlertDialog(
              title: Text(c.planning('seriesFrom')),
              scrollable: true,
              content: Text(
                outside
                    ? c.planning('noSeries')
                    : [
                      planLabel(c, entry.name),
                      if (entry.cardio == null && program.endDate == null)
                        '${format.format(target)} · ${c.planning('indefinite')}'
                      else
                        '${series.length}× · ${format.format(target)} – ${format.format(shifted(series.last))}',
                      if (collisions > 0)
                        '$collisions× · ${c.planning('moveConflict')}',
                      if (conflict != null) ...[
                        '${format.format(conflict.date)} · ${conflict.durationLabel} / ${conflict.limit} min',
                        c.planning(conflict.warningKey),
                        c.planning('noSeries'),
                      ],
                    ].join('\n'),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(c, false),
                  child: Text(c.planning('cancel')),
                ),
                if (!outside && conflict == null)
                  FilledButton(
                    onPressed: () => Navigator.pop(c, true),
                    child: Text(c.planning('applyChanges')),
                  ),
              ],
            ),
      ) ??
      false;
}
