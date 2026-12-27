import 'dart:convert';
import 'package:sqflite/sqflite.dart';

import 'app_database.dart';
import '../models/workout_entry.dart';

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
    Transaction? transaction,
  }) async {
    final db = transaction ?? await _db;
    final ts = entry.date.millisecondsSinceEpoch;

    final batch = db.batch();
    entry.results.forEach((exerciseId, values) {
      final jsonMap = Map<String, dynamic>.from(values);
      batch.insert('workout_entries', {
        'workoutId': entry.workoutId,
        'exerciseId': exerciseId,
        'timestamp': ts,
        'valuesJson': jsonEncode(jsonMap),
        'durationSeconds': sessionDurationSeconds, // Session-Dauer in Sek.
        'sessionId': entry.sessionId,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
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
      orderBy: 'timestamp DESC, id DESC',
    );

    if (rows.isEmpty) return const [];
    // One batch for names and completion flags, including occurrence copies
    // that aren't shown as reusable workout templates in the library.
    final snapshots = <String, (String, bool)?>{};
    for (final row in await db.query(
      'activity_sessions',
      columns: ['name_snapshot', 'source_local_id', 'selection_snapshot'],
      where:
          "source='manual' AND status='completed' AND instr(selection_snapshot,'entryTimestamp')>0",
    )) {
      final values = _selection(row);
      final stamp = values['entryTimestamp'];
      if (stamp is! int) continue;
      final key = '${row['source_local_id']}|$stamp';
      snapshots[key] =
          snapshots.containsKey(key)
              ? null
              : (row['name_snapshot'] as String, values['partial'] == true);
    }

    // Gruppieren nach (workoutId, timestamp)
    final grouped = <String, List<Map<String, Object?>>>{};
    for (final r in rows) {
      final key = '${r['workoutId']}|${r['timestamp']}';
      grouped.putIfAbsent(key, () => []).add(r);
    }

    final result = <WorkoutEntry>[];
    grouped.forEach((key, groupRows) {
      final parts = key.split('|');
      final workoutId = int.parse(parts[0]);
      final ts = int.parse(parts[1]);

      final resultsMap = <int, Map<String, dynamic>>{};
      int? pickId;
      int? sessionDuration;
      int? sessionId;

      for (final r in groupRows) {
        pickId ??= (r['id'] as num).toInt();
        sessionDuration ??= (r['durationSeconds'] as num?)?.toInt();
        sessionId ??= (r['sessionId'] as num?)?.toInt();
        final exerciseId = (r['exerciseId'] as num).toInt();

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
          id: pickId ?? ts, // Fallback
          nameSnapshot: snapshots[key]?.$1,
          partial: snapshots[key]?.$2 ?? false,
          workoutId: workoutId,
          date: DateTime.fromMillisecondsSinceEpoch(ts),
          results: resultsMap,
          durationSeconds: sessionDuration,
          sessionId: sessionId,
        ),
      );
    });

    return result;
  }

  /// **NEU**: Einzelne Kennzahl (z. B. 'sets' | 'reps' | 'weight' | 'duration')
  /// innerhalb einer Zeile aktualisieren.
  ///
  /// Die Zeile wird eindeutig über (workoutId, exerciseId, timestamp) gefunden.
  Future<void> updateMetric({
    required int workoutId,
    required int exerciseId,
    required int timestamp,
    required String field,
    required num value,
  }) async {
    final db = await _db;

    final rows = await db.query(
      'workout_entries',
      where: 'workoutId = ? AND exerciseId = ? AND timestamp = ?',
      whereArgs: [workoutId, exerciseId, timestamp],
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
      whereArgs: [(row['id'] as num).toInt()],
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  /// Ersetzt die kompletten Werte (valuesJson) einer Übungszeile.
  /// Wird für per-Set-Editing verwendet, wenn das gesamte perSet-Array
  /// plus neu berechnete Aggregate geschrieben werden müssen.
  Future<void> updateExerciseValues({
    required int workoutId,
    required int exerciseId,
    required int timestamp,
    required Map<String, dynamic> values,
  }) async {
    final db = await _db;
    await db.update(
      'workout_entries',
      {'valuesJson': jsonEncode(values)},
      where: 'workoutId = ? AND exerciseId = ? AND timestamp = ?',
      whereArgs: [workoutId, exerciseId, timestamp],
    );
  }

  /// Aktualisiert die Session-Dauer auf allen Zeilen einer Session.
  Future<void> updateSessionDuration({
    required int workoutId,
    required int timestamp,
    required int durationSeconds,
  }) async {
    final db = await _db;
    await db.update(
      'workout_entries',
      {'durationSeconds': durationSeconds},
      where: 'workoutId = ? AND timestamp = ?',
      whereArgs: [workoutId, timestamp],
    );
  }

  /// Rohdaten (alle Zeilen) eines Workouts
  Future<List<Map<String, dynamic>>> getEntriesForWorkout(int workoutId) async {
    final db = await _db;
    return db.query(
      'workout_entries',
      where: 'workoutId = ?',
      whereArgs: [workoutId],
      orderBy: 'timestamp DESC, id DESC',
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

  /// Löscht alle Zeilen einer Session (identifiziert durch workoutId + timestamp).
  Future<int> deleteEntry({
    required int workoutId,
    required int timestamp,
  }) async {
    final db = await _db;
    return db.transaction((tx) async {
      final deleted = await tx.delete(
        'workout_entries',
        where: 'workoutId = ? AND timestamp = ?',
        whereArgs: [workoutId, timestamp],
      );
      if (deleted == 0) return 0;
      // Only a durable bridge identifies a matching activity. Never guess based
      // on day or template alone, especially when older workouts were imported.
      final matches = <String>[];
      for (final row in await tx.query(
        'activity_sessions',
        columns: ['id', 'selection_snapshot'],
        where:
            "source_local_id=? AND source='manual' AND status='completed' AND selection_snapshot IS NOT NULL",
        whereArgs: ['$workoutId'],
      )) {
        if (_selection(row)['entryTimestamp'] == timestamp) {
          matches.add(row['id'] as String);
        }
      }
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
  Future<int> deleteEntriesForExercise(int exerciseId) async {
    final db = await _db;
    return db.delete(
      'workout_entries',
      where: 'exerciseId = ?',
      whereArgs: [exerciseId],
    );
  }
}
