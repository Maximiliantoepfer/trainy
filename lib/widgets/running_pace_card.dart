import 'package:flutter/material.dart';

import '../l10n/running_pace_l10n.dart';
import '../models/cardio.dart';
import '../services/cardio_training.dart';
import '../services/running_assessment.dart';
import '../services/running_rules.dart';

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
        p.referenceKind != 'runWalk' &&
        p.hasRecentBenchmark(
          start,
          maximumAgeDays: RunningRules.bundled.integer('benchmarkDays'),
        );
    final best =
        benchmark ||
        p.isMaximal ||
        p.referenceSeconds == null && p.bestSeconds != null;
    final distance = best ? p.benchmarkMeters : p.referenceMeters;
    final seconds = best ? p.benchmarkSeconds : p.referenceSeconds;
    final kind =
        best
            ? 'test'
            : p.referenceKind == 'runWalk'
            ? 'walk'
            : 'normal';
    final easy =
        CardioTraining.prescribe(p, CardioIntensity.easy, now: start).maxSpeed;
    final starter = RunningAssessment.level(p) == RunningLevel.starting;
    final source =
        p.planning.easySpeed != null
            ? 'easyHistory'
            : benchmark
            ? 'easyTest'
            : 'easyEstimate';
    final details = [
      if (seconds != null)
        [
          context.paceCopy(kind),
          if (distance != 5000)
            CardioUnits.distance(
              distance,
              p.units,
              locale: Localizations.localeOf(context).toString(),
            ),
          CardioUnits.clock(seconds),
          CardioUnits.pace(distance / seconds, p.units),
        ].join(' · '),
      if (best && !benchmark) context.paceCopy('outdated'),
      if (starter)
        context.paceCopy('byEffort')
      else if (easy != null)
        '${context.paceCopy(source)} · ${CardioUnits.pace(easy, p.units)} ${context.paceCopy('slower')}'
      else if (seconds == null)
        context.paceCopy('unknown')
      else if (!best)
        context.paceCopy('noTarget'),
    ];
    return Card(
      child: ListTile(
        key: const ValueKey('edit-running-reference'),
        leading: const Icon(Icons.timer_outlined),
        title: Text(
          context.paceCopy(
            seconds == null
                ? 'optional'
                : distance == 5000
                ? 'fiveKm'
                : 'other',
          ),
        ),
        subtitle: Text(details.join('\n')),
        trailing: const Icon(Icons.chevron_right_rounded),
        onTap: onEdit,
      ),
    );
  }
}
