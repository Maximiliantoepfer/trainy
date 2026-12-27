import '../models/workout_planning.dart';

/// One completed exercise from the same workout setup and training location.
class StrengthAttempt {
  const StrengthAttempt({
    required this.date,
    required this.sets,
    required this.controlled,
  });
  final DateTime date;
  final List<Map<String, String>> sets;
  final bool controlled;
}

abstract final class StrengthProgression {
  static bool finished({
    required int recorded,
    required int? target,
    required bool closed,
  }) => recorded > 0 && (closed || (target != null && recorded >= target));

  static double? number(String? input) {
    final value = double.tryParse(input?.trim().replaceAll(',', '.') ?? '');
    return value != null && value.isFinite ? value : null;
  }

  static String format(num value) =>
      value == value.roundToDouble()
          ? value.toInt().toString()
          : value.toString();

  /// Two recent complete sessions at one load and the top of the current
  /// range. The 28-day window is a conservative product guard against using
  /// a stale result. No weight increment is inferred from historical loads.
  static double? eligibleLoad(
    List<StrengthAttempt> attempts,
    StrengthPrescription? target,
    DateTime now,
  ) {
    if (target == null ||
        target.durationSeconds != null ||
        attempts.length < 2) {
      return null;
    }
    double? load;
    for (final attempt in attempts.take(2)) {
      if (!attempt.controlled ||
          attempt.sets.length != target.sets ||
          attempt.date.isAfter(now) ||
          now.difference(attempt.date) > const Duration(days: 28)) {
        return null;
      }
      for (final set in attempt.sets) {
        final weight = number(set['weight']);
        final reps = int.tryParse(set['reps'] ?? '');
        if (weight == null ||
            weight <= 0 ||
            reps == null ||
            reps < target.maxReps ||
            (load != null && load != weight)) {
          return null;
        }
        load = weight;
      }
    }
    return load;
  }
}
