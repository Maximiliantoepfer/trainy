import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../models/cardio.dart';
import '../services/training_completion.dart';

/// Stored snapshots are authoritative, even if a template has since changed.
class SessionWork {
  const SessionWork({
    this.fraction,
    this.partial = false,
    this.legacyId,
    this.timestamp,
  });

  final double? fraction;
  final bool partial;
  final int? legacyId, timestamp;

  static Map<String, dynamic> decode(Object? text) =>
      text is String ? jsonDecode(text) as Map<String, dynamic> : {};

  factory SessionWork.strength(Map<String, Object?>? row) {
    final selection = decode(row?['selection_snapshot']);
    final planned = selection['plannedSets'] as int? ?? 0;
    final done = selection['workSets'] as int? ?? 0;
    return SessionWork(
      fraction: planned > 0 ? (done / planned).clamp(0.0, 1.0) : null,
      partial: selection['partial'] == true,
      legacyId: selection['legacySessionId'] as int?,
      timestamp: selection['entryTimestamp'] as int?,
    );
  }

  factory SessionWork.recordedRun(Map<String, Object?> row) => SessionWork.run(
    decode(row['snapshot_json']),
    decode(row['runtime_json']),
  );

  factory SessionWork.run(
    Map<String, dynamic> snapshot,
    Map<String, dynamic> runtime,
  ) {
    final saved = snapshot['workout'];
    final assigned = snapshot['assignedTarget'];
    final fraction =
        saved is Map<String, dynamic>
            ? TrainingCompletion.running(
              CardioWorkout.fromJson(saved),
              runtime,
              target:
                  assigned is Map<String, dynamic>
                      ? CardioWorkout.fromJson(assigned)
                      : null,
            )
            : null;
    return SessionWork(
      fraction: fraction,
      partial:
          snapshot['assignedPartial'] == true ||
          TrainingCompletion.interrupted(runtime) ||
          (fraction != null && fraction < 0.999999),
    );
  }

  static Future<Map<String, SessionWork>> runs(
    DatabaseExecutor db,
    Iterable<String> sessions,
  ) async {
    final ids = sessions.toSet().toList();
    final work = <String, SessionWork>{};
    for (var start = 0; start < ids.length; start += 400) {
      final batch = ids.skip(start).take(400).toList();
      final rows = await db.query(
        'cardio_session_details',
        where:
            'session_id IN (${List.filled(batch.length, "?").join(",")}) AND runtime_json IS NOT NULL',
        whereArgs: batch,
      );
      for (final row in rows) {
        final runtime = decode(row['runtime_json']);
        if (runtime['status'] != 'completed') continue;
        work[row['session_id'] as String] = SessionWork.run(
          decode(row['snapshot_json']),
          runtime,
        );
      }
    }
    return work;
  }
}
