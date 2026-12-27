// lib/models/workout.dart

class Workout {
  String id;
  String name;
  String description;
  List<String> exerciseIds;
  Set<int> assignedDays; // 1=Mo ... 7=So
  String primaryGoalCode;
  Map<int, int> scheduleOrderByDay;
  final bool isOccurrencePart;

  Workout({
    required this.id,
    required this.name,
    this.description = '',
    this.exerciseIds = const [],
    this.assignedDays = const {},
    String primaryGoalCode = 'strength',
    List<String>? goalCodes,
    this.scheduleOrderByDay = const {},
    this.isOccurrencePart = false,
  }) : primaryGoalCode = _primaryGoal(primaryGoalCode, goalCodes);

  /// Compatibility view for statistics and older call sites. A workout has
  /// exactly one visible goal; endurance remains cardio + endurance in stats.
  List<String> get goalCodes =>
      primaryGoalCode == 'endurance'
          ? const ['cardio', 'endurance']
          : [primaryGoalCode];

  Workout copyWith({
    String? id,
    String? name,
    String? description,
    List<String>? exerciseIds,
    Set<int>? assignedDays,
    String? primaryGoalCode,
    List<String>? goalCodes,
    Map<int, int>? scheduleOrderByDay,
  }) {
    return Workout(
      id: id ?? this.id,
      name: name ?? this.name,
      description: description ?? this.description,
      exerciseIds: exerciseIds ?? List<String>.from(this.exerciseIds),
      assignedDays: assignedDays ?? Set<int>.from(this.assignedDays),
      primaryGoalCode: _primaryGoal(
        primaryGoalCode ?? this.primaryGoalCode,
        goalCodes,
      ),
      scheduleOrderByDay:
          scheduleOrderByDay ?? Map<int, int>.from(this.scheduleOrderByDay),
      isOccurrencePart: isOccurrencePart,
    );
  }

  static String _primaryGoal(String fallback, List<String>? values) {
    if (values == null) return fallback;
    for (final goal in const ['strength', 'endurance', 'cardio', 'mobility']) {
      if (values.contains(goal)) return goal;
    }
    return fallback;
  }
}
