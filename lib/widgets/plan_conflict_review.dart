import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../l10n/planning_l10n.dart';
import '../models/training_program.dart';
import '../services/plan_calendar_conflicts.dart';
import 'plan_controls.dart';
import 'plan_drag_target.dart';

/// Suggest only empty, available dates in the same week. A manual date picker
/// remains available if a different week would be a better fit.
DateTime? _alternative(
  TrainingProgram plan,
  ProgramEntry entry,
  DateTime start,
  List<ProgramEntry> neighbors,
) {
  final date = entry.date;
  final days = [
    for (final day in plan.availableDays)
      DateTime(date.year, date.month, date.day - date.weekday + day),
  ]..sort(
    (a, b) =>
        calendarDays(a, date).abs().compareTo(calendarDays(b, date).abs()),
  );
  for (final day in days) {
    if (day.isBefore(start) || (plan.endDate?.isBefore(day) ?? false)) continue;
    if (neighbors.any((e) => DateUtils.isSameDay(e.date, day))) continue;
    if (neighbors.any(
      (e) =>
          e.id != entry.id &&
          e.kind == entry.kind &&
          calendarDays(day, e.date).abs() == 1,
    )) {
      continue;
    }
    return day;
  }
  return null;
}

Future<void> reviewCalendarConflict(
  BuildContext context,
  CalendarConflict conflict, {
  required TrainingProgram plan,
  required DateTime start,
  required List<ProgramEntry> neighbors,
  required bool Function(ProgramEntry) canMove,
  required void Function(ProgramEntry, DateTime) onMove,
  required void Function(ProgramEntry) onChooseDate,
  required VoidCallback onEdit,
  required VoidCallback onKeepFixed,
}) async {
  final format = DateFormat.MMMEd(Localizations.localeOf(context).toString());
  final movable =
      conflict.entries.where((e) => movablePlanEntry(e) && canMove(e)).toList();
  final action = await showModalBottomSheet<VoidCallback>(
    context: context,
    showDragHandle: true,
    useSafeArea: true,
    isScrollControlled: true,
    builder:
        (c) => SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '${format.format(conflict.date)} · ${conflict.durationLabel} / ${conflict.limit} min',
                  style: Theme.of(c).textTheme.titleLarge,
                ),
                Text(
                  conflict.entries.map((e) => planLabel(c, e.name)).join(' · '),
                ),
                const SizedBox(height: 12),
                if (conflict.heavyLegs) Text(c.planning('mixHeavy')),
                if (conflict.fitsAtSomeLocations)
                  Text(c.planning('mixByLocation'))
                else if (conflict.minimumMinutes > conflict.limit)
                  Text(c.planning('mixTooLong')),
                if (conflict.fitsAtSomeLocations)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.schedule_outlined),
                    title: Text(c.planning('keepShortOption')),
                    subtitle: Text(
                      '${conflict.shortestLocations.join(' · ')} · ${conflict.minimumMinutes} min',
                    ),
                    onTap: () => Navigator.pop(c, onKeepFixed),
                  ),
                if (movable.isNotEmpty) Text(c.planning('resolveMix')),
                for (final entry in movable) ...[
                  if (_alternative(plan, entry, start, neighbors)
                      case final DateTime day)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.event_available_outlined),
                      title: Text(
                        '${planLabel(c, entry.name)} → ${format.format(day)}',
                      ),
                      onTap: () => Navigator.pop(c, () => onMove(entry, day)),
                    ),
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.calendar_today_outlined),
                    title: Text(
                      '${planLabel(c, entry.name)} · ${c.planning('pickMoveDate')}',
                    ),
                    onTap: () => Navigator.pop(c, () => onChooseDate(entry)),
                  ),
                ],
                OutlinedButton(
                  onPressed: () => Navigator.pop(c, onEdit),
                  child: Text(c.planning('reviewChoices')),
                ),
                if (movable.isEmpty && !conflict.fitsAtSomeLocations)
                  TextButton(
                    onPressed: () => Navigator.pop(c, onKeepFixed),
                    child: Text(c.planning('keepBothFixed')),
                  ),
              ],
            ),
          ),
        ),
  );
  if (context.mounted) action?.call();
}
