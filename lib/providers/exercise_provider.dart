import 'package:flutter/material.dart';

import '../models/exercise.dart';
import '../services/exercise_database.dart';
import '../services/catalog_repository.dart';
import '../services/app_database.dart';
import '../models/catalog_exercise.dart';

class ExerciseProvider extends ChangeNotifier {
  List<Exercise> _exercises = [];
  bool _isLoading = false;
  bool _loaded = false;
  List<DuplicateSuggestion> openDuplicates = const [];
  Object? duplicateError;
  int _duplicateRevision = 0;
  bool _disposed = false;

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  Future<void> refreshDuplicates() async {
    final revision = ++_duplicateRevision;
    try {
      final catalog = CatalogRepository.instance;
      if (!catalog.isLoaded) return;
      await ExerciseDatabase.instance.refreshDuplicateSuggestions({
        for (final item in catalog.definitions)
          item.id: [
            catalog.content(item.id, 'de')!.name,
            catalog.content(item.id, 'en')!.name,
            ...item.aliases,
            ...catalog.content(item.id, 'de')!.searchTerms,
            ...catalog.content(item.id, 'en')!.searchTerms,
          ],
      });
      final values = await duplicateSuggestions();
      if (revision != _duplicateRevision) return;
      openDuplicates = List.unmodifiable(values);
      duplicateError = null;
    } catch (error) {
      if (revision != _duplicateRevision) return;
      duplicateError = error;
    } finally {
      if (revision == _duplicateRevision) notifyListeners();
    }
  }

  List<Exercise> get exercises => _exercises;
  bool get isLoading => _isLoading;
  bool get loaded => _loaded;

  Future<void> loadExercises() async {
    _isLoading = true;
    notifyListeners();
    try {
      final exercises = await ExerciseDatabase.instance.getAllExercises();
      final aliasMap = await ExerciseDatabase.instance.getAllMergeAliases();
      _exercises =
          exercises.map((e) {
            final aliases = aliasMap[e.id];
            return aliases != null ? e.copyWith(mergedAliases: aliases) : e;
          }).toList();
      final catalog = CatalogRepository.instance;
      if (await catalog.load()) {
        await AppDatabase.instance.setCatalogVersion(
          catalog.catalogVersion ?? 'unknown',
        );
        await refreshDuplicates();
      }
      _loaded = true;
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  Future<String> addOrUpdateExercise({
    String? id,
    required String name,
    String description = '',
    required bool trackSets,
    required bool trackReps,
    required bool trackWeight,
    required bool trackDuration,
    bool trackDistance = false,
    Map<String, String>? defaultValues,
    Map<String, String>? lastValues,
    Map<String, String>? units,
    int? icon,
    String? goal,
    String? standardKey,
    bool? isNameCustom,
    String? catalogId,
    String? alias,
    String notes = '',
    List<String>? goalCodes,
    List<String>? imagePaths,
  }) async {
    final exerciseId = await ExerciseDatabase.instance.addOrUpdateExercise(
      id: id,
      name: name,
      description: description,
      trackSets: trackSets,
      trackReps: trackReps,
      trackWeight: trackWeight,
      trackDuration: trackDuration,
      trackDistance: trackDistance,
      defaultValues: defaultValues,
      lastValues: lastValues,
      units: units,
      icon: icon,
      goal: goal,
      standardKey: standardKey,
      isNameCustom: isNameCustom,
      catalogId: catalogId,
      alias: alias,
      notes: notes,
      goalCodes: goalCodes,
      imagePaths: imagePaths,
    );

    final newExercise = Exercise(
      id: exerciseId,
      name: name,
      description: description,
      trackSets: trackSets,
      trackReps: trackReps,
      trackWeight: trackWeight,
      trackDuration: trackDuration,
      trackDistance: trackDistance,
      defaultValues: defaultValues ?? const {},
      lastValues: lastValues ?? const {},
      units: units ?? const {},
      icon: icon,
      goal: goal,
      standardKey: standardKey,
      catalogId: catalogId,
      alias: alias,
      notes: notes,
      goalCodes: goalCodes ?? const [],
      imagePaths: imagePaths ?? const [],
      isNameCustom: isNameCustom ?? true,
    );

    final idx = _exercises.indexWhere((e) => e.id == exerciseId);
    if (idx >= 0) {
      _exercises[idx] = newExercise;
    } else {
      _exercises.add(newExercise);
      _exercises.sort(
        (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
      );
    }
    notifyListeners();

    // Only personal exercises are candidates for the static catalog match.
    // Inserting catalog rows does not change any candidate or catalog label.
    if (catalogId == null || id != null) await refreshDuplicates();
    return exerciseId;
  }

  /// Materializes a catalog item only when the user actually selects it for
  /// tracking. The bundled items are never seeded into SQLite.
  Future<String> addCatalogExercise(LocalizedCatalogExercise item) async {
    final existing = await ExerciseDatabase.instance.activateCatalogExercise(
      item.definition.id,
    );
    if (existing != null) {
      if (!_exercises.any((e) => e.id == existing)) await loadExercises();
      return existing;
    }
    final tracking = item.definition.tracking;
    return addOrUpdateExercise(
      name: item.content.name,
      description: item.content.description,
      trackSets: tracking.sets,
      trackReps: tracking.reps,
      trackWeight: tracking.weight,
      trackDuration: tracking.duration,
      trackDistance: tracking.distance,
      goal:
          item.definition.goalCodes.isEmpty
              ? null
              : item.definition.goalCodes.first,
      goalCodes: item.definition.goalCodes,
      catalogId: item.definition.id,
      isNameCustom: false,
    );
  }

  Future<List<DuplicateSuggestion>> duplicateSuggestions() =>
      ExerciseDatabase.instance.getOpenDuplicateSuggestions();

  Future<void> dismissDuplicateSuggestion(String id) async {
    await ExerciseDatabase.instance.setDuplicateSuggestionStatus(
      id,
      'dismissed',
    );
    await refreshDuplicates();
  }

  Future<void> acceptCatalogDuplicateSuggestion(
    DuplicateSuggestion suggestion,
  ) async {
    final catalogId = suggestion.targetCatalogId;
    if (catalogId == null) return;
    final item = CatalogRepository.instance.localized(catalogId, 'en');
    if (item == null) return;
    final targetId = await addCatalogExercise(item);
    await ExerciseDatabase.instance.mergeExercises(
      suggestion.sourceExerciseId,
      targetId,
    );
    await ExerciseDatabase.instance.setDuplicateSuggestionStatus(
      suggestion.id,
      'accepted',
    );
    await loadExercises();
  }

  /// Last Values nach einer Session setzen (für Prefill im nächsten Dialog)
  Future<void> updateLastValues(
    String exerciseId,
    Map<String, String> lastValues,
  ) async {
    await ExerciseDatabase.instance.updateLastValues(exerciseId, lastValues);
    final idx = _exercises.indexWhere((x) => x.id == exerciseId);
    if (idx >= 0) {
      _exercises[idx] = _exercises[idx].copyWith(
        lastValues: Map<String, String>.from(lastValues),
      );
      notifyListeners();
    }
  }

  Future<void> deleteExercise(String exerciseId) async {
    await ExerciseDatabase.instance.deleteExercise(exerciseId);
    _exercises.removeWhere((x) => x.id == exerciseId);
    notifyListeners();
    await refreshDuplicates();
  }

  /// Redirects future workouts without rewriting their slots or past entries.
  Future<void> mergeExercise(String sourceId, String targetId) async {
    final sourceName = _exercises.firstWhere((e) => e.id == sourceId).name;
    await ExerciseDatabase.instance.mergeExercises(sourceId, targetId);
    _exercises.removeWhere((e) => e.id == sourceId);
    final targetIdx = _exercises.indexWhere((e) => e.id == targetId);
    if (targetIdx >= 0) {
      final target = _exercises[targetIdx];
      _exercises[targetIdx] = target.copyWith(
        mergedAliases: [...target.mergedAliases, sourceName],
      );
    }
    notifyListeners();
    await refreshDuplicates();
  }

  /// Zählt Fortschrittseinträge für eine Übung (für Merge-Bestätigung).
  Future<int> countEntriesForExercise(String exerciseId) async {
    return ExerciseDatabase.instance.countEntriesForExercise(exerciseId);
  }

  /// Gibt vollständige Merge-History-Einträge zurück.
  Future<List<Map<String, dynamic>>> getMergeHistoryFull(String exerciseId) =>
      ExerciseDatabase.instance.getMergeHistoryFull(exerciseId);

  Future<List<Map<String, dynamic>>> activeRedirectsForTarget(
    String exerciseId,
  ) => ExerciseDatabase.instance.getActiveRedirectsForTarget(exerciseId);

  Future<void> undoMerge(String redirectId) async {
    await ExerciseDatabase.instance.undoMerge(redirectId);
    await loadExercises();
  }

  /// Entfernt einen Merge-History-Eintrag.
  Future<void> deleteMergeHistoryEntry(String id) =>
      ExerciseDatabase.instance.deleteMergeHistoryEntry(id);
}
