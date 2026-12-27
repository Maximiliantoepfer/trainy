import '../models/cardio.dart';
import '../models/strength_plan.dart';
import '../models/training_program.dart';

class CalendarConflict {
  const CalendarConflict._({
    required this.date,
    required this.minutes,
    required this.limit,
    required this.heavyLegs,
    required this.entries,
  });

  final DateTime date;
  final int minutes, limit;
  final bool heavyLegs;
  final List<ProgramEntry> entries;
}

/// Check the actual calendar after moves and carryovers, independent of the
/// recurring week. Entries are never moved by this check.
abstract final class PlanCalendarConflicts {
  static CalendarConflict? first(
    TrainingProgram plan,
    List<ProgramEntry> entries, {
    Map<String, DateTime> moved = const {},
  }) =>
      _mixedDays(
        plan,
        entries,
        moved,
      ).where((day) => day.heavyLegs || day.minutes > day.limit).firstOrNull;

  /// Use the same estimate for a proposed move and for the final preview.
  static CalendarConflict? mixedDay(
    TrainingProgram plan,
    List<ProgramEntry> entries,
    DateTime date,
  ) =>
      _mixedDays(plan, entries, {
        for (final e in entries) e.id: date,
      }).firstOrNull;

  static Iterable<CalendarConflict> _mixedDays(
    TrainingProgram plan,
    List<ProgramEntry> entries,
    Map<String, DateTime> moved,
  ) sync* {
    final days = <DateTime, List<ProgramEntry>>{};
    final seen = <String>{};
    const statuses = {'planned', 'active', 'completed'};
    for (final entry in entries) {
      final run = entry.cardio;
      final isRun =
          entry.kind == 'running' &&
          run?.workout.sport == CardioSport.running &&
          statuses.contains(run?.status);
      if (entry.kind != 'strength' && !isRun) continue;
      // A kept run can also be present among the generated week's fixed runs.
      if (!seen.add(entry.id)) continue;
      final date = moved[entry.id] ?? entry.date;
      final day = DateTime(date.year, date.month, date.day);
      days.putIfAbsent(day, () => []).add(entry);
    }

    final settings = plan.strengthSettings;
    final limit = settings['dailyLimit'] as int? ?? 60;
    final strengthSeconds = (settings['minutes'] as int? ?? 45) * 60;
    final runSeconds = (settings['runMinutes'] as int? ?? 30) * 60;
    final slots = {for (final slot in plan.slots) slot.id: slot};
    late final drafts = _drafts(settings['proposal']);

    for (final date in days.keys.toList()..sort()) {
      final day = days[date]!;
      if (!day.any((e) => e.kind == 'running') ||
          !day.any((e) => e.kind == 'strength') ||
          !day.any(_pending)) {
        continue;
      }

      var seconds = 0.0;
      var heavyLegs = false;
      final countedStrength = <String>{};
      for (final entry in day) {
        if (entry.kind == 'running') {
          seconds += _runSeconds(entry.cardio!.workout, runSeconds);
          continue;
        }
        final slot = slots[entry.slotId];
        if (slot?.legHeavy == true) heavyLegs = true;
        // Split parts on this day share one original time allowance.
        if (!countedStrength.add(entry.splitSourceId ?? entry.id)) continue;
        final draft = drafts[entry.slotId];
        final matches = entry.workoutId == null || entry.workoutId == draft?.id;
        final estimate =
            matches ? draft?.variants.firstOrNull?.estimatedSeconds : null;
        seconds += estimate ?? strengthSeconds;
      }
      final minutes = (seconds / 60).ceil();
      yield CalendarConflict._(
        date: date,
        minutes: minutes,
        limit: limit,
        heavyLegs: heavyLegs,
        entries: List.unmodifiable(day),
      );
    }
  }

  static Map<String, StrengthWorkoutDraft> _drafts(Object? proposal) {
    final drafts = <String, StrengthWorkoutDraft>{};
    if (proposal is! Map || proposal['workouts'] is! List) return drafts;
    for (final raw in proposal['workouts'] as List) {
      if (raw is! Map) continue;
      try {
        final draft = StrengthWorkoutDraft.fromJson(
          Map<String, dynamic>.from(raw),
        );
        drafts[draft.slotId] = draft;
      } on TypeError {
        // An incomplete older draft can still use the plan's time allowance.
        continue;
      }
    }
    return drafts;
  }

  // Finished and started sessions consume time, but no warning is actionable
  // if the day has no remaining planned session.
  static bool _pending(ProgramEntry e) =>
      !e.completed &&
      e.sessionId == null &&
      e.cardio?.sessionId == null &&
      (e.cardio == null || e.cardio!.status == 'planned');

  static double _runSeconds(CardioWorkout workout, int fallback) {
    // A distance workout's total estimate already includes its routines.
    if (workout.estimatedSeconds != null &&
        workout.steps.any((s) => s.goal == StepGoal.distance)) {
      return workout.estimatedSeconds!;
    }
    var seconds = 0.0;
    for (final step in workout.expandedSteps()) {
      if (step.goal == StepGoal.time) {
        seconds += step.amount;
      } else {
        final speed = step.maxSpeed;
        if (speed == null || speed <= 0) return fallback.toDouble();
        seconds += step.amount / speed;
      }
    }
    for (final routine in [...workout.warmup, ...workout.cooldown]) {
      seconds += routine.seconds;
    }
    return seconds;
  }
}
