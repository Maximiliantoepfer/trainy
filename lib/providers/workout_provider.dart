import 'package:flutter/material.dart';

import '../models/workout.dart';
import '../models/workout_planning.dart';
import '../repositories/workout_planning_repository.dart';

/// UI state for workouts stored by [WorkoutPlanningRepository].
class WorkoutProvider extends ChangeNotifier {
  WorkoutProvider({WorkoutPlanningRepository? repository})
    : _repository = repository ?? WorkoutPlanningRepository();

  final WorkoutPlanningRepository _repository;
  List<Workout> _workouts = const [];
  bool _isLoading = false;
  Object? _error;

  List<Workout> get workouts => List.unmodifiable(_workouts);
  bool get isLoading => _isLoading;
  Object? get error => _error;

  Future<void> loadWorkouts() async {
    _isLoading = true;
    _error = null;
    notifyListeners();
    try {
      _workouts = await _repository.workouts();
    } catch (error) {
      _error = error;
      rethrow;
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  Future<Workout> createWorkout({
    required String name,
    String description = '',
    WorkoutPrimaryGoal primaryGoal = WorkoutPrimaryGoal.strength,
    String setupName = 'Standard',
    String? profileId,
    List<int> exerciseIds = const [],
    String? creationId,
  }) => createFromDraft(
    WorkoutEditorDraft(
      name: name,
      description: description,
      primaryGoal: primaryGoal,
      setupName: setupName,
      profileId: profileId,
      exerciseIds: exerciseIds,
      creationId: creationId,
    ),
  );

  Future<Workout> createFromDraft(WorkoutEditorDraft draft) async {
    final workout = await _repository.createWorkout(draft);
    _workouts = [
      ..._workouts.where((value) => value.canonicalId != workout.canonicalId),
      workout,
    ]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    notifyListeners();
    return workout;
  }

  Future<void> updateWorkoutName(int workoutId, String name) async {
    final workout = _find(workoutId);
    await _repository.updateBasics(workout: workout, name: name);
    _replace(workout.copyWith(name: name.trim()));
  }

  Future<void> deleteWorkout(int workoutId) async {
    final workout = _find(workoutId);
    await _repository.archiveWorkout(workout);
    _workouts = _workouts.where((value) => value.id != workoutId).toList();
    notifyListeners();
  }

  Workout _find(int workoutId) => _workouts.firstWhere(
    (workout) => workout.id == workoutId,
    orElse: () => throw StateError('Workout no longer exists.'),
  );

  void _replace(Workout next) {
    _workouts = _workouts
        .map((workout) => workout.id == next.id ? next : workout)
        .toList(growable: false);
    notifyListeners();
  }
}
