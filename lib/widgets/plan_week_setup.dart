import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../l10n/planning_l10n.dart';
import '../models/training_program.dart';
import '../services/running_week_schedule.dart';

class PlanModeChoice extends StatelessWidget {
  const PlanModeChoice({
    super.key,
    required this.manual,
    required this.onChanged,
  });
  final bool manual;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) => Wrap(
    spacing: 8,
    children: [
      for (final own in [false, true])
        ChoiceChip(
          label: Text(context.planning(own ? 'planManually' : 'generatePlan')),
          selected: manual == own,
          onSelected: (selected) {
            if (selected) onChanged(own);
          },
        ),
    ],
  );
}

class SportScheduleField extends StatelessWidget {
  const SportScheduleField({
    super.key,
    required this.sport,
    required this.manual,
    required this.count,
    required this.minutes,
    required this.onCount,
    required this.onMinutes,
    required this.onManual,
  });

  final String sport;
  final bool manual;
  final int count, minutes;
  final ValueChanged<int> onCount, onMinutes;
  final ValueChanged<bool> onManual;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const SizedBox(height: 20),
      Row(
        children: [
          Icon(
            sport == 'running'
                ? Icons.directions_run_rounded
                : Icons.fitness_center_rounded,
            size: 20,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              context.planning(sport),
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ),
        ],
      ),
      const SizedBox(height: 4),
      PlanModeChoice(manual: manual, onChanged: onManual),
      if (!manual || sport == 'strength') ...[
        const SizedBox(height: 10),
        Text(context.planning('sessionsWeekly')),
        Wrap(
          spacing: 6,
          children: [
            for (int i = 1; i <= 6; i++)
              ChoiceChip(
                showCheckmark: false,
                label: Text('$i×'),
                selected: i == count,
                onSelected: (_) => onCount(i),
              ),
          ],
        ),
        const SizedBox(height: 14),
        MinutesPicker(
          value: minutes,
          onChanged: onMinutes,
          label: context.planning('sessionLength'),
        ),
      ],
    ],
  );
}

class MinutesPicker extends StatelessWidget {
  const MinutesPicker({
    super.key,
    required this.value,
    required this.onChanged,
    required this.label,
  });
  final int value;
  final ValueChanged<int> onChanged;
  final String label;
  @override
  Widget build(BuildContext context) => DropdownButtonFormField<int>(
    value: value,
    isExpanded: true,
    decoration: InputDecoration(labelText: label),
    items: [
      for (final n
          in (<int>{15, 20, 30, 45, 60, 75, 90, 120, 150, 180, value}.toList()
            ..sort()))
        DropdownMenuItem(value: n, child: Text('$n min')),
    ],
    onChanged: (v) {
      if (v != null) onChanged(v);
    },
  );
}

String weekdayList(BuildContext context, Iterable<int> days) {
  final format = DateFormat.E(Localizations.localeOf(context).toString());
  return days.map((d) => format.format(DateTime(2024, 1, d))).join(', ');
}

Future<WeekOption?> chooseWeek(
  BuildContext context,
  List<WeekOption> options, {
  Map<String, (int, int)> changedMinutes = const {},
  int? requestedStrength,
  int? requestedRunning,
}) => showModalBottomSheet<WeekOption>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  useSafeArea: true,
  builder:
      (c) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                c.planning('weekConflict'),
                style: Theme.of(c).textTheme.titleLarge,
              ),
              const SizedBox(height: 8),
              Text(c.planning('weekConflictHint')),
              for (final change in changedMinutes.entries)
                Text(
                  '${c.planning(change.key)} · ${change.value.$1} → ${change.value.$2} min',
                ),
              for (final option in options)
                Card(
                  child: ListTile(
                    title: Text(
                      [
                        if (option == options.first)
                          c.planning('recommendedWeek'),
                        if (option.strengthDays.isNotEmpty)
                          '${option.strengthDays.length}× ${c.planning('strength')}',
                        if (option.runningDays.isNotEmpty)
                          '${option.runningDays.length}× ${c.planning('running')}',
                      ].join(' · '),
                    ),
                    subtitle: Text(
                      [
                        if (option.strengthDays.isNotEmpty)
                          '${c.planning('strength')} · ${weekdayList(c, option.strengthDays)}',
                        if (option.runningDays.isNotEmpty)
                          '${c.planning('running')} · ${weekdayList(c, option.runningDays)}',
                        if (option.strengthDays.length <
                                (requestedStrength ?? 0) ||
                            option.runningDays.length < (requestedRunning ?? 0))
                          c.planning('lessTraining'),
                        for (final day in option.combinedDays)
                          '${c.planning('doubleDay')} ${weekdayList(c, [day])} · ${option.minutesByDay[day]} min',
                      ].join('\n'),
                    ),
                    onTap: () => Navigator.pop(c, option),
                  ),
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

class CarryOverSelection extends StatelessWidget {
  const CarryOverSelection({
    super.key,
    required this.entries,
    required this.selected,
    required this.onChanged,
  });
  final List<ProgramEntry> entries;
  final Set<String> selected;
  final ValueChanged<Set<String>> onChanged;
  @override
  Widget build(BuildContext context) {
    final format = DateFormat.yMMMd(Localizations.localeOf(context).toString());
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          context.planning('carryOver'),
          style: Theme.of(context).textTheme.titleMedium,
        ),
        Text(context.planning('carryHint')),
        Wrap(
          children: [
            TextButton(
              onPressed: () => onChanged(entries.map((e) => e.id).toSet()),
              child: Text(context.planning('allEntries')),
            ),
            TextButton(
              onPressed: () => onChanged({}),
              child: Text(context.planning('noneEntries')),
            ),
          ],
        ),
        for (final entry in entries)
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            value: selected.contains(entry.id),
            title: Text(entry.name),
            subtitle: Text(
              '${format.format(entry.date)} · ${context.planning(entry.kind)}',
            ),
            onChanged:
                (v) => onChanged(
                  v == true
                      ? {...selected, entry.id}
                      : ({...selected}..remove(entry.id)),
                ),
          ),
      ],
    );
  }
}
