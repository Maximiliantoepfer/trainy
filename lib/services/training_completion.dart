import '../models/cardio.dart';
import 'running_rules.dart';

/// Work and elapsed time are different quantities. Keep raw recordings intact.
abstract final class TrainingCompletion {
  static ({int done, int planned}) strength(
    Map<String, int> targets,
    Map<String, int> recorded,
  ) {
    var done = 0, planned = 0;
    for (final entry in targets.entries) {
      if (entry.value <= 0) continue;
      planned += entry.value;
      // Extra sets in one movement cannot replace a different movement.
      done += (recorded[entry.key] ?? 0).clamp(0, entry.value);
    }
    return (done: done, planned: planned);
  }

  static bool interrupted(Map runtime) =>
      runtime['finishedEarly'] == true ||
      runtime['goalReached'] == false ||
      (runtime['activeSeconds'] as num? ?? 0) <= 0 ||
      (runtime['results'] as List? ?? const []).whereType<Map>().any(
        (r) => r['partial'] == true && r['continuation'] != true,
      );

  /// Pre-role recordings only have reliable boundaries for known templates,
  /// single blocks and explicit work/recovery intensities.
  static List<CardioStep>? workSteps(CardioWorkout workout) {
    final work = <CardioStep>[];
    for (final step in workout.expandedSteps()) {
      if (step.movement == 'rest' ||
          step.intensity == CardioIntensity.recovery ||
          (step.role != null && step.role != CardioStepRole.work)) {
        continue;
      }
      if (step.role == null &&
          workout.steps.length > 1 &&
          !step.needsPerformanceTest) {
        if (workout.templateCode == 'runWalk') {
          if (step.movement == 'walk') continue;
        } else if (const {
          'fourByFour',
          'tempo',
          'threshold',
          'progression',
          'pyramid',
          'descending',
          'intervalSession',
          'strides',
          'fartlek',
          'hills',
        }.contains(workout.templateCode)) {
          continue;
        } else {
          return null;
        }
      }
      work.add(step);
    }
    return work.isEmpty ? null : work;
  }

  static bool unreliableDistance(Map runtime) {
    if (runtime['indoor'] == true) return true;
    // The GPS state at stop may belong to a continuation after the goal.
    // Evaluate only the recorded plan portion when that boundary is known.
    final coverage =
        runtime['plannedGpsCoveredSeconds'] ?? runtime['gpsCoveredSeconds'];
    final results = (runtime['results'] as List? ?? const [])
        .whereType<Map>()
        .where((row) => row['continuation'] != true);
    final reached = runtime['goalReached'] == true && results.isNotEmpty;
    if (!reached &&
        (runtime['gps'] == 'gpsLost' || runtime['gps'] == 'gpsWaiting')) {
      return true;
    }
    if (coverage is! num) return false;
    final seconds =
        reached
            ? results.fold<double>(
              0,
              (sum, row) => sum + (row['seconds'] as num? ?? 0),
            )
            : runtime['activeSeconds'] as num? ?? 0;
    return coverage <= 0 ||
        seconds > 0 &&
            coverage / seconds <
                RunningRules.bundled.number('minimumGpsCoverage');
  }

  static double? running(
    CardioWorkout workout,
    Map runtime, {
    CardioWorkout? target,
  }) {
    final work = workSteps(workout);
    final planned = target == null ? work : workSteps(target);
    if (work == null || planned == null || work.length != planned.length) {
      return null;
    }
    final goal = planned.first.goal;
    if (planned.any((s) => s.goal != goal) || work.any((s) => s.goal != goal)) {
      return null;
    }
    final time = goal == StepGoal.time;
    final results = <String, Map>{
      for (final r
          in (runtime['results'] as List? ?? const []).whereType<Map>())
        if (r['id'] is String && r['continuation'] != true)
          r['id'] as String: r,
    };
    if (!time && unreliableDistance(runtime)) return null;
    if (results.isEmpty) {
      if (workout.expandedSteps().length != 1 ||
          runtime['continuing'] == true) {
        return null;
      }
      final n = runtime[time ? 'activeSeconds' : 'distanceMeters'];
      return n is num && n.isFinite
          ? (n / planned.first.amount).clamp(0.0, 1.0)
          : null;
    }
    var done = 0.0, total = 0.0;
    final ids = workout.expandedSteps().map((s) => s.id).toSet();
    if (!results.keys.every(ids.contains)) return null;
    for (var i = 0; i < work.length; i++) {
      total += planned[i].amount;
      final row = results[work[i].id];
      if (row == null) continue;
      final actual = row[time ? 'seconds' : 'meters'];
      if (actual is! num || !actual.isFinite) return null;
      done += actual.clamp(0, planned[i].amount);
    }
    return total > 0 ? (done / total).clamp(0.0, 1.0) : null;
  }
}
