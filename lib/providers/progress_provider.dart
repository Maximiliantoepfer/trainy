import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';

import '../models/workout_entry.dart';
import '../utils/uuid_v4.dart';
import '../models/training_program.dart';
import '../models/pinned_chart.dart';
import '../services/workout_entry_database.dart';
import '../services/settings_database.dart';
import '../services/pinned_chart_database.dart';
import '../repositories/cardio_repository.dart';
import '../repositories/training_program_repository.dart';
import '../models/cardio_recording.dart';
import 'cardio_provider.dart';
import 'training_program_provider.dart';

/// Provider für den Progress-Screen (Laden/Speichern von Sessions).
class ProgressProvider extends ChangeNotifier {
  ProgressProvider({CardioProvider? cardio, TrainingProgramProvider? programs})
    : _cardio = cardio,
      _programs = programs {
    _cardioSessions = cardio?.history ?? const [];
    _cardio?.addListener(_updateCardio);
    _programs?.addListener(_updatePlan);
    if (_programs != null) _updatePlan();
  }

  final TrainingProgramProvider? _programs;
  int _planRevision = 0;
  bool _hasStoredWorkouts = false;
  bool get hasActivity =>
      _hasStoredWorkouts || entries.isNotEmpty || cardioSessions.isNotEmpty;

  void _updatePlan() {
    unawaited(
      _readPlan().then(
        (_) => notifyListeners(),
        onError: (Object error) {
          // Background refresh should never invalidate an already saved session.
          debugPrint('Progress refresh failed: $error');
        },
      ),
    );
  }

  Future<void> _readPlan() async {
    final generation = ++_planRevision;
    final plans = _programs?.repository ?? TrainingProgramRepository();
    TrainingProgram? active = _programs?.active;
    if (_programs == null) {
      final id = await plans.activeId();
      active = (await plans.plans()).where((p) => p.id == id).firstOrNull;
    }
    if (_disposed || generation != _planRevision) return;
    if (active == null) {
      _planWeek = null;
      _datedPlanEntries = null;
      if (_programs != null && _entriesRequest == 0) {
        final saved = await WorkoutEntryDatabase.instance.hasEntries();
        if (generation == _planRevision && _entriesRequest == 0) {
          _hasStoredWorkouts = saved;
        }
      }
      return;
    }
    final now = DateTime.now();
    final monday = DateTime(now.year, now.month, now.day - now.weekday + 1);
    final entries = await plans.entries(
      active,
      DateTime(now.year - 1, now.month, now.day),
      DateTime(monday.year, monday.month, monday.day + 7),
    );
    if (_disposed || generation != _planRevision) return;
    final week = entries.where((e) => !e.date.isBefore(monday)).toList();
    // Keep personal targets intact when the active plan is later paused.
    _planWeek = (
      days: week.map((e) => e.date.weekday).toSet(),
      goal: week.length,
    );
    _datedPlanEntries = entries;
  }

  final CardioProvider? _cardio;
  List<WorkoutEntry> _entries = const [];
  List<Map<String, Object?>> _cardioSessions = const [];
  List<(DateTime, double)>? _cardioDurations;
  List<Map<String, Object?>> get cardioSessions => _cardioSessions;
  int _revision = 0;
  int get revision => _revision;
  int _entriesRequest = 0;
  bool _disposed = false;

  // The recorder publishes a new immutable history snapshot on save/import.
  // Ignore live GPS ticks and refresh a kept-alive tab even at equal row counts.
  void _updateCardio() {
    final sessions = _cardio?.history;
    if (sessions == null || identical(sessions, _cardioSessions)) return;
    _cardioSessions = sessions;
    _cardioDurations = null;
    _revision++;
    if (_programs?.active != null) _updatePlan();
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _cardio?.removeListener(_updateCardio);
    _programs?.removeListener(_updatePlan);
    super.dispose();
  }

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  List<(DateTime, double)> get cardioDurations =>
      _cardioDurations ??= _cardioSessions
          .map(
            (s) => (
              DateTime.fromMillisecondsSinceEpoch(s['started_at_utc'] as int),
              (CardioRecording.display(s)['activeSeconds'] as num? ?? 0)
                  .toDouble(),
            ),
          )
          .toList(growable: false);

  List<PinnedChart> _pinnedCharts = [];
  List<String> _insightsOrder = [];
  int _weeklyGoal = 2;
  bool _isLoading = false;
  bool _isSaving = false;
  Set<int> _trainingDays = {};
  ({Set<int> days, int goal})? _planWeek;
  List<ProgramEntry>? _datedPlanEntries;

  List<WorkoutEntry> get entries => _entries;
  List<PinnedChart> get pinnedCharts => List.unmodifiable(_pinnedCharts);
  int get weeklyGoal => _planWeek?.goal ?? _weeklyGoal;
  bool get isLoading => _isLoading;
  bool get isSaving => _isSaving;
  Set<int> get trainingDays => _planWeek?.days ?? _trainingDays;

  /// Returns the effective insights widget order, validated against current pinned charts.
  List<String> get effectiveInsightsOrder {
    final pinnedIds = _pinnedCharts.map((pc) => 'pinned:${pc.id}').toSet();

    if (_insightsOrder.isEmpty) {
      return ['calendar', 'recommendation', ...pinnedIds, 'main_chart'];
    }

    final result = <String>[];
    for (final item in _insightsOrder.toSet()) {
      if (item.startsWith('pinned:')) {
        if (pinnedIds.contains(item)) result.add(item);
      } else {
        result.add(item);
      }
    }

    // Ensure fixed items are present
    if (!result.contains('calendar')) result.insert(0, 'calendar');
    if (!result.contains('recommendation')) {
      final calIdx = result.indexOf('calendar');
      result.insert(calIdx + 1, 'recommendation');
    }
    if (!result.contains('main_chart')) result.add('main_chart');

    // Add any new pinned charts not yet in the order
    final mainIdx = result.indexOf('main_chart');
    for (final pid in pinnedIds) {
      if (!result.contains(pid)) {
        result.insert(mainIdx, pid);
      }
    }

    return result;
  }

  /// Schedule-aware streak: counts consecutive training sessions fulfilled
  /// per week, going backwards. Rest days don't break the streak, and
  /// training on a rest day can compensate for a missed training day
  /// within the same week.
  int get currentStreak {
    if (_datedPlanEntries != null) {
      return datedPlanStreak(_datedPlanEntries!, DateTime.now());
    }
    final trainingDays = effectiveTrainingDays;
    if ((_entries.isEmpty && _cardioSessions.isEmpty) || trainingDays.isEmpty) {
      return 0;
    }

    final workoutDates = <DateTime>{};
    for (final item in cardioDurations) {
      final d = item.$1;
      workoutDates.add(DateTime(d.year, d.month, d.day));
    }
    for (final e in _entries) {
      final d = e.date;
      workoutDates.add(DateTime(d.year, d.month, d.day));
    }

    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final todayWeekday = today.weekday;
    final currentMonday = today.subtract(Duration(days: todayWeekday - 1));

    int streak = 0;

    for (int w = 0; w < 52; w++) {
      final weekStart = currentMonday.subtract(Duration(days: w * 7));

      final scheduledThisWeek = <DateTime>[];
      int workoutsThisWeek = 0;

      for (int d = 0; d < 7; d++) {
        final day = weekStart.add(Duration(days: d));
        if (day.isAfter(today)) break;

        // Grace: skip today if it's a training day not yet completed
        final isToday = day == today;
        if (isToday &&
            trainingDays.contains(todayWeekday) &&
            !workoutDates.contains(today)) {
          continue;
        }

        if (trainingDays.contains(day.weekday)) {
          scheduledThisWeek.add(day);
        }
        if (workoutDates.contains(day)) {
          workoutsThisWeek++;
        }
      }

      if (scheduledThisWeek.isEmpty) {
        if (w == 0) {
          continue; // current week may not have had a training day yet
        }
        break;
      }

      if (workoutsThisWeek >= scheduledThisWeek.length) {
        streak += scheduledThisWeek.length;
      } else {
        break;
      }
    }

    return streak;
  }

  /// Returns explicitly set training days, or a heuristic fallback based on weeklyGoal.
  Set<int> get effectiveTrainingDays {
    if (_planWeek != null || _trainingDays.isNotEmpty) return trainingDays;
    return _heuristicDays(_weeklyGoal);
  }

  static Set<int> _heuristicDays(int goal) {
    switch (goal.clamp(1, 7)) {
      case 1:
        return const {3};
      case 2:
        return const {2, 5};
      case 3:
        return const {1, 3, 5};
      case 4:
        return const {1, 2, 4, 5};
      case 5:
        return const {1, 2, 3, 4, 5};
      case 6:
        return const {1, 2, 3, 4, 5, 6};
      case 7:
        return const {1, 2, 3, 4, 5, 6, 7};
      default:
        return const {1, 3, 5};
    }
  }

  Future<void> loadData() async {
    _isLoading = true;
    notifyListeners();
    try {
      _weeklyGoal = await SettingsDatabase.instance.getWeeklyGoal();
      final tdStr = await SettingsDatabase.instance.getTrainingDays();
      _trainingDays =
          tdStr.isEmpty
              ? {}
              : tdStr
                  .split(',')
                  .map((s) => int.tryParse(s.trim()) ?? 0)
                  .where((d) => d >= 1 && d <= 7)
                  .toSet();
      await Future.wait([_readPlan(), _readEntries()]);
      _pinnedCharts = await PinnedChartDatabase.instance.getAll();
      final orderStr = await SettingsDatabase.instance.getInsightsOrder();
      _insightsOrder =
          orderStr.isEmpty
              ? []
              : orderStr.split(',').where((s) => s.isNotEmpty).toList();
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  Future<void> refreshEntries() async {
    await Future.wait([
      _readEntries(),
      if (_programs != null || _datedPlanEntries != null) _readPlan(),
    ]);
    notifyListeners();
  }

  Future<void> _readEntries() async {
    final request = ++_entriesRequest;
    final list = await WorkoutEntryDatabase.instance.getAggregatedEntries();
    final sessions =
        _cardio == null ? await CardioRepository().history() : null;
    if (_disposed || request != _entriesRequest) return;
    if (sessions != null) {
      _cardioSessions = sessions;
      _cardioDurations = null;
    }
    _hasStoredWorkouts = list.isNotEmpty;
    _entries = List.unmodifiable(list);
    _revision++;
  }

  /// Löscht einen Workout-Eintrag aus DB und In-Memory-Liste.
  Future<void> deleteEntry(WorkoutEntry entry) async {
    await WorkoutEntryDatabase.instance.deleteEntry(
      workoutId: entry.workoutId,
      sessionId: entry.sessionId,
      timestamp: entry.date.millisecondsSinceEpoch,
    );
    await refreshEntries();
  }

  Future<void> setWeeklyGoal(int value) async {
    _weeklyGoal = value;
    await SettingsDatabase.instance.setWeeklyGoal(value);
    notifyListeners();
  }

  Future<void> setTrainingDays(Set<int> days) async {
    _trainingDays = days;
    final str = (days.toList()..sort()).join(',');
    await SettingsDatabase.instance.setTrainingDays(str);
    // Sync weeklyGoal to match selected days count
    if (days.isNotEmpty) {
      _weeklyGoal = days.length;
      await SettingsDatabase.instance.setWeeklyGoal(days.length);
    }
    notifyListeners();
  }

  /// Prüft ob eine bestimmte Übung+Metrik-Kombination bereits gepinnt ist.
  bool isPinned(String exerciseId, String metric) => _pinnedCharts.any(
    (pc) => pc.exerciseId == exerciseId && pc.metric == metric,
  );

  final _pinRequests = <(String, String)>{};

  /// Pinnt eine Übung+Metrik-Kombination.
  Future<void> pinChart(String exerciseId, String metric) async {
    if (isPinned(exerciseId, metric) ||
        !_pinRequests.add((exerciseId, metric))) {
      return;
    }
    try {
      final chart = await PinnedChartDatabase.instance.add(exerciseId, metric);
      _pinnedCharts = [..._pinnedCharts, chart];
      // effectiveInsightsOrder already inserts missing pinned IDs before the
      // main chart. Inserting a second time creates duplicate reorderable keys.
      _insightsOrder = effectiveInsightsOrder;
      notifyListeners();
      await _persistInsightsOrder();
    } finally {
      _pinRequests.remove((exerciseId, metric));
    }
  }

  /// Entfernt einen gepinnten Chart.
  Future<void> unpinChart(String id) async {
    await PinnedChartDatabase.instance.remove(id);
    _pinnedCharts = _pinnedCharts.where((pc) => pc.id != id).toList();
    _insightsOrder =
        _insightsOrder.where((item) => item != 'pinned:$id').toList();
    notifyListeners();
    await _persistInsightsOrder();
  }

  /// Sortiert die Insights-Widgets um.
  Future<void> reorderInsights(int oldIndex, int newIndex) async {
    if (oldIndex < newIndex) newIndex--;
    final list = List<String>.from(effectiveInsightsOrder);
    final item = list.removeAt(oldIndex);
    list.insert(newIndex, item);
    _insightsOrder = list;
    notifyListeners();
    await _persistInsightsOrder();
  }

  Future<void> _persistInsightsOrder() async {
    await SettingsDatabase.instance.setInsightsOrder(_insightsOrder.join(','));
  }

  /// Speichert eine Workout-Session (aufgerufen vom `WorkoutRunScreen`).
  /// `setsByExercise`: exerciseId → Liste von Sets (Felder reps/weight/sets/duration als Strings).
  Future<void> saveWorkoutEntries({
    required String workoutId,
    required int durationSeconds,
    required Map<String, List<Map<String, String>>> setsByExercise,
    String? sessionId,
    DateTime? when,
    int? entryTimestamp,
    Future<void> Function(WorkoutEntry entry)? persist,
  }) async {
    _isSaving = true;
    notifyListeners();
    try {
      final date =
          entryTimestamp == null
              ? when ?? DateTime.now()
              : DateTime.fromMillisecondsSinceEpoch(entryTimestamp);

      // Aggregation: Per-Set-Modus (kein 'sets'-Key) oder alter Modus
      final Map<String, Map<String, dynamic>> results = {};
      for (final entry in setsByExercise.entries) {
        final String exerciseId = entry.key;
        final List<Map<String, String>> sets = entry.value;

        // Erkennung: hat irgendein Set den 'sets'-Key? → alter Modus
        final isOldMode = sets.any((s) => s.containsKey('sets'));

        int totalDuration = 0;
        int? lastReps;
        double? maxWeight;
        int? lastSets;
        double totalDistance = 0;

        final perSetList = <Map<String, dynamic>>[];

        for (final s in sets) {
          final repsStr = s['reps']?.trim();
          final weightStr = s['weight']?.trim();
          final setsStr = s['sets']?.trim();
          final durStr = s['duration']?.trim();

          final setMap = <String, dynamic>{};

          if (repsStr?.isNotEmpty == true) {
            final v = int.tryParse(repsStr!);
            if (v != null) {
              lastReps = v;
              setMap['reps'] = v;
            }
          }
          if (weightStr?.isNotEmpty == true) {
            final v = double.tryParse(weightStr!);
            if (v != null) {
              if (maxWeight == null || v > maxWeight) maxWeight = v;
              setMap['weight'] = v;
            }
          }
          if (setsStr?.isNotEmpty == true) {
            final v = int.tryParse(setsStr!);
            if (v != null) lastSets = v;
          }
          if (durStr?.isNotEmpty == true) {
            final v = int.tryParse(durStr!);
            if (v != null) {
              totalDuration += v;
              setMap['duration'] = v;
            }
          }
          final distStr = s['distance']?.trim();
          if (distStr?.isNotEmpty == true) {
            final v = double.tryParse(distStr!);
            if (v != null) {
              totalDistance += v;
              setMap['distance'] = v;
            }
          }

          if (setMap.isNotEmpty) perSetList.add(setMap);
        }

        final map = <String, dynamic>{};

        // Per-Set-Modus: perSet-Array + abgeleitete Aggregate
        if (!isOldMode && perSetList.isNotEmpty) {
          map['perSet'] = perSetList;
          map['sets'] = perSetList.length;
        }

        // Alter Modus: manueller 'sets'-Wert
        if (isOldMode && lastSets != null) {
          map['sets'] = lastSets;
        }

        if (lastReps != null) map['reps'] = lastReps;
        if (maxWeight != null) map['weight'] = maxWeight;
        if (totalDuration > 0) map['duration'] = totalDuration;
        if (totalDistance > 0) map['distance'] = totalDistance;

        results[exerciseId] = map;
      }

      // Ensure session duration is at least the sum of exercise durations
      int sumOfExerciseDurations = 0;
      for (final r in results.values) {
        final d = r['duration'];
        if (d is int) sumOfExerciseDurations += d;
      }
      final effectiveDuration = max(durationSeconds, sumOfExerciseDurations);

      final entry = WorkoutEntry(
        id: UuidV4.generate(),
        workoutId: workoutId,
        date: date,
        results: results,
        durationSeconds: effectiveDuration,
        sessionId: sessionId,
      );

      if (persist == null) {
        await WorkoutEntryDatabase.instance.insertEntry(
          entry,
          sessionDurationSeconds: effectiveDuration,
        );
      } else {
        // A live session commits its history and plan state together.
        await persist(entry);
      }
      await refreshEntries();
    } finally {
      _isSaving = false;
      notifyListeners();
    }
  }
}
