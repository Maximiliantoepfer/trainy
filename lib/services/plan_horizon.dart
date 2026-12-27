import '../models/cardio.dart';
import '../models/training_program.dart';

/// End of the plan and end of its generated running schedule can differ.
/// Open-ended strength series continue after the last scheduled run.
class PlanHorizon {
  const PlanHorizon._(this.end, this.lastRun, this._today);

  final DateTime? end;
  final DateTime? lastRun;
  final DateTime _today;

  bool get ended => end?.isBefore(_today) ?? false;
  bool get runsEnded => lastRun?.isBefore(_today) ?? false;

  factory PlanHorizon.of(
    TrainingProgram plan,
    Iterable<ScheduledCardioWorkout> allRuns, {
    DateTime? today,
  }) {
    final now = today ?? DateTime.now();
    DateTime? last;
    for (final run in allRuns) {
      if (run.planId != plan.id ||
          (plan.endDate?.isBefore(run.date) ?? false)) {
        continue;
      }
      if (last == null || last.isBefore(run.date)) last = run.date;
    }
    return PlanHorizon._(
      plan.endDate ?? (plan.currentSlots.isEmpty ? last : null),
      last,
      DateTime(now.year, now.month, now.day),
    );
  }
}
