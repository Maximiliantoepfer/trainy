import '../models/cardio.dart';
import '../utils/uuid_v4.dart';

// A block uses the existing, backed-up workout storage. Insertions are
// independent copies, never references to a mutable template.
abstract final class RunningBlock {
  static const code = 'runningBlock';

  static bool isBlock(CardioWorkout w) =>
      w.sport == CardioSport.running &&
      w.templateCode == code &&
      w.steps.length == 1;

  static CardioWorkout save(CardioStep step, {String? id}) {
    final name = step.name.trim();
    if (name.isEmpty) throw const FormatException('Missing block name');
    return CardioWorkout(
      id: id,
      name: name,
      templateCode: code,
      steps: [step.copyWith(name: name, clearRoute: true)],
    )..validate();
  }

  static CardioStep copy(CardioWorkout block) =>
      block.steps.single.copyWith(id: UuidV4.generate(), clearRoute: true);
}

/// Decimal minutes are accepted for durations, but ambiguous for pace.
double? parseRunningSpeed(String text, DistanceSystem units) {
  if (!RegExp(r'^\d{1,3}:[0-5]\d$').hasMatch(text.trim())) return null;
  final seconds = CardioUnits.parseDuration(text);
  return seconds == null ? null : CardioUnits.distanceUnit(units) / seconds;
}

bool sameRunStructure(List<CardioStep> before, List<CardioStep> after) {
  if (before.length != after.length) return false;
  for (var i = 0; i < before.length; i++) {
    final a = before[i], b = after[i];
    if (a.id != b.id ||
        a.goal != b.goal ||
        a.amount != b.amount ||
        a.repeat != b.repeat ||
        a.recoverySeconds != b.recoverySeconds) {
      return false;
    }
  }
  return true;
}

CardioWorkout withRunningStep(
  CardioWorkout workout,
  int index,
  CardioStep step,
) => CardioWorkout.fromJson({
  ...workout.toJson(),
  'steps': [
    for (final (i, old) in workout.steps.indexed)
      (i == index ? step : old).toJson(),
  ],
});
