import 'dart:convert';
import 'package:sqflite/sqflite.dart';

import 'app_database.dart';
import '../models/exercise.dart';
import '../utils/uuid_v4.dart';
import '../repositories/workout_planning_repository.dart';

class ExerciseMergeConflict implements Exception {
  const ExerciseMergeConflict(this.workoutName);
  final String workoutName;
}

class ExerciseDatabase {
  static final ExerciseDatabase instance = ExerciseDatabase._init();
  ExerciseDatabase._init();

  Future<Database> get _db async => AppDatabase.instance.database;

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
    bool isArchived = false,
  }) async {
    Map<String, Object?>? existing;
    if (id != null) {
      final rows = await (await _db).query(
        'exercises',
        where: 'id = ?',
        whereArgs: [id],
        limit: 1,
      );
      if (rows.isNotEmpty) existing = rows.first;
    }
    final existingStandardKey = existing?['standardKey'] as String?;
    final existingName = existing?['name'] as String?;
    final exerciseId =
        id ??
        (catalogId == null
            ? UuidV4.generate()
            : await WorkoutPlanningRepository.catalogExerciseId(
              await _db,
              catalogId,
            ));
    final e = Exercise(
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
      standardKey: standardKey ?? existingStandardKey,
      catalogId: catalogId ?? existing?['catalogId'] as String?,
      alias: alias ?? existing?['alias'] as String?,
      notes: notes,
      goalCodes: _validatedGoals(goalCodes ?? _legacyGoalList(goal)),
      imagePaths: imagePaths ?? const [],
      isArchived: isArchived,
      isNameCustom:
          isNameCustom ??
          (existingStandardKey != null && existingName != name
              ? true
              : ((existing?['isNameCustom'] as num?)?.toInt() == 1)),
    );
    await upsertExercise(e);
    return exerciseId;
  }

  // ---- Kernmethoden ----

  Future<void> upsertExercise(Exercise e) async {
    final db = await _db;
    await db.transaction((txn) async {
      final values = <String, Object?>{
        'id': e.id,
        'name': e.name,
        'description': e.description,
        'trackedFields': jsonEncode({
          'sets': e.trackSets,
          'reps': e.trackReps,
          'weight': e.trackWeight,
          'duration': e.trackDuration,
          'distance': e.trackDistance,
        }),
        'defaultValues': jsonEncode(e.defaultValues),
        'lastValues': jsonEncode(e.lastValues),
        'units': jsonEncode(e.units),
        'icon': e.icon,
        'goal': e.goal,
        'standardKey': e.standardKey,
        'catalogId': e.catalogId,
        'origin': e.catalogId == null ? 'custom' : 'catalog',
        'alias': e.alias,
        'notes': e.notes,
        'isArchived': e.isArchived ? 1 : 0,
        'isNameCustom': e.isNameCustom ? 1 : 0,
      };
      // REPLACE deletes the old row and cascades decided duplicate suggestions
      // and history links. Updating in place preserves these references.
      final count = await txn.update(
        'exercises',
        values,
        where: 'id = ?',
        whereArgs: [e.id],
      );
      if (count == 0) await txn.insert('exercises', values);
      await txn.delete(
        'exercise_goal_labels',
        where: 'exerciseId = ?',
        whereArgs: [e.id],
      );
      final validatedGoals = _validatedGoals(e.goalCodes);
      for (var index = 0; index < validatedGoals.length; index++) {
        await txn.insert('exercise_goal_labels', {
          'exerciseId': e.id,
          'goalCode': validatedGoals[index],
          'position': index,
        });
      }
      await txn.delete(
        'exercise_images',
        where: 'exerciseId = ?',
        whereArgs: [e.id],
      );
      for (var index = 0; index < e.imagePaths.length; index++) {
        await txn.insert('exercise_images', {
          'id': UuidV4.generate(),
          'exerciseId': e.id,
          'relativePath': e.imagePaths[index],
          'isCover': index == 0 ? 1 : 0,
          'sort': index,
        });
      }
    });
  }

  Future<void> updateLastValues(
    String exerciseId,
    Map<String, String> lastValues,
  ) async {
    final db = await _db;
    await db.update(
      'exercises',
      {'lastValues': jsonEncode(lastValues)},
      where: 'id = ?',
      whereArgs: [exerciseId],
    );
  }

  Future<List<Exercise>> getAllExercises() async {
    final db = await _db;
    final rows = await db.query(
      'exercises',
      where: 'isArchived = 0',
      orderBy: 'name COLLATE NOCASE ASC',
    );
    final labelRows = await db.query('exercise_goal_labels');
    final labels = <String, List<String>>{};
    for (final row in labelRows) {
      labels
          .putIfAbsent(row['exerciseId'] as String, () => [])
          .add(row['goalCode'] as String);
    }
    final imageRows = await db.query('exercise_images', orderBy: 'sort ASC');
    final images = <String, List<String>>{};
    for (final row in imageRows) {
      images
          .putIfAbsent(row['exerciseId'] as String, () => [])
          .add(row['relativePath'] as String);
    }
    return rows.map((row) => _fromRow(row, labels, images)).toList();
  }

  /// Re-selecting an archived catalog exercise restores its identity and notes.
  /// A merge can only be undone explicitly, never by opening a template.
  Future<String?> activateCatalogExercise(String catalogId) async {
    final db = await _db;
    final rows = await db.query(
      'exercises',
      columns: ['id', 'isArchived'],
      where: 'catalogId = ?',
      whereArgs: [catalogId],
      orderBy: 'isArchived ASC',
      limit: 1,
    );
    if (rows.isEmpty) return null;
    final id = rows.single['id'] as String;
    if (rows.single['isArchived'] == 1) {
      final restored = await db.update(
        'exercises',
        {'isArchived': 0},
        where:
            'id = ? AND catalogId = ? AND NOT EXISTS ('
            'SELECT 1 FROM exercise_redirects WHERE sourceExerciseId = ? AND undoneAt IS NULL)',
        whereArgs: [id, catalogId, id],
      );
      if (restored != 1) throw StateError('Catalog exercise unavailable.');
    }
    return id;
  }

  Future<void> deleteExercise(String id) async {
    final db = await _db;
    await db.update(
      'exercises',
      {'isArchived': 1},
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  Future<void> refreshDuplicateSuggestions(
    Map<String, Iterable<String>> catalogNames,
  ) async {
    final db = await _db;
    final exercises = await getAllExercises();
    final catalogByName = <String, Set<String>>{};
    for (final entry in catalogNames.entries) {
      for (final name in entry.value) {
        final normalized = _normalizedName(name);
        if (normalized.isEmpty) continue;
        catalogByName.putIfAbsent(normalized, () => <String>{}).add(entry.key);
      }
    }
    final candidates = <String, String>{};
    for (final exercise in exercises.where((item) => item.catalogId == null)) {
      final matches = <String>{};
      for (final value in [exercise.name, exercise.alias]) {
        if (value == null || value.trim().isEmpty) continue;
        matches.addAll(
          catalogByName[_normalizedName(value)] ?? const <String>{},
        );
      }
      // An ambiguous label can describe different catalog exercises.  It is
      // safer to show no automatic proposal than to point at the wrong one.
      if (matches.length != 1) continue;
      final targetCatalogId = matches.single;
      candidates[exercise.id] = targetCatalogId;
    }
    await db.transaction((txn) async {
      final existing = await txn.query(
        'duplicate_suggestions',
        orderBy: "CASE WHEN status = 'open' THEN 1 ELSE 0 END, id",
      );
      final known = <(String, Object?)>{};
      for (final row in existing) {
        final source = row['sourceExerciseId'] as String;
        final target = row['targetCatalogId'];
        final key = (source, target);
        if (row['status'] == 'open' &&
            (candidates[source] != target || known.contains(key))) {
          await txn.delete(
            'duplicate_suggestions',
            where: 'id = ?',
            whereArgs: [row['id']],
          );
        } else {
          known.add(key);
        }
      }
      for (final entry in candidates.entries) {
        if (known.contains((entry.key, entry.value))) continue;
        await txn.insert('duplicate_suggestions', {
          'id': UuidV4.generate(),
          'sourceExerciseId': entry.key,
          'targetCatalogId': entry.value,
          'confidence': 'high',
          'status': 'open',
          'createdAt': DateTime.now().millisecondsSinceEpoch,
        });
      }
    });
  }

  Future<List<DuplicateSuggestion>> getOpenDuplicateSuggestions() async {
    final rows = await (await _db).query(
      'duplicate_suggestions',
      where: "status = 'open'",
      orderBy: 'createdAt DESC',
    );
    return rows
        .map(
          (row) => DuplicateSuggestion(
            id: row['id'] as String,
            sourceExerciseId: row['sourceExerciseId'] as String,
            targetExerciseId: row['targetExerciseId'] as String?,
            targetCatalogId: row['targetCatalogId'] as String?,
            confidence: row['confidence'] as String,
          ),
        )
        .toList();
  }

  Future<void> setDuplicateSuggestionStatus(String id, String status) async {
    await (await _db).update(
      'duplicate_suggestions',
      {'status': status},
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  // ---- Merge ----

  /// Zählt wie viele workout_entries für eine Übung existieren.
  Future<int> countEntriesForExercise(String exerciseId) async {
    final db = await _db;
    return Sqflite.firstIntValue(
          await db.rawQuery(
            'SELECT COUNT(*) FROM workout_entries WHERE exerciseId = ?',
            [exerciseId],
          ),
        ) ??
        0;
  }

  /// Lädt alle Merge-Aliase (sourceName → targetId) in einem Query.
  Future<Map<String, List<String>>> getAllMergeAliases() async {
    final db = await _db;
    final rows = await db.query(
      'merge_history',
      columns: ['targetId', 'sourceName'],
    );
    final map = <String, List<String>>{};
    for (final r in rows) {
      final targetId = r['targetId'] as String;
      final sourceName = r['sourceName'] as String;
      map.putIfAbsent(targetId, () => []).add(sourceName);
    }
    return map;
  }

  /// Gibt die vollständigen Merge-History-Einträge für [exerciseId] zurück.
  Future<List<Map<String, dynamic>>> getMergeHistoryFull(
    String exerciseId,
  ) async {
    final db = await _db;
    return db.query(
      'merge_history',
      where: 'targetId = ?',
      whereArgs: [exerciseId],
      orderBy: 'mergedAt DESC',
    );
  }

  Future<void> deleteMergeHistoryEntry(String id) async {
    await (await _db).delete('merge_history', where: 'id = ?', whereArgs: [id]);
  }

  /// Redirects a personal exercise to a target without touching completed
  /// entries. The source is archived and can be restored with [undoMerge].
  Future<void> mergeExercises(String sourceId, String targetId) async {
    final db = await _db;
    return db.transaction((txn) async {
      final sourceRows = await txn.query(
        'exercises',
        where: 'id = ?',
        whereArgs: [sourceId],
        limit: 1,
      );
      if (sourceRows.isEmpty) {
        throw StateError('Source exercise no longer exists.');
      }
      final conflict = await WorkoutPlanningRepository.mergeConflict(
        txn,
        sourceId,
        targetId,
      );
      if (conflict != null) throw ExerciseMergeConflict(conflict);
      final source = Map<String, Object?>.from(sourceRows.single);
      // Workout definitions and historical entries remain untouched. Active
      // redirects are resolved when a workout is loaded for its next run.
      final sourceName = source['name'] as String? ?? 'Unknown';
      final now = DateTime.now().millisecondsSinceEpoch;
      await txn.update(
        'exercises',
        {'isArchived': 1},
        where: 'id = ?',
        whereArgs: [sourceId],
      );
      await txn.insert('exercise_redirects', {
        'id': UuidV4.generate(),
        'sourceExerciseId': sourceId,
        'targetExerciseId': targetId,
        'sourceSnapshotJson': jsonEncode(source),
        'changedWorkoutMappingsJson': '[]',
        'createdAt': now,
      });
      await txn.insert('merge_history', {
        'id': UuidV4.generate(),
        'sourceName': sourceName,
        'targetId': targetId,
        'mergedAt': DateTime.now().toUtc().toIso8601String(),
      });
    });
  }

  Future<void> undoMerge(String redirectId) async {
    final db = await _db;
    await db.transaction((txn) async {
      final rows = await txn.query(
        'exercise_redirects',
        where: 'id = ? AND undoneAt IS NULL',
        whereArgs: [redirectId],
        limit: 1,
      );
      if (rows.isEmpty) return;
      final redirect = rows.single;
      final sourceId = redirect['sourceExerciseId'] as String;
      await txn.update(
        'exercises',
        {'isArchived': 0},
        where: 'id = ?',
        whereArgs: [sourceId],
      );
      await txn.update(
        'exercise_redirects',
        {'undoneAt': DateTime.now().millisecondsSinceEpoch},
        where: 'id = ?',
        whereArgs: [redirectId],
      );
    });
  }

  Future<List<Map<String, dynamic>>> getActiveRedirectsForTarget(
    String targetId,
  ) async {
    final rows = await (await _db).query(
      'exercise_redirects',
      where: 'targetExerciseId = ? AND undoneAt IS NULL',
      whereArgs: [targetId],
      orderBy: 'createdAt DESC',
    );
    return rows.map((row) => Map<String, dynamic>.from(row)).toList();
  }

  // ---- Helpers ----

  Exercise _fromRow(
    Map<String, Object?> r,
    Map<String, List<String>> labels,
    Map<String, List<String>> images,
  ) {
    Map<String, dynamic> parseMap(Object? v) {
      if (v == null) return {};
      try {
        final d = jsonDecode(v as String);
        if (d is Map) {
          return d.map((k, v) => MapEntry(k.toString(), v));
        }
        return {};
      } catch (_) {
        return {};
      }
    }

    final tracked = parseMap(r['trackedFields']);
    final defVals = parseMap(r['defaultValues']);
    final lastVals = parseMap(r['lastValues']);
    final units = parseMap(r['units']);

    bool tf(String key) => (tracked[key] ?? false) == true;

    Map<String, String> toStrMap(Map<String, dynamic> m) =>
        m.map((k, v) => MapEntry(k, v?.toString() ?? ''));

    final id = r['id'] as String;
    return Exercise(
      id: id,
      name: (r['name'] ?? '') as String,
      description: (r['description'] ?? '') as String,
      trackSets: tf('sets'),
      trackReps: tf('reps'),
      trackWeight: tf('weight'),
      trackDuration: tf('duration'),
      trackDistance: tf('distance'),
      defaultValues: toStrMap(defVals),
      lastValues: toStrMap(lastVals),
      units: toStrMap(units),
      icon: r['icon'] as int?,
      goal: r['goal'] as String?,
      standardKey: r['standardKey'] as String?,
      catalogId: r['catalogId'] as String?,
      alias: r['alias'] as String?,
      notes: r['notes'] as String? ?? '',
      goalCodes: labels[id] ?? _legacyGoalList(r['goal'] as String?),
      imagePaths: images[id] ?? const [],
      isArchived: ((r['isArchived'] as num?)?.toInt() ?? 0) == 1,
      isNameCustom: ((r['isNameCustom'] as num?)?.toInt() ?? 1) == 1,
    );
  }

  static List<String> _legacyGoalList(String? goal) {
    const allowed = {'strength', 'endurance', 'cardio', 'mobility'};
    return goal != null && allowed.contains(goal) ? [goal] : const [];
  }

  static List<String> _validatedGoals(Iterable<String> values) {
    const allowed = {'strength', 'endurance', 'cardio', 'mobility'};
    final result = <String>[];
    for (final value in values) {
      if (allowed.contains(value) && !result.contains(value)) result.add(value);
      if (result.length == 2) break;
    }
    if (result.isEmpty) return const ['strength'];
    const domains = {'strength', 'cardio', 'mobility'};
    if (!result.any(domains.contains)) {
      result.insert(0, 'cardio');
      if (result.length > 2) result.removeLast();
    }
    result.sort((a, b) {
      final ad = domains.contains(a);
      final bd = domains.contains(b);
      return ad == bd ? 0 : (ad ? -1 : 1);
    });
    return result;
  }

  static String _normalizedName(String value) => value
      .toLowerCase()
      .replaceAll('ä', 'a')
      .replaceAll('ö', 'o')
      .replaceAll('ü', 'u')
      .replaceAll('ß', 'ss')
      .replaceAll(RegExp(r'[^a-z0-9]+'), '');
}
