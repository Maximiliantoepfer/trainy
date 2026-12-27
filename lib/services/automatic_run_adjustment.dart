import 'dart:convert';
import 'dart:math' as math;

import '../models/cardio.dart';
import '../models/training_program.dart';
import 'running_fitness.dart';
import 'running_rules.dart';

/// The reviewable proposal may change entire workouts. Automatic adjustments
/// deliberately rebuild only an allowed field on the original easy run.
abstract final class AutomaticRunAdjustment {
  static RunningAdaptationProposal? select({
    required RunningAdaptationProposal proposal,
    required AthleteRunningProfile profile,
    required List<ProgramEntry> calendar,
    required TrainingProgram program,
    required String sessionId,
    required RunFeedback feedback,
  }) {
    final planning = profile.planning;
    final rules = RunningRules.bundled;
    final reason = proposal.reason;
    final fitness = proposal.fitness;
    final reducing = reason == 'reduceLoad';
    final pace = reason == 'easyPaceEvidence';
    if (!reducing && !pace && reason != 'buildLoad') return null;
    if (proposal.changes.isEmpty ||
        program.strengthSettings['manualRunning'] == true ||
        planning.dismissedAdaptations.contains(proposal.evidenceKey) ||
        planning.adaptationHistory.any(
          (e) =>
              e['automaticTrigger'] == sessionId ||
              e['evidenceKey'] == proposal.evidenceKey,
        )) {
      return null;
    }
    if (reducing) {
      if (feedback.recovery != 'poor' ||
          !fitness.concernSourceIds.contains(sessionId)) {
        return null;
      }
    } else {
      if (!feedback.tolerated ||
          planning.complaints != 'none' ||
          fitness.difficult ||
          !fitness.sourceIds.contains(sessionId) ||
          profile.returningAfterBreak &&
              fitness.toleratedRuns <
                  rules.integer('returningSuccessfulSessions')) {
        return null;
      }
      if (pace) {
        final previous = planning.easySpeed;
        if (previous == null ||
            proposal.easySpeed == null ||
            !fitness.easySourceIds.contains(sessionId) ||
            fitness.easySourceIds.length < rules.integer('minimumEasyRuns') ||
            !fitness.easySourceIds.every(
              fitness.measuredEasySourceIds.contains,
            ) ||
            !withinPaceLimit(previous, proposal.easySpeed!)) {
          return null;
        }
      } else if (fitness.toleratedRuns < 3 ||
          profile.continuousMinutes < 30 ||
          !fitness.toleratedSourceIds.contains(sessionId)) {
        return null;
      }
    }

    final changes = <String, CardioWorkout>{};
    for (final entry in calendar) {
      final run = entry.cardio;
      final proposed = proposal.changes[entry.id];
      final offset = calendarDays(entry.date, proposal.createdAt);
      if (run == null ||
          proposed == null ||
          entry.planId != program.id ||
          run.sessionId != null ||
          run.status != 'planned' ||
          run.locked ||
          offset < 0 ||
          offset >= rules.integer('adaptationDays') ||
          calendarDays(entry.date, program.start) < 0 ||
          (program.endDate != null &&
              calendarDays(entry.date, program.endDate!) > 0)) {
        continue;
      }
      final original = run.workout;
      if (original.ruleVersion == null ||
          original.sport != CardioSport.running ||
          original.templateCode != 'easySession' ||
          original.routeName != null ||
          original.routeMeters != null ||
          original.steps.length != 1 ||
          !reducing && !['base', 'build'].contains(original.trainingPhase) ||
          jsonEncode(original.toJson()) != proposal.originals[entry.id]) {
        continue;
      }
      final step = original.steps.single;
      if (step.goal != StepGoal.time ||
          step.intensity != CardioIntensity.easy ||
          step.targetSource == 'manual' ||
          step.movement != 'run' ||
          step.repeat != 1 ||
          step.routeTotalMeters != null) {
        continue;
      }
      if (planning.adaptationHistory.any(
        (event) =>
            event['automaticTrigger'] != null &&
            event['undoneAt'] == null &&
            event['reason'] != 'easyPaceEvidence' &&
            (event['changes'] as Map?)?.containsKey(entry.id) == true,
      )) {
        continue;
      }

      final updated = original.toJson();
      if (pace) {
        final speed = proposal.easySpeed!;
        if (step.primaryTarget != 'pace' ||
            step.minSpeed != null ||
            step.maxSpeed == null ||
            step.maxSpeed == speed ||
            !withinPaceLimit(step.maxSpeed!, speed)) {
          continue;
        }
        updated['steps'] = [
          step.copyWith(maxSpeed: speed, targetSource: 'easyHistory').toJson(),
        ];
        updated['targetsUpdatedAt'] = proposal.createdAt.toIso8601String();
        updated['targetEvidenceIds'] = fitness.easySourceIds;
      } else {
        final amount =
            reducing
                ? step.amount * rules.number('recoveryFactor')
                : math.min(
                  step.amount * (1 + rules.number('loadIncrease')),
                  proposed.steps.single.amount,
                );
        final extra = amount - step.amount;
        if (!reducing &&
            (extra <= 0 ||
                !_fits(program, profile, calendar, entry, extra, fitness))) {
          continue;
        }
        updated['steps'] = [step.copyWith(amount: amount).toJson()];
        if (original.estimatedSeconds != null) {
          updated['estimatedSeconds'] = original.estimatedSeconds! + extra;
        }
      }
      changes[entry.id] = CardioWorkout.fromJson(updated);
      // One visible, reversible appointment per event.
      break;
    }
    if (changes.isEmpty) return null;
    return RunningAdaptationProposal(
      createdAt: proposal.createdAt,
      ruleVersion: proposal.ruleVersion,
      fitness: fitness,
      reason: reason,
      changes: changes,
      easySpeed: pace ? proposal.easySpeed : null,
      inputFingerprint: proposal.inputFingerprint,
      originals: {for (final id in changes.keys) id: proposal.originals[id]!},
      expectedDates: {
        for (final id in changes.keys) id: proposal.expectedDates[id]!,
      },
    );
  }

  static bool withinPaceLimit(double old, double next) =>
      old > 0 &&
      (next - old).abs() <=
          old * RunningRules.bundled.number('maximumSpeedIncrease') + 1e-9;

  static bool _fits(
    TrainingProgram program,
    AthleteRunningProfile profile,
    List<ProgramEntry> calendar,
    ProgramEntry target,
    double extra,
    RunningFitnessSnapshot fitness,
  ) {
    final date = target.date;
    final monday = DateTime(date.year, date.month, date.day - date.weekday + 1);
    final runMinutes = program.runningBudget(profile, date.weekday);
    if (runMinutes == null) return false;
    final daily =
        (program.strengthSettings['dailyLimit'] as num?) ?? runMinutes;
    double daySeconds = extra, runSeconds = extra, weekSeconds = extra;
    for (final item in calendar) {
      final offset = calendarDays(item.date, monday);
      if (offset < 0 || offset >= 7) continue;
      final sameDay = calendarDays(item.date, date) == 0;
      final workout = item.cardio?.workout;
      if (workout == null) {
        if (!sameDay) continue;
        final minutes = program.strengthSettings['minutes'] as num?;
        if (minutes == null || item.splitSourceId != null) return false;
        daySeconds += minutes * 60;
        continue;
      }
      final allTime = workout.steps.every((s) => s.goal == StepGoal.time);
      // Distance estimates already include routines. For time-based runs,
      // count them once towards both the daily and weekly load.
      final seconds =
          allTime
              ? workout.expandedSteps().fold<double>(
                    0,
                    (n, s) => n + s.amount,
                  ) +
                  [
                    ...workout.warmup,
                    ...workout.cooldown,
                  ].fold<int>(0, (n, s) => n + s.seconds)
              : workout.estimatedSeconds;
      if (seconds == null) return false;
      weekSeconds += seconds;
      if (sameDay) {
        daySeconds += seconds;
        runSeconds += seconds;
      }
    }
    return daySeconds <= daily * 60 &&
        runSeconds <= runMinutes * 60 &&
        weekSeconds <=
            fitness.weeklySeconds *
                (1 + RunningRules.bundled.number('loadIncrease'));
  }
}
