import 'dart:convert';
import 'package:sqflite/sqflite.dart';

import 'app_database.dart';
import '../models/workout_entry.dart';
import '../utils/uuid_v4.dart';

/// Persistiert Workout-Sessions.
/// Eine Session wird als mehrere Zeilen gespeichert – **eine Zeile pro Exercise**.
/// `valuesJson` enthält aggregierte Werte (z. B. letzte Wdh./Gewicht, Sets, Dauer).
class WorkoutEntryDatabase {
  static final WorkoutEntryDatabase instance = WorkoutEntryDatabase._init();
  WorkoutEntryDatabase._init();

  Future<Database> get _db async => AppDatabase.instance.database;

  /// Insert eine aggregierte Session: Eine Zeile pro Exercise.
  Future<void> insertEntry(
    WorkoutEntry entry, {
    required int sessionDurationSeconds,
    String? activitySessionId,
    Transaction? transaction,
  }) async {
    final db = transaction ?? await _db;
    final ts = entry.date.millisecondsSinceEpoch;

    final batch = db.batch();
    entry.results.forEach((exerciseId, values) {
      batch.insert('workout_entries', {
        'id': batch.length == 0 ? entry.id : UuidV4.generate(),
        'workoutId': entry.workoutId,
        'exerciseId': exerciseId,
        'timestamp': ts,
        'valuesJson': jsonEncode(values),
        'durationSeconds': sessionDurationSeconds, // Session-Dauer in Sek.
        'sessionId': activitySessionId ?? entry.sessionId,
      });
    });

    await batch.commit(noResult: true);
  }

  Future<bool> hasEntries() async {
    final db = await _db;
    return (await db.query(
      'workout_entries',
      columns: ['id'],
      limit: 1,
    )).isNotEmpty;
  }

  /// Aggregierte Einträge für den Progress-Screen.
  Future<List<WorkoutEntry>> getAggregatedEntries() async {
    final db = await _db;
    final rows = await db.query(
      'workout_entries',
      orderBy: 'timestamp DESC, rowid ASC',
    );

    if (rows.isEmpty) return const [];
    // New entries link directly to the activity. Use the timestamp only for
    // unlinked history, and only if a single snapshot matches that workout.
    final linkedIds =
        rows.map((r) => r['sessionId']).whereType<String>().toSet();
    final sessions = <(String, String), (String, bool)>{};
    final unlinked = <(String, int), (String, bool)?>{};
    for (final row in await db.query(
      'activity_sessions',
      columns: ['id', 'name_snapshot', 'source_local_id', 'selection_snapshot'],
      where:
          "source='manual' AND status='completed' AND source_local_id IS NOT NULL",
    )) {
      final workoutId = row['source_local_id'] as String;
      final values = _selection(row);
      final description = (
        row['name_snapshot'] as String,
        values['partial'] == true,
      );
      final id = row['id'] as String;
      if (linkedIds.contains(id)) {
        sessions[(workoutId, id)] = description;
        continue;
      }
      final stamp = values['entryTimestamp'];
      if (stamp is! int) continue;
      final key = (workoutId, stamp);
      unlinked[key] = unlinked.containsKey(key) ? null : description;
    }

    final grouped = <(String, int, String?), List<Map<String, Object?>>>{};
    for (final row in rows) {
      final key = (
        row['workoutId'] as String,
        row['timestamp'] as int,
        row['sessionId'] as String?,
      );
      grouped.putIfAbsent(key, () => []).add(row);
    }

    final result = <WorkoutEntry>[];
    grouped.forEach((key, groupRows) {
      final (workoutId, ts, sessionId) = key;
      final snapshot =
          sessionId == null
              ? unlinked[(workoutId, ts)]
              : sessions[(workoutId, sessionId)];
      final resultsMap = <String, Map<String, dynamic>>{};
      for (final r in groupRows) {
        final exerciseId = r['exerciseId'] as String;

        Map<String, dynamic> values;
        try {
          final decoded = jsonDecode((r['valuesJson'] as String?) ?? '{}');
          values =
              decoded is Map<String, dynamic> ? decoded : <String, dynamic>{};
        } catch (_) {
          values = <String, dynamic>{};
        }

        // Typ-Normalisierung
        Map<String, dynamic> fixed = Map<String, dynamic>.from(values);
        void fixNum(String key) {
          final v = fixed[key];
          if (v == null) return;
          if (key == 'sets' || key == 'reps' || key == 'duration') {
            if (v is int) return;
            if (v is String) {
              final parsed = int.tryParse(v);
              if (parsed != null) fixed[key] = parsed;
            } else if (v is num) {
              fixed[key] = v.toInt();
            }
          } else if (key == 'weight' || key == 'distance') {
            if (v is double) return;
            if (v is String) {
              final parsed = double.tryParse(v);
              if (parsed != null) fixed[key] = parsed;
            } else if (v is num) {
              fixed[key] = v.toDouble();
            }
          }
        }

        fixNum('sets');
        fixNum('reps');
        fixNum('weight');
        fixNum('duration');
        fixNum('distance');

        resultsMap[exerciseId] = fixed;
      }

      result.add(
        WorkoutEntry(
          id: groupRows.first['id'] as String,
          nameSnapshot: snapshot?.$1,
          partial: snapshot?.$2 ?? false,
          workoutId: workoutId,
          date: DateTime.fromMillisecondsSinceEpoch(ts),
          results: resultsMap,
          durationSeconds: groupRows.first['durationSeconds'] as int,
          sessionId: sessionId,
        ),
      );
    });

    return result;
  }

  // Keep the lookup identical for edits and deletion, including old rows
  // that have no session link. sqflite does not accept a null where argument.
  static ({String where, List<Object> args}) _filter(
    String workoutId,
    int timestamp,
    String? sessionId, {
    String? exerciseId,
  }) => (
    where: [
      'workoutId = ?',
      'timestamp = ?',
      sessionId == null ? 'sessionId IS NULL' : 'sessionId = ?',
      if (exerciseId != null) 'exerciseId = ?',
    ].join(' AND '),
    args: [
      workoutId,
      timestamp,
      if (sessionId != null) sessionId,
      if (exerciseId != null) exerciseId,
    ],
  );

  /// Aktualisiert eine einzelne Kennzahl in der angegebenen Einheit.
  Future<void> updateMetric({
    required String workoutId,
    required String? sessionId,
    required String exerciseId,
    required int timestamp,
    required String field,
    required num value,
  }) async {
    final db = await _db;

    final filter = _filter(
      workoutId,
      timestamp,
      sessionId,
      exerciseId: exerciseId,
    );
    final rows = await db.query(
      'workout_entries',
      where: filter.where,
      whereArgs: filter.args,
      limit: 1,
    );
    if (rows.isEmpty) return;

    final row = rows.first;
    Map<String, dynamic> map;
    try {
      map =
          jsonDecode((row['valuesJson'] as String?) ?? '{}')
              as Map<String, dynamic>;
    } catch (_) {
      map = {};
    }

    // Feld setzen (bestehende bleiben unverändert)
    map[field] = value;

    await db.update(
      'workout_entries',
      {'valuesJson': jsonEncode(map)},
      where: 'id = ?',
      whereArgs: [row['id']],
    );
  }

  /// Ersetzt die kompletten Werte (valuesJson) einer Übungszeile.
  /// Wird für per-Set-Editing verwendet, wenn das gesamte perSet-Array
  /// plus neu berechnete Aggregate geschrieben werden müssen.
  Future<void> updateExerciseValues({
    required String workoutId,
    required String? sessionId,
    required String exerciseId,
    required int timestamp,
    required Map<String, dynamic> values,
  }) async {
    final db = await _db;
    final filter = _filter(
      workoutId,
      timestamp,
      sessionId,
      exerciseId: exerciseId,
    );
    await db.update(
      'workout_entries',
      {'valuesJson': jsonEncode(values)},
      where: filter.where,
      whereArgs: filter.args,
    );
  }

  /// Aktualisiert die Session-Dauer auf allen Zeilen einer Session.
  Future<void> updateSessionDuration({
    required String workoutId,
    required String? sessionId,
    required int timestamp,
    required int durationSeconds,
  }) async {
    final db = await _db;
    final filter = _filter(workoutId, timestamp, sessionId);
    await db.update(
      'workout_entries',
      {'durationSeconds': durationSeconds},
      where: filter.where,
      whereArgs: filter.args,
    );
  }

  /// Rohdaten (alle Zeilen) eines Workouts
  Future<List<Map<String, dynamic>>> getEntriesForWorkout(
    String workoutId,
  ) async {
    final db = await _db;
    return db.query(
      'workout_entries',
      where: 'workoutId = ?',
      whereArgs: [workoutId],
      orderBy: 'timestamp DESC, rowid ASC',
    );
  }

  static Map<String, dynamic> _selection(Map<String, Object?> row) {
    final raw = row['selection_snapshot'];
    if (raw is String) {
      try {
        final value = jsonDecode(raw);
        if (value is Map<String, dynamic>) return value;
      } on FormatException {
        // A corrupt legacy snapshot must not be used to identify a recording.
      }
    }
    return const {};
  }

  /// Löscht die Zeilen der ausgewählten Einheit und löst die Planzuordnung.
  Future<int> deleteEntry({
    required String workoutId,
    required String? sessionId,
    required int timestamp,
  }) async {
    final db = await _db;
    return db.transaction((tx) async {
      final filter = _filter(workoutId, timestamp, sessionId);
      final deleted = await tx.delete(
        'workout_entries',
        where: filter.where,
        whereArgs: filter.args,
      );
      if (deleted == 0) return 0;
      final match =
          sessionId == null
              ? 'selection_snapshot IS NOT NULL AND NOT EXISTS '
                  '(SELECT 1 FROM workout_entries e WHERE e.sessionId = activity_sessions.id)'
              : 'id = ?';
      final candidates = await tx.query(
        'activity_sessions',
        columns: ['id', 'selection_snapshot'],
        where:
            "source_local_id=? AND source='manual' AND status='completed' AND $match",
        whereArgs: [workoutId, if (sessionId != null) sessionId],
      );
      final matches = [
        for (final row in candidates)
          if (sessionId != null ||
              _selection(row)['entryTimestamp'] == timestamp)
            row['id'] as String,
      ];
      if (matches.length == 1) {
        await tx.delete(
          'strength_session_links',
          where: 'session_id=?',
          whereArgs: matches,
        );
        await tx.update(
          'activity_sessions',
          {'status': 'discarded'},
          where: 'id=?',
          whereArgs: matches,
        );
      }
      return deleted;
    });
  }

  /// Löscht alle workout_entries-Zeilen für eine bestimmte Übung.
  Future<int> deleteEntriesForExercise(String exerciseId) async {
    final db = await _db;
    return db.delete(
      'workout_entries',
      where: 'exerciseId = ?',
      whereArgs: [exerciseId],
    );
  }
}
