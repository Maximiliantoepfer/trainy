// lib/models/workout_entry.dart

class WorkoutEntry {
  final String id;
  final String workoutId;
  final DateTime date;

  /// Ergebnisse: exerciseId -> {fieldName: value}
  final Map<String, Map<String, dynamic>> results;

  /// Session-Timer-Dauer in Sekunden (nullable für ältere Einträge).
  final int? durationSeconds;
  final String? sessionId;
  final String? nameSnapshot;
  final bool partial;

  const WorkoutEntry({
    required this.id,
    required this.workoutId,
    required this.date,
    required this.results,
    this.durationSeconds,
    this.sessionId,
    this.nameSnapshot,
    this.partial = false,
  });

  @override
  String toString() =>
      'WorkoutEntry{id: $id, workoutId: $workoutId, date: $date, results: $results}';
}
