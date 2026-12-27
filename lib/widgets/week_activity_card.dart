import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../l10n/plan_l10n.dart';
import '../models/training_program.dart';
import 'activity_day_badge.dart';
import 'animated_flame_icon.dart';
import '../l10n/planning_l10n.dart';

class WeekActivityCard extends StatelessWidget {
  const WeekActivityCard({
    super.key,
    required this.date,
    required this.entries,
    required this.onDateChanged,
    this.streak = 0,
    this.todayOverride,
    this.details,
  });
  final DateTime date;
  final List<ProgramEntry> entries;
  final ValueChanged<DateTime> onDateChanged;
  final int streak;
  final DateTime? todayOverride;
  final Widget? details;
  @override
  Widget build(BuildContext context) {
    final monday = DateTime(date.year, date.month, date.day - date.weekday + 1);
    final locale = Localizations.localeOf(context).toString();
    final today = DateUtils.dateOnly(todayOverride ?? DateTime.now());
    final thisMonday = DateTime(
      today.year,
      today.month,
      today.day - today.weekday + 1,
    );
    final currentWeek = dateKey(monday) == dateKey(thisMonday);
    return Card(
      child: Padding(
        padding: const EdgeInsets.only(top: 16, bottom: 12),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      context.planning(
                        currentWeek ? 'currentWeek' : 'weekTitle',
                      ),
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ),
                  if (dateKey(date) != dateKey(today))
                    TextButton(
                      onPressed: () => onDateChanged(today),
                      child: Text(context.plan('today')),
                    ),
                ],
              ),
            ),
            Row(
              children: [
                IconButton(
                  tooltip: context.planning('previousWeek'),
                  icon: const Icon(Icons.chevron_left_rounded),
                  onPressed:
                      () => onDateChanged(
                        DateTime(date.year, date.month, date.day - 7),
                      ),
                ),
                Expanded(
                  child: Text(
                    '${DateFormat.MMMd(locale).format(monday)} – ${DateFormat.MMMd(locale).format(DateTime(monday.year, monday.month, monday.day + 6))}',
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                IconButton(
                  tooltip: context.planning('nextWeek'),
                  icon: const Icon(Icons.chevron_right_rounded),
                  onPressed:
                      () => onDateChanged(
                        DateTime(date.year, date.month, date.day + 7),
                      ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            LayoutBuilder(
              builder: (context, constraints) {
                final minWidth =
                    MediaQuery.textScalerOf(context).scale(14) > 20 ? 72 : 48;
                final capacity = (constraints.maxWidth / minWidth).floor();
                // Keep all seven days reachable. A narrow display uses a
                // balanced 4 + 3 arrangement instead of cutting off Sunday.
                final columns = capacity >= 7 ? 7 : capacity.clamp(1, 4);
                return Wrap(
                  alignment: WrapAlignment.center,
                  children: [
                    for (var i = 0; i < 7; i++)
                      SizedBox(
                        width: constraints.maxWidth / columns,
                        child: _day(
                          context,
                          DateTime(monday.year, monday.month, monday.day + i),
                          today,
                        ),
                      ),
                  ],
                );
              },
            ),
            if (streak > 0) ...[
              const SizedBox(height: 12),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Row(
                  children: [
                    const AnimatedFlameIcon(size: 28),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '$streak ${context.planning('streakSuffix')}',
                        style: Theme.of(context).textTheme.labelLarge,
                      ),
                    ),
                  ],
                ),
              ),
            ],
            if (details != null) ...[
              const Divider(height: 24, indent: 16, endIndent: 16),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
                child: details,
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _day(BuildContext context, DateTime day, DateTime today) {
    final locale = Localizations.localeOf(context).toString();
    final theme = Theme.of(context);
    final selected = DateUtils.isSameDay(day, date);
    final state = ActivityDayState.fromEntries(
      entries.where((e) => DateUtils.isSameDay(day, e.date)),
    );
    void choose() => onDateChanged(day);
    return Semantics(
      button: true,
      excludeSemantics: true,
      selected: selected,
      onTap: choose,
      label:
          '${DateFormat.yMMMEd(locale).format(day)}: ${state.completed}/${state.planned}',
      child: InkWell(
        onTap: choose,
        borderRadius: BorderRadius.circular(14),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Column(
            children: [
              ActivityDayBadge(
                state: state,
                selected: DateUtils.isSameDay(day, today),
              ),
              const SizedBox(height: 6),
              Text(
                DateFormat.E(locale).format(day),
                textAlign: TextAlign.center,
                style: theme.textTheme.labelLarge?.copyWith(
                  color: theme.colorScheme.onSurface,
                  fontWeight: selected ? FontWeight.w800 : FontWeight.w500,
                ),
              ),
              const SizedBox(height: 4),
              Container(
                width: 18,
                height: 3,
                decoration: BoxDecoration(
                  color:
                      selected ? theme.colorScheme.primary : Colors.transparent,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
