import 'dart:convert';

import 'cardio.dart';

typedef RunChange = ({ScheduledCardioWorkout original, CardioWorkout changed});

const _targetKeys = {
  'minSpeed',
  'maxSpeed',
  'minHeartRate',
  'maxHeartRate',
  'primaryTarget',
  'targetSource',
};

String _structure(CardioWorkout workout, {bool ignoreIds = false}) {
  final data = workout.toJson();
  if (ignoreIds) {
    data.remove('id');
    data.remove('targetsUpdatedAt');
    data.remove('targetEvidenceIds');
  }
  for (final step in data['steps'] as List) {
    if (ignoreIds) step.remove('id');
    for (final key in _targetKeys) {
      step.remove(key);
    }
  }
  return jsonEncode(data);
}

/// Manual step targets stay protected through their source. They must not
/// turn the whole appointment into a moved or replaced calendar exception.
bool isRunTargetChange(CardioWorkout before, CardioWorkout after) =>
    before.sport == CardioSport.running &&
    _structure(before) == _structure(after);

/// A date-specific edit and the compatible changes it can offer elsewhere.
class RunTransfer {
  RunTransfer(this.before, this.after);

  final CardioWorkout before, after;
  late final bool targetsOnly = isRunTargetChange(before, after);
  late final List<int> changedSteps = [
    if (targetsOnly)
      for (final (i, step) in before.steps.indexed)
        if (_changed(step, after.steps[i])) i,
  ];

  static bool _changed(CardioStep old, CardioStep next) {
    // The editor masks obsolete automatic paces as effort. That is not a
    // request to erase another day's goal. Explicit effort is marked manual.
    if (old.hasPace &&
        old.targetSource != 'manual' &&
        next.targetSource == 'effort') {
      return false;
    }
    return _targets(old) != _targets(next);
  }

  static Record _targets(CardioStep s) => (
    s.primaryTarget,
    s.minSpeed,
    s.maxSpeed,
    s.minHeartRate,
    s.maxHeartRate,
    s.targetSource,
  );

  static Record _role(List<CardioStep> steps, int index) {
    final s = steps[index];
    final boundary = steps.length > 1 && s.intensity == CardioIntensity.easy;
    final role =
        boundary && index == 0
            ? 'warmup'
            : boundary && index == steps.length - 1
            ? 'cooldown'
            : 'main';
    // A repeated 400 m effort cannot inherit a 1 km effort's pace. Easy
    // continuous runs can vary in duration without changing the target.
    final length =
        s.needsPerformanceTest || s.repeat > 1 ? s.amount.round() : null;
    return (role, s.movement, s.intensity, s.targetVariant, s.goal, length);
  }

  /// Never match by a localized name, weekday, or position alone. In
  /// particular, several similar intervals in a pyramid are ambiguous.
  CardioWorkout? project(CardioWorkout candidate) {
    if (before.sport != CardioSport.running ||
        after.sport != before.sport ||
        candidate.sport != before.sport ||
        before.templateCode == null ||
        before.templateCode!.isEmpty ||
        before.trainingPhase == null ||
        before.trainingPhase!.isEmpty ||
        candidate.templateCode != before.templateCode ||
        candidate.trainingPhase != before.trainingPhase ||
        candidate.runWalkStage != before.runWalkStage ||
        candidate.indoor != before.indoor ||
        candidate.steps.any((s) => s.targetSource == 'manual')) {
      return null;
    }
    if (!targetsOnly) {
      return _structure(before, ignoreIds: true) ==
              _structure(candidate, ignoreIds: true)
          ? after
          : null;
    }
    if (changedSteps.isEmpty) return null;
    final steps = candidate.steps.toList();
    var changed = false;
    for (final i in changedSteps) {
      final role = _role(before.steps, i);
      bool unique(List<CardioStep> items) =>
          items.asMap().keys.where((j) => _role(items, j) == role).length == 1;
      if (!unique(before.steps) || !unique(steps)) return null;
      final j = steps.asMap().keys.firstWhere((j) => _role(steps, j) == role);
      final change = after.steps[i];
      changed = changed || _targets(steps[j]) != _targets(change);
      steps[j] = steps[j].copyWith(
        clearTargets: true,
        minSpeed: change.minSpeed,
        maxSpeed: change.maxSpeed,
        minHeartRate: change.minHeartRate,
        maxHeartRate: change.maxHeartRate,
        primaryTarget: change.primaryTarget,
        targetSource: change.targetSource,
      );
    }
    if (!changed) return null;
    return CardioWorkout.fromJson({
      ...candidate.toJson(),
      'steps': steps.map((step) => step.toJson()).toList(),
    });
  }
}
