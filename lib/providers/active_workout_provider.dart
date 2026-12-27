import 'dart:async';
import 'package:flutter/material.dart';

import '../models/workout.dart';
import '../models/workout_entry.dart';
import '../models/exercise.dart';
import '../models/workout_plan.dart';
import '../repositories/activity_repository.dart';
import '../utils/uuid_v4.dart';
import '../services/exercise_database.dart';
import '../services/strength_progression.dart';
import '../services/workout_database.dart';

/// Hält eine aktuell laufende Workout-Session unabhängig vom Screen am Leben.
///
/// - Zeit läuft durch, auch bei Screen-Wechseln (Berechnung über Startzeit)
/// - Sets werden im Speicher gehalten und können laufend ergänzt werden
/// - Ein sekündlicher Ticker aktualisiert Listener im Vordergrund
class ActiveWorkoutProvider extends ChangeNotifier {
  ActiveWorkoutProvider({
    ActivityRepository? activityRepository,
    Future<List<Workout>> Function()? loadWorkouts,
    Future<List<Exercise>> Function()? loadExercises,
  }) : _activityRepository = activityRepository ?? ActivityRepository(),
       _loadWorkouts = loadWorkouts ?? WorkoutDatabase.instance.getAllWorkouts,
       _loadExercises =
           loadExercises ?? ExerciseDatabase.instance.getAllExercises;

  final ActivityRepository _activityRepository;
  final Future<List<Workout>> Function() _loadWorkouts;
  final Future<List<Exercise>> Function() _loadExercises;
  Workout? _workout;
  List<Exercise> _exercises = const [];
  DateTime? _startedAt;
  DateTime? _sessionStart;
  DateTime? get sessionStart => _sessionStart;
  int _extraElapsed = 0; // Reserve, falls später Pausen etc. hinzukommen
  DateTime? _pausedAt;
  bool _isPaused = false;
  int? _sessionId;
  int? _profileId;
  int? _workoutVariantId;
  String? _activitySessionId;
  String? canonicalProfileId;
  String? canonicalSetupId;
  final Map<int, String> _activityItemIds = {};
  final Map<int, List<String>> _effortIdsByExercise = {};
  final List<Future<void> Function()> _pendingWrites = [];
  bool _drainingWrites = false;
  bool _disposed = false;
  Completer<void>? _drainCompleter;
  Object? _persistenceError;
  final Map<int, int> _groupVariantSelections = {};
  final Map<int, int> _slotExerciseSelections = {};
  List<WorkoutSessionPlanGroup> _sessionPlanGroups = const [];
  List<Exercise> _planExercisePool = const [];
  Set<int> _enabledOptionalSlotIds = <int>{};

  final Map<int, List<Map<String, String>>> _setsByExercise = {};
  final Set<int> _closedExercises = {};
  final Set<int> _controlledExercises = {};
  final Map<int, int> _lastSetSecond = {};
  bool closed(int id) => _closedExercises.contains(id);
  bool controlled(int id) => _controlledExercises.contains(id);
  int? lastSetSecond(int id) => _lastSetSecond[id];

  Future<List<StrengthAttempt>> recentStrengthAttempts(Exercise exercise) {
    final workout = _workout;
    if (workout == null || _activitySessionId == null) {
      return Future.value(const []);
    }
    return _activityRepository.recentStrengthAttempts(
      workoutId: workout.id,
      exerciseId: exercise.id,
      catalogId: exercise.catalogId,
      profileId: canonicalProfileId,
      setupId: canonicalSetupId,
      legacyVariantId: _workoutVariantId,
    );
  }

  void closeExercise(int id, bool closed) {
    if (_setsByExercise[id]?.isNotEmpty != true) return;
    if (closed) {
      _closedExercises.add(id);
      _controlledExercises.remove(id);
    } else {
      _closedExercises.remove(id);
    }
    persistPlan();
    notifyListeners();
  }

  void confirmControlled(int id, bool confirmed) {
    if (_setsByExercise[id]?.isNotEmpty != true || closed(id)) return;
    if (confirmed) {
      _controlledExercises.add(id);
    } else {
      _controlledExercises.remove(id);
    }
    persistPlan();
    notifyListeners();
  }

  // An early finish or feedback only applies to the exact sets reviewed.
  void _invalidateSetReview(int id) {
    _lastSetSecond.remove(id);
    final wasClosed = _closedExercises.remove(id);
    if (_controlledExercises.remove(id) || wasClosed) persistPlan();
  }

  Timer? _ticker;
  final ValueNotifier<int> elapsedSeconds = ValueNotifier<int>(0);

  bool get isActive => _workout != null && _startedAt != null;
  bool get isPaused => _isPaused;
  Workout? get workout => _workout;
  List<Exercise> get exercises => _exercises;
  Map<int, List<Map<String, String>>> get setsByExercise => _setsByExercise;
  int? get sessionId => _sessionId;
  int? get profileId => _profileId;
  int? get workoutVariantId => _workoutVariantId;
  String? get activitySessionId => _activitySessionId;
  Object? get persistenceError => _persistenceError;
  bool get hasPendingWrites => _pendingWrites.isNotEmpty || _drainingWrites;
  Map<int, int> get groupVariantSelections =>
      Map.unmodifiable(_groupVariantSelections);
  Map<int, int> get slotExerciseSelections =>
      Map.unmodifiable(_slotExerciseSelections);
  List<WorkoutSessionPlanGroup> get sessionPlanGroups =>
      List.unmodifiable(_sessionPlanGroups);
  List<Exercise> get planExercisePool => List.unmodifiable(_planExercisePool);
  Set<int> get enabledOptionalSlotIds =>
      Set.unmodifiable(_enabledOptionalSlotIds);

  Future<void> restorePersistedWorkout() async {
    if (isActive) return;
    final snapshot = await _activityRepository.latestActiveWorkout();
    if (snapshot == null) return;
    final workouts = await _loadWorkouts();
    Workout? workout;
    for (final candidate in workouts) {
      if (candidate.id == snapshot.localWorkoutId) {
        workout = candidate;
        break;
      }
    }
    if (workout == null) return;
    final allExercises = await _loadExercises();
    final exercisesById = {
      for (final exercise in allExercises) exercise.id: exercise,
    };
    final itemIds = <int, String>{};
    final itemToExercise = <String, int>{};
    final exercises = <Exercise>[];
    for (final row in snapshot.items) {
      final localId = int.tryParse(row['source_local_id'] as String? ?? '');
      final itemId = row['id'] as String;
      final exercise = localId == null ? null : exercisesById[localId];
      if (localId == null || exercise == null) continue;
      final order = snapshot.selection['exercises'] as List?;
      if (order == null || order.contains(localId)) exercises.add(exercise);
      itemIds[localId] = itemId;
      itemToExercise[itemId] = localId;
    }
    final order = snapshot.selection['exercises'] as List?;
    if (order != null) {
      exercises.sort(
        (a, b) => order.indexOf(a.id).compareTo(order.indexOf(b.id)),
      );
    }
    Map<int, int> decodeSelections(String key) => {
      for (final entry in (snapshot.selection[key] as Map? ?? {}).entries)
        int.parse(entry.key as String): entry.value as int,
    };
    start(
      workout: workout.copyWith(name: snapshot.nameSnapshot ?? workout.name),
      exercises: exercises,
      activitySessionId: snapshot.sessionId,
      sessionId: snapshot.selection['legacySessionId'] as int?,
      activityItemIds: itemIds,
      profileId:
          snapshot.profileId?.startsWith('legacy-profile:') == true
              ? int.tryParse(snapshot.profileId!.split(':').last)
              : null,
      startedAt: snapshot.startedAt,
      planExercisePool: allExercises,
      canonicalProfileId: snapshot.profileId,
      canonicalSetupId: snapshot.setupId,
      sessionPlanGroups: snapshot.groups,
      workoutVariantId: snapshot.selection['legacyVariantId'] as int?,
      groupSelections: decodeSelections('groups'),
      slotSelections: decodeSelections('slots'),
      enabledOptionalSlotIds: Set<int>.from(
        snapshot.selection['optional'] as List? ?? [],
      ),
    );

    final valuesByEffort = <String, Map<String, String>>{};
    final effortExercise = <String, int>{};
    final effortOrder = <String, int>{};
    for (final row in snapshot.efforts) {
      final effortId = row['id'] as String;
      final exerciseId = itemToExercise[row['activity_item_id'] as String];
      if (exerciseId == null) continue;
      effortExercise[effortId] = exerciseId;
      effortOrder[effortId] = (row['sort_order'] as num).toInt();
      final metric = row['metric_code'] as String?;
      final value = row['entered_value'] as num?;
      if (metric == null || value == null) continue;
      final key = switch (metric) {
        'repetitions' => 'reps',
        'weight' => 'weight',
        'duration' => 'duration',
        'distance' => 'distance',
        _ => null,
      };
      if (key != null) {
        valuesByEffort.putIfAbsent(effortId, () => {})[key] = _formatNumber(
          value,
        );
      }
    }
    final effortIds =
        effortExercise.keys.toList()..sort(
          (a, b) => (effortOrder[a] ?? 0).compareTo(effortOrder[b] ?? 0),
        );
    for (final effortId in effortIds) {
      final exerciseId = effortExercise[effortId]!;
      _setsByExercise
          .putIfAbsent(exerciseId, () => [])
          .add(valuesByEffort[effortId] ?? <String, String>{});
      _effortIdsByExercise.putIfAbsent(exerciseId, () => []).add(effortId);
    }
    _closedExercises.addAll(
      (snapshot.selection['closedExercises'] as List? ?? []).whereType<int>(),
    );
    _controlledExercises.addAll(
      (snapshot.selection['controlledExercises'] as List? ?? [])
          .whereType<int>(),
    );
    notifyListeners();
  }

  static String _formatNumber(num value) =>
      value == value.roundToDouble() ? '${value.toInt()}' : '$value';

  /// Startet eine neue Session (überschreibt ggf. die alte nach Rückfrage durch UI).
  void start({
    required Workout workout,
    required List<Exercise> exercises,
    int? sessionId,
    int? profileId,
    int? workoutVariantId,
    Map<int, int> groupSelections = const {},
    Map<int, int> slotSelections = const {},
    List<WorkoutSessionPlanGroup> sessionPlanGroups = const [],
    List<Exercise> planExercisePool = const [],
    Set<int> enabledOptionalSlotIds = const {},
    String? activitySessionId,
    Map<int, String> activityItemIds = const {},
    DateTime? startedAt,
    String? canonicalProfileId,
    String? canonicalSetupId,
  }) {
    _workout = workout;
    _exercises = List<Exercise>.from(exercises);
    _startedAt = startedAt ?? DateTime.now();
    _sessionStart = _startedAt;
    _extraElapsed = 0;
    _isPaused = false;
    _pausedAt = null;
    _closedExercises.clear();
    _controlledExercises.clear();
    _lastSetSecond.clear();
    _setsByExercise.clear();
    _sessionId = sessionId;
    _profileId = profileId;
    _workoutVariantId = workoutVariantId;
    _activitySessionId = activitySessionId;
    this.canonicalProfileId = canonicalProfileId;
    this.canonicalSetupId = canonicalSetupId;
    _activityItemIds
      ..clear()
      ..addAll(activityItemIds);
    _effortIdsByExercise.clear();
    _pendingWrites.clear();
    _persistenceError = null;
    _groupVariantSelections
      ..clear()
      ..addAll(groupSelections);
    _slotExerciseSelections
      ..clear()
      ..addAll(slotSelections);
    _sessionPlanGroups = List<WorkoutSessionPlanGroup>.from(sessionPlanGroups);
    _planExercisePool = List<Exercise>.from(planExercisePool);
    _enabledOptionalSlotIds = Set<int>.from(enabledOptionalSlotIds);

    _startTicker();
    _notifyElapsed();
    notifyListeners();
  }

  /// Fügt (oder ersetzt) während einer aktiven Session eine Übungs-Liste hinzu.
  void updateExercises(List<Exercise> exercises) {
    _exercises = List<Exercise>.from(exercises);
    _planExercisePool =
        {
          for (final e in [..._planExercisePool, ...exercises]) e.id: e,
        }.values.toList();
    persistPlan();
    notifyListeners();
  }

  Future<void> ensurePersistedExercise(Exercise exercise) async {
    final sessionId = _activitySessionId;
    if (sessionId == null || _activityItemIds.containsKey(exercise.id)) return;
    final itemId = await _activityRepository.addActivityItem(
      sessionId: sessionId,
      displayNameSnapshot:
          exercise.alias?.trim().isNotEmpty == true
              ? exercise.alias!.trim()
              : exercise.name,
      catalogIdSnapshot: exercise.catalogId,
      sourceLocalId: '${exercise.id}',
      sortOrder: _activityItemIds.length,
    );
    if (_disposed || _activitySessionId != sessionId) return;
    _activityItemIds[exercise.id] = itemId;
    persistPlan();
  }

  void selectGroupVariant(int workoutGroupId, int groupVariantId) {
    _groupVariantSelections[workoutGroupId] = groupVariantId;
    persistPlan();
    notifyListeners();
  }

  void selectSlotExercise(int workoutSlotId, int exerciseId) {
    _slotExerciseSelections[workoutSlotId] = exerciseId;
    persistPlan();
    notifyListeners();
  }

  void setEnabledOptionalSlotIds(Set<int> value) {
    _enabledOptionalSlotIds = Set<int>.from(value);
    persistPlan();
    notifyListeners();
  }

  void addSet(int exerciseId, Map<String, String> entry) {
    _invalidateSetReview(exerciseId);
    _lastSetSecond[exerciseId] = elapsedTotalSeconds;
    _setsByExercise.putIfAbsent(exerciseId, () => []);
    _setsByExercise[exerciseId]!.add(Map<String, String>.from(entry));
    final effortId = UuidV4.generate();
    _effortIdsByExercise.putIfAbsent(exerciseId, () => []).add(effortId);
    _enqueueEffortWrite(exerciseId, effortId, entry);
    notifyListeners();
  }

  Map<String, Object?> get selectionSnapshot => {
    if (_workoutVariantId != null) 'legacyVariantId': _workoutVariantId,
    if (_sessionId != null) 'legacySessionId': _sessionId,
    if (_closedExercises.isNotEmpty)
      'closedExercises': _closedExercises.toList(),
    if (_controlledExercises.isNotEmpty)
      'controlledExercises': _controlledExercises.toList(),
    'exercises': _exercises.map((e) => e.id).toList(),
    'groups': {
      for (final e in _groupVariantSelections.entries) '${e.key}': e.value,
    },
    'slots': {
      for (final e in _slotExerciseSelections.entries) '${e.key}': e.value,
    },
    'optional': _enabledOptionalSlotIds.toList(),
  };

  void persistPlan() {
    final id = _activitySessionId;
    if (id == null) return;
    final snapshot = selectionSnapshot;
    final groups = List<WorkoutSessionPlanGroup>.from(_sessionPlanGroups);
    _pendingWrites.add(
      () => _activityRepository.savePlanSnapshot(
        sessionId: id,
        groups: groups,
        selection: snapshot,
      ),
    );
    _startDrain();
  }

  /// Aktualisiert den zuletzt erfassten Satz für eine Übung,
  /// oder fügt einen neuen hinzu, falls noch keiner existiert.
  void updateLastSet(int exerciseId, Map<String, String> entry) {
    final list = _setsByExercise[exerciseId];
    if (list != null && list.isNotEmpty) {
      _invalidateSetReview(exerciseId);
      list[list.length - 1] = Map<String, String>.from(entry);
      final effortIds = _effortIdsByExercise.putIfAbsent(exerciseId, () => []);
      final effortId =
          effortIds.isNotEmpty ? effortIds.last : UuidV4.generate();
      if (effortIds.isEmpty) effortIds.add(effortId);
      _enqueueEffortWrite(exerciseId, effortId, entry);
    } else {
      addSet(exerciseId, entry);
      return;
    }
    notifyListeners();
  }

  void removeLastSet(int exerciseId) {
    final list = _setsByExercise[exerciseId];
    if (list != null && list.isNotEmpty) {
      _invalidateSetReview(exerciseId);
      list.removeLast();
      final ids = _effortIdsByExercise[exerciseId];
      if (ids != null && ids.isNotEmpty) {
        _enqueueEffortDelete(ids.removeLast());
      }
      notifyListeners();
    }
  }

  void removeSetAt(int exerciseId, int index) {
    final list = _setsByExercise[exerciseId];
    if (list != null && index >= 0 && index < list.length) {
      _invalidateSetReview(exerciseId);
      list.removeAt(index);
      final ids = _effortIdsByExercise[exerciseId];
      if (ids != null && index < ids.length) {
        _enqueueEffortDelete(ids.removeAt(index));
      }
      notifyListeners();
    }
  }

  void _enqueueEffortWrite(
    int exerciseId,
    String effortId,
    Map<String, String> values,
  ) {
    final sessionId = _activitySessionId;
    final itemId = _activityItemIds[exerciseId];
    if (sessionId == null || itemId == null) return;
    final snapshot = Map<String, String>.from(values);
    final order = _effortIdsByExercise[exerciseId]?.indexOf(effortId) ?? 0;
    _pendingWrites.add(
      () => _activityRepository.putEffort(
        effortId: effortId,
        sessionId: sessionId,
        activityItemId: itemId,
        sortOrder: order,
        metrics: _metricsFromEntry(snapshot),
      ),
    );
    _startDrain();
  }

  void _enqueueEffortDelete(String effortId) {
    if (_activitySessionId == null) return;
    _pendingWrites.add(() => _activityRepository.removeEffort(effortId));
    _startDrain();
  }

  static List<ActivityMetricInput> _metricsFromEntry(
    Map<String, String> entry,
  ) {
    final metrics = <ActivityMetricInput>[];
    void add(String key, String code, double multiplier, String unit) {
      final value = double.tryParse(entry[key]?.replaceAll(',', '.') ?? '');
      if (value == null) return;
      metrics.add(
        ActivityMetricInput(
          metricCode: code,
          canonicalValue: value * multiplier,
          enteredValue: value,
          enteredUnitCode: unit,
        ),
      );
    }

    add('reps', 'repetitions', 1, 'count');
    add('weight', 'weight', 1, 'kg');
    add('duration', 'duration', 1, 'second');
    add('distance', 'distance', 1000, 'kilometer');
    return metrics;
  }

  void _startDrain() {
    if (_drainingWrites || _persistenceError != null) return;
    _drainingWrites = true;
    _drainCompleter = Completer<void>();
    unawaited(_drainWrites());
  }

  Future<void> _drainWrites() async {
    while (_pendingWrites.isNotEmpty) {
      // Discarding a session can replace the queue while SQLite is busy.
      // Only acknowledge the exact write that finished.
      final write = _pendingWrites.first;
      bool stillPending() =>
          _pendingWrites.isNotEmpty && identical(write, _pendingWrites.first);
      try {
        await write();
        if (stillPending()) _pendingWrites.removeAt(0);
      } catch (error) {
        if (!stillPending()) continue;
        _persistenceError = error;
        break;
      }
    }
    _drainingWrites = false;
    _drainCompleter?.complete();
    _drainCompleter = null;
    if (!_disposed) notifyListeners();
  }

  Future<void> retryPendingWrites() async {
    _persistenceError = null;
    _startDrain();
    await flushPendingWrites();
  }

  Future<void> flushPendingWrites() async {
    if (_persistenceError != null) throw _persistenceError!;
    if (_pendingWrites.isNotEmpty && !_drainingWrites) _startDrain();
    await _drainCompleter?.future;
    if (_persistenceError != null) throw _persistenceError!;
  }

  Future<void> completePersistedSession({
    Map<String, Object?>? completion,
    WorkoutEntry? entry,
  }) async {
    final sessionId = _activitySessionId;
    if (entry != null && sessionId == null) throw StateError('session_changed');
    if (sessionId == null) return;
    if (_persistenceError != null) {
      await retryPendingWrites();
    } else {
      await flushPendingWrites();
    }
    if (sessionId != _activitySessionId) throw StateError('session_changed');
    if (completion == null && entry == null) {
      await _activityRepository.completeSession(sessionId);
    } else {
      await _activityRepository.finishWorkout(
        sessionId,
        completion: completion,
        entry: entry,
      );
    }
  }

  void pause() {
    if (!isActive || _isPaused) return;
    _isPaused = true;
    _pausedAt = DateTime.now();
    _ticker?.cancel();
    _ticker = null;
    notifyListeners();
  }

  void resume() {
    if (!isActive || !_isPaused || _pausedAt == null) return;
    _extraElapsed += _pausedAt!.difference(_startedAt!).inSeconds;
    _startedAt = DateTime.now();
    _isPaused = false;
    _pausedAt = null;
    _startTicker();
    notifyListeners();
  }

  int get elapsedTotalSeconds {
    if (_startedAt == null) return 0;
    if (_isPaused && _pausedAt != null) {
      return _pausedAt!.difference(_startedAt!).inSeconds + _extraElapsed;
    }
    return DateTime.now().difference(_startedAt!).inSeconds + _extraElapsed;
  }

  void _startTicker() {
    _ticker?.cancel();
    _ticker = Timer.periodic(
      const Duration(seconds: 1),
      (_) => _notifyElapsed(),
    );
  }

  void _notifyElapsed() {
    elapsedSeconds.value = elapsedTotalSeconds;
  }

  /// Beendet die Session im Speicher, ohne zu persistieren (UI entscheidet was kommt).
  void clear() {
    final persistedSessionId = _activitySessionId;
    if (persistedSessionId != null) {
      unawaited(_activityRepository.discardSession(persistedSessionId));
    }
    _clearMemory();
  }

  /// Clears UI state after a successful persisted completion without marking
  /// the already completed canonical session as discarded.
  void clearCompleted() => _clearMemory();

  void _clearMemory() {
    _ticker?.cancel();
    _ticker = null;
    _workout = null;
    _exercises = const [];
    _startedAt = null;
    _sessionStart = null;
    _extraElapsed = 0;
    _isPaused = false;
    _pausedAt = null;
    _closedExercises.clear();
    _controlledExercises.clear();
    _lastSetSecond.clear();
    _setsByExercise.clear();
    _sessionId = null;
    _profileId = null;
    _workoutVariantId = null;
    _activitySessionId = null;
    canonicalSetupId = null;
    canonicalProfileId = null;
    _activityItemIds.clear();
    _effortIdsByExercise.clear();
    _pendingWrites.clear();
    _persistenceError = null;
    _groupVariantSelections.clear();
    _slotExerciseSelections.clear();
    _sessionPlanGroups = const [];
    _planExercisePool = const [];
    _enabledOptionalSlotIds = <int>{};
    elapsedSeconds.value = 0;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _ticker?.cancel();
    elapsedSeconds.dispose();
    super.dispose();
  }
}
