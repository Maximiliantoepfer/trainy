import 'dart:convert';
import 'package:crypto/crypto.dart';
import '../services/running_fitness.dart';
import '../services/running_forecast.dart';
import '../services/running_rules.dart';
import 'package:sqflite/sqflite.dart';
import '../models/cardio.dart';
import '../models/cardio_recording.dart';
import '../models/run_transfer.dart';
import '../services/automatic_run_adjustment.dart';
import 'training_program_repository.dart';
import '../services/cardio_training.dart';
import '../services/database_service.dart';
import '../services/profile_readiness.dart';
import '../utils/uuid_v4.dart';

/// In-memory receipt for one explicit move. A second move or an edit invalidates it.
class CardioMoveReceipt {
  const CardioMoveReceipt._(
    this.previous,
    this.destination,
    this.originalDate,
    this._workout,
  );
  final ScheduledCardioWorkout previous;
  final String destination;
  final String? originalDate;
  final String _workout;
}

class CardioRepository {
  CardioRepository({DatabaseService? database})
    : db = database ?? DatabaseService();
  final DatabaseService db;
  Future<AthleteRunningProfile> profile() async {
    final rows = await db.query('cardio_preferences');
    final user = await db.query('user_training_profile');
    return AthleteRunningProfile.fromJson({
      if (rows.isNotEmpty)
        ...Map<String, dynamic>.from(
          jsonDecode(rows.single['profile_json'] as String) as Map,
        ),
      if (user.isNotEmpty)
        ...Map<String, dynamic>.from(
          jsonDecode(user.single['profile_json'] as String) as Map,
        ),
    });
  }

  Future<void> saveProfile(AthleteRunningProfile profile) async {
    profile.validate();
    await db.transaction((txn) async {
      final json = profile.toJson();
      final rows = await txn.query('user_training_profile');
      final user =
          rows.isEmpty
              ? <String, dynamic>{}
              : Map<String, dynamic>.from(
                jsonDecode(rows.single['profile_json'] as String) as Map,
              );
      for (final key in [
        'units',
        'interests',
        'backupSensorData',
        'healthEnabled',
      ]) {
        user[key] = json.remove(key);
      }
      await txn.insert('user_training_profile', {
        'id': 0,
        'profile_json': jsonEncode(user),
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      // The profile editor may have been open while a workout was completed
      // or an automatic change was undone. Only the adjustment transaction
      // owns its history, including durable markers for reverted changes.
      final saved = await txn.query('cardio_preferences', where: 'id=0');
      if (saved.isNotEmpty) {
        final latest =
            AthleteRunningProfile.fromJson(
              jsonDecode(saved.single['profile_json'] as String)
                  as Map<String, dynamic>,
            ).planning;
        final incoming = profile.planning;
        final planning = json['planning'] as Map;
        if (latest.adaptationHistory.isNotEmpty) {
          planning['adaptationHistory'] = latest.adaptationHistory;
          if (jsonEncode(latest.adaptationHistory) !=
              jsonEncode(incoming.adaptationHistory)) {
            planning['easySpeed'] = latest.easySpeed;
            planning['paceUpdatedAt'] = latest.paceUpdatedAt?.toIso8601String();
            planning['runWalkStage'] = latest.runWalkStage;
          }
        }
        planning['dismissedAdaptations'] =
            {
              ...latest.dismissedAdaptations,
              ...incoming.dismissedAdaptations,
            }.toList();
      }
      await txn.insert('cardio_preferences', {
        'id': 0,
        'profile_json': jsonEncode(json),
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    });
  }

  Future<List<CardioWorkout>> workouts() async =>
      (await db.query('cardio_workouts', orderBy: 'updated_at_utc DESC'))
          .map(
            (r) => CardioWorkout.fromJson(
              jsonDecode(r['workout_json'] as String) as Map<String, dynamic>,
            ),
          )
          .toList();
  Future<void> saveWorkout(CardioWorkout workout) async {
    workout.validate();
    await db.transaction((txn) async {
      final now = DateTime.now().toUtc().millisecondsSinceEpoch;
      if ((await txn.query(
        'workout_templates',
        where: 'id = ?',
        whereArgs: [workout.id],
      )).isEmpty) {
        await txn.insert('workout_templates', {
          'id': workout.id,
          'name': workout.name,
          'primary_goal_code': 'cardio',
          'created_at_utc': now,
          'updated_at_utc': now,
        });
        await txn.insert('workout_tags', {
          'workout_id': workout.id,
          'tag_code': 'cardio',
          'position': 0,
        });
      } else {
        await txn.update(
          'workout_templates',
          {'name': workout.name, 'updated_at_utc': now},
          where: 'id = ?',
          whereArgs: [workout.id],
        );
      }
      await txn.insert('cardio_workouts', {
        'id': workout.id,
        'workout_json': jsonEncode(workout.toJson()),
        'updated_at_utc': now,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    });
  }

  Future<void> deleteWorkout(String id) async {
    await db.delete('cardio_workouts', where: 'id = ?', whereArgs: [id]);
    await db.update(
      'workout_templates',
      {'is_archived': 1},
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  Future<void> savePlan(RunningPlanProposal proposal, String name) async =>
      db.transaction((txn) async {
        final profiles = await txn.query('cardio_preferences');
        ProfileReadiness.requireRunning(
          AthleteRunningProfile.fromJson(
            profiles.isEmpty
                ? {}
                : Map<String, dynamic>.from(
                  jsonDecode(profiles.single['profile_json'] as String) as Map,
                ),
          ),
        );
        final now = DateTime.now().toUtc().millisecondsSinceEpoch;
        await txn.insert('training_plans', {
          'id': proposal.id,
          'name': name,
          'source_type': 'generated',
          'status': 'active',
          'starts_at_utc':
              proposal.request.startDate.toUtc().millisecondsSinceEpoch,
          'created_at_utc': now,
          'updated_at_utc': now,
        }, conflictAlgorithm: ConflictAlgorithm.ignore);
        await txn.insert('cardio_plans', {
          'id': proposal.id,
          'request_json': jsonEncode(proposal.request.toJson()),
        }, conflictAlgorithm: ConflictAlgorithm.ignore);
        for (final o in proposal.occurrences) {
          await txn.insert('cardio_occurrences', {
            'id': o.id,
            'plan_id': o.planId,
            'local_date': dateKey(o.date),
            'workout_json': jsonEncode(o.workout.toJson()),
          }, conflictAlgorithm: ConflictAlgorithm.ignore);
        }
      });
  static String dateKey(DateTime date) =>
      '${date.year.toString().padLeft(4, '0')}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
  static Future<Map<String, String>> _startedOccurrences(
    DatabaseExecutor txn,
  ) async {
    final started = <String, String>{};
    for (final row in await txn.rawQuery('''SELECT d.session_id, d.snapshot_json
      FROM cardio_session_details d JOIN activity_sessions s ON s.id=d.session_id
      WHERE s.status='active' ''')) {
      final id =
          (jsonDecode(row['snapshot_json'] as String) as Map)['occurrenceId'];
      if (id is String) started[id] = row['session_id'] as String;
    }
    return started;
  }

  Future<List<ScheduledCardioWorkout>> occurrences() => db.transaction((
    txn,
  ) async {
    // Older active sessions did not set the occurrence link until completion.
    final started = await _startedOccurrences(txn);
    return (await txn.query('cardio_occurrences', orderBy: 'local_date, id'))
        .map(
          (r) => ScheduledCardioWorkout(
            id: r['id'] as String,
            planId: r['plan_id'] as String,
            date: DateTime.parse(r['local_date'] as String),
            workout: CardioWorkout.fromJson(
              jsonDecode(r['workout_json'] as String) as Map<String, dynamic>,
            ),
            status: r['status'] as String,
            locked: r['locked'] == 1,
            sessionId: r['session_id'] as String? ?? started[r['id']],
          ),
        )
        .toList();
  });
  static Future<Map<String, dynamic>?> _programJson(
    DatabaseExecutor txn,
    String id,
  ) async {
    final rows = await txn.query(
      'training_programs',
      columns: ['program_json'],
      where: 'id=?',
      whereArgs: [id],
    );
    return rows.isEmpty
        ? null
        : jsonDecode(rows.single['program_json'] as String)
            as Map<String, dynamic>;
  }

  static void _requireCurrentRun(
    Map<String, Object?>? row,
    ScheduledCardioWorkout expected,
  ) {
    if (row == null ||
        row['local_date'] != dateKey(expected.date) ||
        (row['locked'] == 1) != expected.locked ||
        expected.status != 'planned' ||
        expected.sessionId != null) {
      throw StateError('stale_proposal');
    }
    // Normalize older JSON with missing optional fields before comparing.
    final actual = CardioWorkout.fromJson(
      jsonDecode(row['workout_json'] as String) as Map<String, dynamic>,
    );
    if (jsonEncode(actual.toJson()) != jsonEncode(expected.workout.toJson())) {
      throw StateError('stale_proposal');
    }
  }

  Future<CardioMoveReceipt?> move(
    ScheduledCardioWorkout occurrence,
    DateTime date, {
    bool future = false,
  }) async {
    final offset =
        DateTime.utc(date.year, date.month, date.day)
            .difference(
              DateTime.utc(
                occurrence.date.year,
                occurrence.date.month,
                occurrence.date.day,
              ),
            )
            .inDays;
    if (offset == 0) return null;
    return db.transaction((txn) async {
      final rows = await txn.query(
        'cardio_occurrences',
        where:
            future
                ? "plan_id=? AND local_date>=? AND status='planned' AND session_id IS NULL AND (locked=0 OR id=?)"
                : "plan_id=? AND id=? AND status='planned' AND session_id IS NULL",
        whereArgs: [
          occurrence.planId,
          if (future) dateKey(occurrence.date),
          occurrence.id,
        ],
      );
      final chosen = rows.where((r) => r['id'] == occurrence.id).firstOrNull;
      _requireCurrentRun(chosen, occurrence);
      if (future && occurrence.locked) throw StateError('not_a_series');
      final started = await _startedOccurrences(txn);
      final data = await _programJson(txn, occurrence.planId);
      final start = data?['start'] as String?,
          end = data?['endDate'] as String?;
      if (future && data != null) {
        final days = List<int>.from(data['runningDays'] as List);
        if (data['strengthSettings']?['manualRunning'] == true ||
            !days.contains(occurrence.date.weekday) ||
            (date.weekday != occurrence.date.weekday &&
                days.contains(date.weekday))) {
          throw StateError('invalid_series');
        }
      }
      final origins = await txn.query(
        'cardio_occurrence_origins',
        where: 'occurrence_id=?',
        whereArgs: [occurrence.id],
      );
      final movedDates = <String>{};
      for (final row in rows) {
        final old = DateTime.parse(row['local_date'] as String);
        if (future && old.weekday != occurrence.date.weekday) continue;
        final target = dateKey(DateTime(old.year, old.month, old.day + offset));
        if ((start != null && target.compareTo(start) < 0) ||
            (end != null && target.compareTo(end) > 0)) {
          throw StateError('outside_plan');
        }
        if (started.containsKey(row['id']) || !movedDates.add(target)) {
          throw StateError('protected_or_ambiguous');
        }
        await txn.insert('cardio_occurrence_origins', {
          'occurrence_id': row['id'],
          'original_date': row['local_date'],
        }, conflictAlgorithm: ConflictAlgorithm.ignore);
        await txn.update(
          'cardio_occurrences',
          {'local_date': target, 'locked': 1},
          where: 'id = ?',
          whereArgs: [row['id']],
        );
      }
      if (future && data != null) {
        data['runningDays'] =
            (List<int>.from(data['runningDays'] as List)
                .map((d) => d == occurrence.date.weekday ? date.weekday : d)
                .toSet()
                .toList()
              ..sort());
        await txn.update(
          'training_programs',
          {'program_json': jsonEncode(data)},
          where: 'id=?',
          whereArgs: [occurrence.planId],
        );
      }
      return future
          ? null
          : CardioMoveReceipt._(
            occurrence,
            dateKey(date),
            origins.firstOrNull?['original_date'] as String?,
            chosen!['workout_json'] as String,
          );
    });
  }

  Future<void> undoMove(CardioMoveReceipt? receipt) async {
    if (receipt == null) return;
    final old = receipt.previous;
    await db.transaction((txn) async {
      if ((await _startedOccurrences(txn)).containsKey(old.id)) {
        throw StateError('stale_proposal');
      }
      final data = await _programJson(txn, old.planId);
      final start = data?['start'] as String?,
          end = data?['endDate'] as String?;
      if ((start != null && dateKey(old.date).compareTo(start) < 0) ||
          (end != null && dateKey(old.date).compareTo(end) > 0)) {
        throw StateError('outside_plan');
      }
      final count = await txn.update(
        'cardio_occurrences',
        {'local_date': dateKey(old.date), 'locked': old.locked ? 1 : 0},
        where:
            "id=? AND plan_id=? AND local_date=? AND workout_json=? AND locked=1 AND status='planned' AND session_id IS NULL",
        whereArgs: [old.id, old.planId, receipt.destination, receipt._workout],
      );
      if (count != 1) throw StateError('stale_proposal');
      if (receipt.originalDate == null) {
        await txn.delete(
          'cardio_occurrence_origins',
          where: 'occurrence_id=?',
          whereArgs: [old.id],
        );
      }
    });
  }

  Future<List<RunChange>> matchingRuns(
    ScheduledCardioWorkout original,
    CardioWorkout changed,
  ) => db.transaction((txn) => _matchingRuns(txn, original, changed));

  static Future<List<RunChange>> _matchingRuns(
    Transaction txn,
    ScheduledCardioWorkout original,
    CardioWorkout changed, {
    bool includeFuture = true,
  }) async {
    final planId = original.planId;
    await TrainingProgramRepository.requireEditablePlan(txn, planId);
    final started = await _startedOccurrences(txn);
    final completed = await TrainingProgramRepository.fulfilledCopies(
      txn,
      planId,
    );
    final plan = await _programJson(txn, planId);
    final date = dateKey(original.date);
    final today = dateKey(DateTime.now());
    final rows = await txn.rawQuery(
      '''
      SELECT c.*, o.original_date FROM cardio_occurrences c
      LEFT JOIN cardio_occurrence_origins o ON o.occurrence_id=c.id
      WHERE c.plan_id=? AND c.status='planned' AND c.session_id IS NULL
      AND (c.id=? OR (?=1 AND c.local_date>? AND c.local_date>=? AND c.locked=0))
      ORDER BY c.local_date, c.id
    ''',
      [planId, original.id, includeFuture ? 1 : 0, date, today],
    );
    _requireCurrentRun(
      rows.where((r) => r['id'] == original.id).firstOrNull,
      original,
    );
    if (started.containsKey(original.id) ||
        completed.containsKey(original.id)) {
      throw StateError('stale_proposal');
    }
    if (!includeFuture || plan?['strengthSettings']?['manualRunning'] == true) {
      return [];
    }
    final transfer = RunTransfer(original.workout, changed);
    final matches = <RunChange>[];
    for (final row in rows) {
      final id = row['id'] as String;
      final day = row['local_date'] as String;
      if (id == original.id ||
          started.containsKey(id) ||
          completed.containsKey(id) ||
          row['original_date'] != null && row['original_date'] != day ||
          plan?['endDate'] != null &&
              day.compareTo(plan!['endDate'] as String) > 0) {
        continue;
      }
      final workout = CardioWorkout.fromJson(
        jsonDecode(row['workout_json'] as String) as Map<String, dynamic>,
      );
      final projected = transfer.project(workout);
      if (projected != null) {
        matches.add((
          original: ScheduledCardioWorkout(
            id: id,
            date: DateTime.parse(day),
            planId: planId,
            workout: workout,
          ),
          changed: projected,
        ));
      }
    }
    return matches;
  }

  Future<void> editOccurrence(
    ScheduledCardioWorkout occurrence,
    CardioWorkout workout, {
    List<ScheduledCardioWorkout> also = const [],
  }) async {
    workout.validate();
    if (workout.sport != occurrence.workout.sport) {
      throw StateError('Replacement must keep the sport');
    }
    await db.transaction((txn) async {
      final matches = await _matchingRuns(
        txn,
        occurrence,
        workout,
        includeFuture: also.isNotEmpty,
      );
      final available = {for (final item in matches) item.original.id: item};
      final selected = <RunChange>[(original: occurrence, changed: workout)];
      for (final expected in also) {
        final item = available.remove(expected.id);
        if (item == null ||
            item.original.planId != expected.planId ||
            dateKey(item.original.date) != dateKey(expected.date) ||
            jsonEncode(item.original.workout.toJson()) !=
                jsonEncode(expected.workout.toJson())) {
          throw StateError('stale_proposal');
        }
        selected.add(item);
      }
      for (final item in selected) {
        final old = item.original;
        item.changed.validate();
        final lockDate =
            old.locked || !isRunTargetChange(old.workout, item.changed);
        await txn.update(
          'cardio_occurrences',
          {
            'workout_json': jsonEncode(item.changed.toJson()),
            'locked': lockDate ? 1 : 0,
          },
          where: 'id=?',
          whereArgs: [old.id],
        );
      }
    });
  }

  Future<void> skipOccurrence(String id) async {
    await db.transaction((txn) async {
      if ((await _startedOccurrences(txn)).containsKey(id)) {
        throw StateError('Protected occurrence');
      }
      final changed = await txn.update(
        'cardio_occurrences',
        {'status': 'skipped'},
        where: "id = ? AND status = 'planned' AND session_id IS NULL",
        whereArgs: [id],
      );
      if (changed != 1) throw StateError('stale_proposal');
    });
  }

  Future<void> applyAdjustment(
    Map<String, CardioWorkout> changes,
  ) async => db.transaction((txn) async {
    final active = await _startedOccurrences(txn);
    for (final entry in changes.entries) {
      if (active.containsKey(entry.key)) continue;
      entry.value.validate();
      await txn.update(
        'cardio_occurrences',
        {'workout_json': jsonEncode(entry.value.toJson())},
        where:
            "id = ? AND status = 'planned' AND locked = 0 AND session_id IS NULL AND local_date >= ?",
        whereArgs: [entry.key, dateKey(DateTime.now())],
      );
    }
  });

  Future<RunningFitnessSnapshot> fitness({DateTime? now}) async {
    final p = await profile();
    final stages =
        p.planning.adaptationHistory
            .where((e) => e['runWalkStage'] != null)
            .toList();
    return RunningFitness().evaluate(
      await history(),
      now ?? DateTime.now(),
      runWalkStage: p.planning.runWalkStage,
      stageSince:
          stages.isEmpty
              ? null
              : DateTime.tryParse(stages.last['createdAt'] as String? ?? ''),
    );
  }

  Future<RunningAdaptationProposal> adaptation(
    CardioTranslate t, {
    DateTime? now,
  }) async {
    final fingerprint = await db.transaction(_adaptationFingerprint);
    final p = await profile();
    ProfileReadiness.requireRunning(p, now: now);
    final planRows = await db.rawQuery(
      '''SELECT c.id, c.request_json FROM cardio_plans c
      JOIN training_plans t ON t.id=c.id WHERE t.status='active' ''',
    );
    final requests = {
      for (final r in planRows)
        r['id'] as String: RunningPlanRequest.fromJson(
          jsonDecode(r['request_json'] as String) as Map<String, dynamic>,
        ),
    };
    final planned =
        (await occurrences())
            .where((o) => requests.containsKey(o.planId))
            .toList();
    final fit = await fitness(now: now);
    var proposal = RunningFitness().propose(p, fit, planned, t);
    if (proposal.changes.isEmpty && !fit.difficult) {
      final structure = RunningForecast().suggestStructure(
        p,
        fit,
        planned,
        requests,
        t,
      );
      if (structure.isNotEmpty) {
        proposal = RunningAdaptationProposal(
          createdAt: fit.asOf,
          ruleVersion: RunningRules.bundled.version,
          fitness: fit,
          changes: structure,
          reason: 'structure',
        );
      }
    }
    if (fingerprint != await db.transaction(_adaptationFingerprint)) {
      throw StateError('stale_proposal');
    }
    return RunningAdaptationProposal(
      createdAt: proposal.createdAt,
      ruleVersion: proposal.ruleVersion,
      fitness: fit,
      changes: proposal.changes,
      reason: proposal.reason,
      easySpeed: proposal.easySpeed,
      runWalkStage: proposal.runWalkStage,
      walkPreparation: proposal.walkPreparation,
      inputFingerprint: fingerprint,
      originals: {
        for (final o in planned.where(
          (o) => proposal.changes.containsKey(o.id),
        ))
          o.id: jsonEncode(o.workout.toJson()),
      },
      expectedDates: {
        for (final o in planned.where(
          (o) => proposal.changes.containsKey(o.id),
        ))
          o.id: dateKey(o.date),
      },
    );
  }

  static Future<String> _adaptationFingerprint(DatabaseExecutor txn) async {
    final profile = await txn.query('cardio_preferences');
    final sessions = await txn.rawQuery(
      '''SELECT s.id, d.snapshot_json, d.runtime_json
      FROM activity_sessions s JOIN cardio_session_details d ON s.id=d.session_id
      WHERE s.status='completed' ORDER BY s.id''',
    );
    final plans = await txn.rawQuery(
      '''SELECT t.id, t.status, c.request_json FROM training_plans t
      JOIN cardio_plans c ON c.id=t.id ORDER BY t.id''',
    );
    final calendar = await txn.query('cardio_occurrences', orderBy: 'id');
    final programs = await txn.query('training_programs', orderBy: 'id');
    final started = await _startedOccurrences(txn);
    final exceptions = await txn.query(
      'plan_slot_overrides',
      orderBy: 'plan_id,slot_id,original_date',
    );
    final parts = await txn.query('strength_occurrence_parts', orderBy: 'id');
    final active = await txn.query('active_training_plan');
    return sha256
        .convert(
          utf8.encode(
            jsonEncode([
              profile,
              sessions,
              plans,
              calendar,
              programs,
              started,
              exceptions,
              parts,
              active,
            ]),
          ),
        )
        .toString();
  }

  Future<void> dismissAdaptation(RunningAdaptationProposal proposal) async {
    await db.transaction((txn) async {
      final rows = await txn.query('cardio_preferences');
      if (rows.isEmpty) return;
      final json =
          jsonDecode(rows.single['profile_json'] as String)
              as Map<String, dynamic>;
      final planning = Map<String, dynamic>.from(
        json['planning'] as Map? ?? {},
      );
      planning['dismissedAdaptations'] =
          {
            ...List<String>.from(
              planning['dismissedAdaptations'] as List? ?? [],
            ),
            proposal.evidenceKey,
          }.toList();
      json['planning'] = planning;
      await txn.update('cardio_preferences', {
        'profile_json': jsonEncode(json),
      }, where: 'id=0');
    });
  }

  /// One transaction: protected rows are rechecked at acceptance time, and the
  /// applied rule/evidence are saved with the profile for backup and audit.
  Future<void> acceptAdaptation(RunningAdaptationProposal proposal) =>
      _commitAdaptation(proposal);

  Future<void> _commitAdaptation(
    RunningAdaptationProposal proposal, {
    String? automaticTrigger,
    String? planId,
  }) async {
    if (proposal.changes.isEmpty) return;
    await db.transaction((txn) async {
      final rows = await txn.query('cardio_preferences');
      if (rows.isEmpty) throw StateError('missing_profile');
      final json =
          jsonDecode(rows.single['profile_json'] as String)
              as Map<String, dynamic>;
      final p = AthleteRunningProfile.fromJson(json);
      ProfileReadiness.requireRunning(p);
      final history = [...p.planning.adaptationHistory];
      final key = proposal.createdAt.toIso8601String();
      if (history.any(
        (e) =>
            e['createdAt'] == key ||
            automaticTrigger != null &&
                (e['automaticTrigger'] == automaticTrigger ||
                    e['evidenceKey'] == proposal.evidenceKey),
      )) {
        return;
      }
      if (automaticTrigger != null &&
          (await txn.query('active_training_plan')).firstOrNull?['plan_id'] !=
              planId) {
        throw StateError('stale_proposal');
      }
      if (proposal.inputFingerprint != null &&
          proposal.inputFingerprint != await _adaptationFingerprint(txn)) {
        throw StateError('stale_proposal');
      }
      if (proposal.easySpeed != null &&
          p.planning.paceUpdatedAt != null &&
          proposal.createdAt.difference(p.planning.paceUpdatedAt!).inDays < 7) {
        throw StateError('stale_proposal');
      }
      var changed = 0;
      final started = await _startedOccurrences(txn);
      for (final e in proposal.changes.entries) {
        if (started.containsKey(e.key)) {
          if (proposal.inputFingerprint != null) {
            throw StateError('stale_proposal');
          }
          continue;
        }
        final current = await txn.query(
          'cardio_occurrences',
          where:
              "id=? AND status='planned' AND locked=0 AND session_id IS NULL AND local_date>=?",
          whereArgs: [e.key, dateKey(DateTime.now())],
        );
        if (current.isEmpty ||
            planId != null && current.single['plan_id'] != planId) {
          if (proposal.inputFingerprint != null) {
            throw StateError('stale_proposal');
          }
          continue;
        }
        final old = CardioWorkout.fromJson(
          jsonDecode(current.single['workout_json'] as String)
              as Map<String, dynamic>,
        );
        if (proposal.originals[e.key] != null &&
            (proposal.originals[e.key] != jsonEncode(old.toJson()) ||
                proposal.expectedDates[e.key] !=
                    current.single['local_date'])) {
          throw StateError('stale_proposal');
        }
        final updated = e.value;
        if (old.sport != updated.sport) throw StateError('sport_changed');
        for (final manual in old.steps.where(
          (s) => s.targetSource == 'manual',
        )) {
          final replacement =
              updated.steps.where((s) => s.id == manual.id).firstOrNull;
          if (replacement == null ||
              jsonEncode(manual.toJson()) != jsonEncode(replacement.toJson())) {
            throw StateError('manual_target_changed');
          }
        }
        updated.validate();
        changed += await txn.update(
          'cardio_occurrences',
          {'workout_json': jsonEncode(updated.toJson())},
          where: 'id=?',
          whereArgs: [e.key],
        );
      }
      if (changed == 0) return;
      history.add({
        ...proposal.toJson(),
        if (automaticTrigger != null) ...{
          'automaticTrigger': automaticTrigger,
          'planId': planId,
          'originals': proposal.originals,
          'dates': proposal.expectedDates,
          'priorSpeed': p.planning.easySpeed,
          'priorPaceUpdatedAt': p.planning.paceUpdatedAt?.toIso8601String(),
        },
      });
      json['planning'] = {
        ...p.planning.toJson(),
        if (proposal.easySpeed != null) ...{
          'easySpeed': proposal.easySpeed,
          'paceUpdatedAt': key,
        },
        if (proposal.runWalkStage != null)
          'runWalkStage': proposal.runWalkStage,
        if (proposal.walkPreparation != null)
          'walkPreparation': proposal.walkPreparation,
        'adaptationHistory': history,
      };
      AthleteRunningProfile.fromJson(json).validate();
      await txn.update('cardio_preferences', {
        'profile_json': jsonEncode(json),
      }, where: 'id=0');
    });
  }

  /// New phone completions and imports have no confirmed recovery yet. Only a
  /// changed answer on that specific session can supply the missing evidence.
  /// Never run this from load(), a background sync or a profile edit.
  Future<void> _tryAutomaticAdaptation(
    String sessionId,
    Map<String, dynamic> answers,
  ) async {
    final feedback = RunFeedback.fromJson(answers);
    if (!feedback.tolerated && feedback.recovery != 'poor') return;
    try {
      final programs = TrainingProgramRepository(database: db);
      final activeId = await programs.activeId();
      if (activeId == null) return;
      final plan =
          (await programs.plans()).where((p) => p.id == activeId).firstOrNull;
      if (plan == null || !plan.hasRunning) return;
      final proposal = await adaptation((s) => s);
      if (proposal.changes.isEmpty) return;
      final date = proposal.createdAt;
      final monday = DateTime(
        date.year,
        date.month,
        date.day - date.weekday + 1,
      );
      final calendar = await programs.entries(
        plan,
        monday,
        DateTime(monday.year, monday.month, monday.day + 14),
      );
      final selected = AutomaticRunAdjustment.select(
        proposal: proposal,
        profile: await profile(),
        calendar: calendar,
        program: plan,
        sessionId: sessionId,
        feedback: feedback,
      );
      if (selected != null) {
        await _commitAdaptation(
          selected,
          automaticTrigger: sessionId,
          planId: plan.id,
        );
      }
    } on ProfileIncomplete {
      // Feedback is independent of onboarding.
    } on StateError catch (error) {
      // Another edit won this race. Keep the saved feedback and the newer plan.
      if (error.message != 'stale_proposal') rethrow;
    }
  }

  Future<String?> activeProgramId() async =>
      (await db.query('active_training_plan')).firstOrNull?['plan_id']
          as String?;

  Future<void> undoAutomaticAdaptation(String key) async {
    await db.transaction((txn) async {
      final rows = await txn.query('cardio_preferences');
      if (rows.isEmpty) throw StateError('missing_profile');
      final json =
          jsonDecode(rows.single['profile_json'] as String)
              as Map<String, dynamic>;
      final planning = json['planning'] as Map;
      final history =
          (planning['adaptationHistory'] as List? ?? const []).cast<Map>();
      final entry =
          history
              .where(
                (e) => e['evidenceKey'] == key && e['automaticTrigger'] != null,
              )
              .lastOrNull;
      if (entry == null || entry['undoneAt'] != null) return;
      final planId =
          (await txn.query('active_training_plan')).firstOrNull?['plan_id'];
      if (entry['planId'] != planId) throw StateError('stale_proposal');
      final changes = entry['changes'] as Map;
      final originals = entry['originals'] as Map;
      final dates = entry['dates'] as Map;
      final started = await _startedOccurrences(txn);
      for (final id in changes.keys) {
        if (started.containsKey(id)) throw StateError('stale_proposal');
        final count = await txn.update(
          'cardio_occurrences',
          {'workout_json': originals[id]},
          where: """id=? AND plan_id=? AND status='planned' AND locked=0 AND
              session_id IS NULL AND local_date=? AND local_date>=? AND workout_json=?""",
          whereArgs: [
            id,
            planId,
            dates[id],
            dateKey(DateTime.now()),
            jsonEncode(changes[id]),
          ],
        );
        if (count != 1) throw StateError('stale_proposal');
      }
      if (entry['easySpeed'] != null) {
        if (planning['easySpeed'] != entry['easySpeed'] ||
            planning['paceUpdatedAt'] != entry['createdAt']) {
          throw StateError('stale_proposal');
        }
        planning['easySpeed'] = entry['priorSpeed'];
        planning['paceUpdatedAt'] = entry['priorPaceUpdatedAt'];
      }
      entry['undoneAt'] = DateTime.now().toIso8601String();
      await txn.update('cardio_preferences', {
        'profile_json': jsonEncode(json),
      }, where: 'id=0');
    });
  }

  Future<Map<String, CardioWorkout>> targetAdjustment(
    AthleteRunningProfile profile,
  ) async {
    final changes = <String, CardioWorkout>{};
    for (final occurrence in await occurrences()) {
      if (occurrence.status != 'planned' ||
          occurrence.locked ||
          occurrence.sessionId != null ||
          dateKey(occurrence.date).compareTo(dateKey(DateTime.now())) < 0) {
        continue;
      }
      final workout = occurrence.workout;
      if (!workout.steps.any((s) => s.targetSource != 'manual')) continue;
      changes[occurrence.id] = CardioWorkout.fromJson({
        ...workout.toJson(),
        'steps': [
          for (final step in workout.steps)
            CardioTraining.refreshTarget(
              step,
              profile,
              sport: workout.sport,
            ).toJson(),
        ],
      });
    }
    return changes;
  }

  Future<String> begin(CardioWorkout workout, {String? occurrenceId}) async {
    workout.validate();
    final sessionId = UuidV4.generate();
    await db.transaction((txn) async {
      final active = await txn.query(
        'activity_sessions',
        where: "status = 'active'",
        limit: 1,
      );
      if (active.isNotEmpty) throw StateError('active_session');
      final now = DateTime.now();
      await txn.insert('activity_sessions', {
        'id': sessionId,
        'activity_type': activityType(workout.sport),
        'status': 'active',
        'source': 'manual',
        'name_snapshot': workout.name,
        'started_at_utc': now.toUtc().millisecondsSinceEpoch,
        'timezone_offset_minutes': now.timeZoneOffset.inMinutes,
        'created_at_utc': now.toUtc().millisecondsSinceEpoch,
      });
      await txn.insert('activity_session_tags', {
        'session_id': sessionId,
        'tag_code': 'cardio',
        'position': 0,
      });
      await txn.insert('cardio_session_details', {
        'session_id': sessionId,
        'snapshot_json': jsonEncode({
          'workout': workout.toJson(),
          'occurrenceId': occurrenceId,
        }),
      });
      if (occurrenceId != null) {
        final linked = await txn.update(
          'cardio_occurrences',
          {'session_id': sessionId},
          where: "id=? AND status='planned' AND session_id IS NULL",
          whereArgs: [occurrenceId],
        );
        if (linked != 1) throw StateError('occurrence_already_started');
      }
    });
    return sessionId;
  }

  static String activityType(CardioSport sport) => switch (sport) {
    CardioSport.running => 'running',
    CardioSport.walking => 'walking',
    CardioSport.cycling => 'cycling',
    _ => 'cardio',
  };
  Future<void> cancelStart(String id) async {
    await db.transaction((txn) async {
      final changed = await txn.update(
        'activity_sessions',
        {'status': 'discarded'},
        where: "id = ? AND status = 'active'",
        whereArgs: [id],
      );
      if (changed > 0) {
        await txn.update(
          'cardio_occurrences',
          {'session_id': null},
          where: "session_id=? AND status='planned'",
          whereArgs: [id],
        );
      }
    });
  }

  Future<void> saveRuntime(Map<String, dynamic> runtime) async {
    final id = runtime['sessionId'] as String;
    await db.transaction((txn) async {
      final details = await txn.rawQuery(
        '''
        SELECT d.snapshot_json, s.status FROM cardio_session_details d
        JOIN activity_sessions s ON s.id=d.session_id WHERE s.id=?
      ''',
        [id],
      );
      if (details.isEmpty) throw StateError('Unknown cardio session');
      if (details.single['status'] == 'completed') return;
      if (details.single['status'] != 'active') {
        throw StateError('inactive_session');
      }
      await txn.update(
        'cardio_session_details',
        {'runtime_json': jsonEncode(runtime)},
        where: 'session_id = ?',
        whereArgs: [id],
      );
      if (runtime['status'] != 'completed') return;
      final completedAt =
          (runtime['endedAt'] as num?)?.toInt() ??
          DateTime.now().toUtc().millisecondsSinceEpoch;
      await txn.update(
        'activity_sessions',
        {'status': 'completed', 'ended_at_utc': completedAt},
        where: 'id = ?',
        whereArgs: [id],
      );
      final snapshot =
          jsonDecode(details.single['snapshot_json'] as String)
              as Map<String, dynamic>;
      if (snapshot['occurrenceId'] != null) {
        final incomplete =
            runtime['finishedEarly'] == true ||
            runtime['goalReached'] == false ||
            (runtime['activeSeconds'] as num? ?? 0) <= 0 ||
            (runtime['results'] as List? ?? const []).any(
              (r) => r['partial'] == true && r['continuation'] != true,
            );
        await txn.update(
          'cardio_occurrences',
          {'status': incomplete ? 'skipped' : 'completed', 'session_id': id},
          where: 'id = ? AND (session_id IS NULL OR session_id=?)',
          whereArgs: [snapshot['occurrenceId'], id],
        );
      }
      await txn.delete(
        'activity_metric_values',
        where: 'session_id = ? AND activity_item_id IS NULL',
        whereArgs: [id],
      );
      for (final metric in [
        ('duration', 'activeSeconds', 'second'),
        ('distance', 'distanceMeters', 'meter'),
      ]) {
        final value = (runtime[metric.$2] as num?)?.toDouble() ?? 0;
        if (metric.$1 == 'distance' && runtime['indoor'] == true) continue;
        await txn.insert('activity_metric_values', {
          'id': '$id:${metric.$1}',
          'session_id': id,
          'metric_code': metric.$1,
          'canonical_value': value,
          'entered_value': value,
          'entered_unit_code': metric.$3,
          'source': 'manual',
          'recorded_at_utc': completedAt,
        });
      }
      for (final raw in runtime['results'] as List? ?? []) {
        final result = Map<String, dynamic>.from(raw as Map);
        final itemId = '$id:${result['id']}';
        await txn.insert('activity_items', {
          'id': itemId,
          'session_id': id,
          'display_name_snapshot': result['name'] ?? '',
          'sort_order': result['index'] ?? 0,
        }, conflictAlgorithm: ConflictAlgorithm.ignore);
        await txn.insert('activity_efforts', {
          'id': '$itemId:effort',
          'activity_item_id': itemId,
          'effort_type': 'interval',
          'sort_order': 0,
        }, conflictAlgorithm: ConflictAlgorithm.ignore);
        for (final metric in [
          ('duration', 'seconds', 'second'),
          ('distance', 'meters', 'meter'),
        ]) {
          if (metric.$1 == 'distance' && runtime['indoor'] == true) continue;
          final value = (result[metric.$2] as num?)?.toDouble() ?? 0;
          await txn.insert('activity_metric_values', {
            'id': '$itemId:${metric.$1}',
            'session_id': id,
            'activity_item_id': itemId,
            'effort_id': '$itemId:effort',
            'metric_code': metric.$1,
            'canonical_value': value,
            'entered_value': value,
            'entered_unit_code': metric.$3,
            'source': 'manual',
            'recorded_at_utc': completedAt,
          }, conflictAlgorithm: ConflictAlgorithm.replace);
        }
      }
    });
  }

  Future<void> saveSamples(
    String sessionId,
    List<Map<String, dynamic>> samples,
  ) async => db.transaction((txn) async {
    for (final s in samples) {
      await txn.insert('cardio_sensor_samples', {
        'session_id': sessionId,
        'sequence': s['sequence'],
        'sample_json': jsonEncode(s),
      }, conflictAlgorithm: ConflictAlgorithm.ignore);
    }
  });
  Future<List<Map<String, Object?>>> history() =>
      db.rawQuery('''SELECT s.*, d.snapshot_json, d.runtime_json
    FROM activity_sessions s JOIN cardio_session_details d ON s.id = d.session_id
    WHERE s.status = 'completed' ORDER BY s.started_at_utc DESC''');
  Future<List<Map<String, Object?>>> recoverable() => db.rawQuery(
    '''SELECT s.id, d.runtime_json
    FROM activity_sessions s JOIN cardio_session_details d ON s.id = d.session_id WHERE s.status = 'active' ''',
  );
  Future<List<Map<String, dynamic>>> route(
    String id, {
    String? recordingId,
  }) async {
    String? legacyHealthId;
    if (recordingId != 'phone') {
      final details = await db.query(
        'cardio_session_details',
        where: 'session_id = ?',
        whereArgs: [id],
      );
      if (details.isNotEmpty) {
        final snapshot =
            jsonDecode(details.single['snapshot_json'] as String)
                as Map<String, dynamic>;
        recordingId ??=
            CardioRecording.preferred(
              snapshot,
              jsonDecode(details.single['runtime_json'] as String)
                  as Map<String, dynamic>,
            )?.id;
        final health = snapshot['health'] as Map?;
        if (health != null) {
          legacyHealthId =
              '${health['provider']}:${health['sourceId']}:${health['externalId']}';
        }
      }
    }
    final count =
        Sqflite.firstIntValue(
          await db.rawQuery(
            'SELECT COUNT(*) FROM cardio_sensor_samples WHERE session_id = ?',
            [id],
          ),
        ) ??
        0;
    final stride = (count / 1000).ceil().clamp(1, 1000000);
    final result = <Map<String, dynamic>>[];
    Map<String, dynamic>? previous;
    var cursor = -1, segment = 0, index = 0;
    void keep(Map<String, dynamic> point) {
      if (result.isEmpty || result.last['sequence'] != point['sequence']) {
        result.add(point);
      }
    }

    while (true) {
      final rows = await db.rawQuery(
        'SELECT sequence,sample_json FROM cardio_sensor_samples WHERE session_id=? AND sequence>? ORDER BY sequence LIMIT 500',
        [id, cursor],
      );
      if (rows.isEmpty) break;
      for (final row in rows) {
        cursor = row['sequence'] as int;
        final point =
            jsonDecode(row['sample_json'] as String) as Map<String, dynamic>;
        if (recordingId != null &&
            (point['recordingId'] ??
                    (point['source'] == null || point['source'] == 'phone_gps'
                        ? 'phone'
                        : legacyHealthId)) !=
                recordingId) {
          continue;
        }
        final lat = point['latitude'] as num?, lon = point['longitude'] as num?;
        final time = point['timestamp'] as num?;
        if (point['active'] == false ||
            lat == null ||
            lon == null ||
            !lat.isFinite ||
            !lon.isFinite ||
            lat.abs() > 90 ||
            lon.abs() > 180 ||
            time == null) {
          if (previous != null) keep(previous);
          previous = null;
          segment++;
          continue;
        }
        final gap =
            point['gap'] == true ||
            previous == null ||
            time - (previous['timestamp'] as num) > 15000;
        if (gap) {
          if (previous != null) keep(previous);
          segment++;
        }
        point['routeSegment'] = segment;
        point['sequence'] = cursor;
        if (gap || index++ % stride == 0) keep(point);
        previous = point;
      }
    }
    if (previous != null) keep(previous);
    return result;
  }

  Future<void> feedback(
    String id,
    int? effort,
    bool? discomfort, {
    bool? talkComfort,
    String? recovery,
    String environment = 'unknown',
    String? runType,
    bool? continuous,
  }) async {
    if ((effort != null && (effort < 1 || effort > 10)) ||
        (recovery != null && !['ready', 'tired', 'poor'].contains(recovery))) {
      throw const FormatException('Invalid feedback');
    }
    final feedback =
        RunFeedback(
          effort: effort,
          discomfort: discomfort,
          talkComfort: talkComfort,
          recovery: recovery,
          environment: environment,
          runType: runType,
          continuous: continuous,
        ).toJson();
    if (effort == null &&
        discomfort == null &&
        recovery == null &&
        talkComfort == null &&
        runType == null &&
        continuous == null &&
        environment == 'unknown') {
      return;
    }
    final changed = await db.transaction((txn) async {
      final rows = await txn.query(
        'cardio_session_details',
        where: 'session_id=?',
        whereArgs: [id],
      );
      if (rows.isEmpty) throw StateError('missing_session');
      final value =
          jsonDecode(rows.single['snapshot_json'] as String)
              as Map<String, dynamic>;
      final old = value['feedback'] as Map?;
      if (old != null && jsonEncode(old) == jsonEncode(feedback)) return false;
      value['feedback'] = feedback;
      await txn.update(
        'cardio_session_details',
        {'snapshot_json': jsonEncode(value)},
        where: 'session_id=?',
        whereArgs: [id],
      );
      return true;
    });
    if (changed) await _tryAutomaticAdaptation(id, feedback);
  }
}
