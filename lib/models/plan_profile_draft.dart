import 'cardio.dart';
import 'plan_profile_changes.dart';
import 'training_profile.dart';
import 'training_program.dart';

/// Profile editors inside a plan never write to the user's active profiles.
/// Partial answers belong to the same draft as the completed profiles.
class PlanProfileDraft {
  PlanProfileDraft(this.persist);
  final Future<void> Function() persist;
  bool closeRequested = false;
  UserTrainingProfile? user;
  List<TrainingProfileRecord>? places;
  AthleteRunningProfile? running;
  final _answers = <String, Map<String, dynamic>>{};

  Map<String, dynamic>? answers(String key) => _answers[key];

  Future<void> remember(String key, Map<String, dynamic> data) {
    _answers[key] = data;
    return persist();
  }

  Future<void> acceptRunning(String key, AthleteRunningProfile profile) {
    running = profile;
    _answers.remove(key);
    return persist();
  }

  Future<void> acceptStrength(
    UserTrainingProfile profile,
    List<TrainingProfileRecord> selection,
  ) {
    user = profile;
    places = selection;
    _answers.remove('strength-profile');
    return persist();
  }

  List<TrainingProfileRecord> availablePlaces(
    List<TrainingProfileRecord> saved,
  ) =>
      {
        for (final p in saved) p.id: p,
        for (final p in places ?? const <TrainingProfileRecord>[]) p.id: p,
      }.values.toList();

  PlanProfileChanges? changes(Iterable<String> sports) {
    final strength = sports.contains('strength') && user != null;
    final run = sports.contains('running') ? running : null;
    if (!strength && run == null) return null;
    return PlanProfileChanges(
      user: strength ? user : null,
      places: strength ? places : null,
      running: run,
    );
  }

  Map<String, dynamic> toJson() => {
    'values':
        PlanProfileChanges(
          user: user,
          places: places,
          running: running,
        ).toJson(),
    'answers': {..._answers},
  };

  void restore(Map<String, dynamic> data) {
    final values = PlanProfileChanges.fromJson(
      Map<String, dynamic>.from(data['values']),
    );
    user = values.user;
    places = values.places;
    running = values.running;
    for (final entry in (data['answers'] as Map).entries) {
      _answers[entry.key] = Map<String, dynamic>.from(entry.value);
    }
  }
}
