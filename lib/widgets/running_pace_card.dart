import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../l10n/running_pace_l10n.dart';
import '../models/cardio.dart';
import '../services/cardio_training.dart';
import '../services/running_assessment.dart';
import '../services/running_rules.dart';

List<String> runningResultLines(
  BuildContext context,
  AthleteRunningProfile p, {
  bool showDate = true,
}) {
  final locale = Localizations.localeOf(context).toString();
  String line(String kind, double distance, double seconds, DateTime? date) => [
    context.paceCopy(kind),
    CardioUnits.distance(distance, p.units, locale: locale),
    CardioUnits.clock(seconds),
    if (showDate && date != null) DateFormat.yMMMd(locale).format(date),
  ].join(' · ');
  return [
    if (!p.isMaximal && p.referenceSeconds != null)
      line(
        switch (p.referenceKind) {
          'runWalk' => 'walk',
          'easy' => 'easyQuestion',
          _ => 'normal',
        },
        p.referenceMeters,
        p.referenceSeconds!,
        p.referenceDate,
      ),
    if (p.benchmarkSeconds != null)
      line('test', p.benchmarkMeters, p.benchmarkSeconds!, p.benchmarkDate),
  ];
}

/// Render the same easy-run ceiling used by the generator. A requested race
/// time never supplies evidence about the runner's current pace.
class RunningPaceCard extends StatelessWidget {
  const RunningPaceCard({
    super.key,
    required this.profile,
    required this.start,
    required this.onEdit,
  });

  final AthleteRunningProfile profile;
  final DateTime start;
  final VoidCallback onEdit;

  @override
  Widget build(BuildContext context) {
    final p = profile;
    final benchmark =
        (p.referenceKind != 'runWalk' || p.bestSeconds != null) &&
        p.hasRecentBenchmark(
          start,
          maximumAgeDays: RunningRules.bundled.integer('benchmarkDays'),
        );
    final easy = CardioTraining.prescribe(p, CardioIntensity.easy, now: start);
    final starter = RunningAssessment.level(p) == RunningLevel.starting;
    final source = switch (easy.targetSource) {
      'benchmark' => 'easyTest',
      'easyReported' || 'easyHistory' => easy.targetSource,
      _ => 'easyEstimate',
    };
    final details = [
      ...runningResultLines(context, p),
      if (p.benchmarkSeconds != null && !benchmark)
        context.paceCopy('outdated')
      else if (p.conflictingTimes(
        start,
        maximumAgeDays: RunningRules.bundled.integer('benchmarkDays'),
      ))
        context.paceCopy('compare'),
      if (starter)
        context.paceCopy('byEffort')
      else if (easy.maxSpeed != null)
        '${context.paceCopy(source)} · ${CardioUnits.pace(easy.maxSpeed, p.units)} ${context.paceCopy('slower')}'
      else if (p.benchmarkSeconds == null)
        context.paceCopy('noTarget'),
    ];
    return Card(
      child: ListTile(
        key: const ValueKey('edit-running-reference'),
        leading: const Icon(Icons.timer_outlined),
        title: Text(context.paceCopy('times')),
        subtitle: Text(details.join('\n')),
        trailing: const Icon(Icons.chevron_right_rounded),
        onTap: onEdit,
      ),
    );
  }
}
