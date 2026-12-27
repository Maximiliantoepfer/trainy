import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:sqflite/sqflite.dart';

import '../models/plan_profile_changes.dart';
import '../models/run_transfer.dart';
import '../models/training_profile.dart';
import '../models/strength_plan.dart';
import '../models/workout_planning.dart';
import '../services/catalog_repository.dart';
import 'workout_planning_repository.dart';
import 'session_work.dart';
import '../services/training_completion.dart';
import '../models/cardio.dart';
import '../models/training_program.dart';
import '../services/cardio_training.dart';
import '../services/database_service.dart';
import '../services/training_program_schema.dart';
import '../services/profile_readiness.dart';
import '../services/planning_label_migration.dart';
import '../utils/uuid_v4.dart';
import 'training_profile_repository.dart';

class TrainingProgramRepository {
  TrainingProgramRepository({DatabaseService? database})
    : db = database ?? DatabaseService();
  final DatabaseService db;
  Future<void> initialize() => db.transaction((txn) async {
    await TrainingProgramSchema.migrate(txn);
    await PlanningLabelMigration.apply(txn);
    final rows = await txn.query('user_training_profile');
    final user =
        rows.isEmpty
            ? const UserTrainingProfile()
            : UserTrainingProfile.fromJson(_json(rows.single['profile_json']));
    if (user.interestsVersion >= 1) return;
    final interests = {...user.interests};
    for (final row in await txn.rawQuery(
      "SELECT p.program_json FROM training_programs p JOIN training_plans t ON t.id=p.id WHERE t.status='active'",
    )) {
      final plan = TrainingProgram.fromJson(_json(row['program_json']));
      interests.addAll(plan.currentSlots.map((s) => s.kind));
      if (plan.hasRunning) interests.add('running');
    }
    await txn.insert('user_training_profile', {
      'id': 0,
      'profile_json': jsonEncode({
        ...user.toJson(),
        'interests': interests.toList(),
        'interestsVersion': 1,
      }),
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  });
  Future<UserTrainingProfile> userProfile() async {
    final rows = await db.query('user_training_profile');
    return rows.isEmpty
        ? const UserTrainingProfile()
        : UserTrainingProfile.fromJson(_json(rows.single['profile_json']));
  }

  Future<void> saveUserProfile(UserTrainingProfile p) =>
      db.transaction((txn) async {
        await txn.insert('user_training_profile', {
          'id': 0,
          'profile_json': jsonEncode(p.toJson()),
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      });
  Future<Map<String, dynamic>?> draft(String id) async {
    final rows = await db.query('setup_drafts', where: 'id=?', whereArgs: [id]);
    if (rows.isEmpty) return null;
    final data = _json(rows.single['payload_json']);
    // Pre-profile drafts only tracked the calendar. Do not lose a valid draft
    // during the upgrade, or authorize an old draft over a changed calendar.
    final baseline = data['revision'];
    if (id.startsWith('plan:') &&
        data['profiles'] == null &&
        baseline is String &&
        data['program'] is Map &&
        data['program']['id'] is String) {
      final plan = data['program']['id'] as String;
      await db.transaction((txn) async {
        if (baseline != await _revision(txn, plan, calendarOnly: true)) return;
        data['revision'] = await _revision(txn, plan);
        if (data['runningChanged'] == true && data['manualRunning'] != true) {
          data['dirtyRunning'] = true;
          if (data['section'] == 'preview') data['section'] = 'running';
        }
      });
    }
    return data;
  }

  Future<void> saveDraft(String id, Map<String, dynamic> data) async {
    await db.insert('setup_drafts', {
      'id': id,
      'payload_json': jsonEncode(data),
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<void> clearDraft(String id) async {
    await db.delete('setup_drafts', where: 'id=?', whereArgs: [id]);
  }

  Future<List<TrainingProgram>> plans() async => [
    for (final row in await db.rawQuery(
      '''
    SELECT p.program_json,t.name,t.status FROM training_programs p JOIN training_plans t ON t.id=p.id
    ORDER BY t.updated_at_utc DESC''',
    ))
      TrainingProgram.fromJson({
        ..._json(row['program_json']),
        'name': row['name'],
        'status': row['status'],
      }),
  ];
  Future<String?> activeId() async =>
      (await db.query('active_training_plan')).firstOrNull?['plan_id']
          as String?;

  static String _digest(Object data) =>
      sha256.convert(utf8.encode(jsonEncode(data))).toString();

  // A dated edit keeps the old series for history. The next editor must
  // open the new series and its actual launchable template.
  static TrainingProgram _bindProposal(
    TrainingProgram plan,
    Map<String, String> replacements,
  ) {
    final raw = plan.strengthSettings['proposal'];
    if (raw is! Map || raw['workouts'] is! List) return plan;
    final proposal = StrengthPlanProposal.fromJson(
      Map<String, dynamic>.from(raw),
    );
    final bindings = {
      for (final slot in plan.strengthSeries) slot.id: slot.workoutId,
    };
    final rebound = StrengthPlanProposal(
      version: proposal.version,
      workouts: [
        for (final workout in proposal.workouts)
          workout.copyWith(
            slotId: replacements[workout.slotId],
            id: bindings[replacements[workout.slotId] ?? workout.slotId],
          ),
      ],
    );
    return plan.copyWith(
      strengthSettings: {
        ...plan.strengthSettings,
        'proposal': rebound.toJson(),
      },
    );
  }

  /// Anchor dated exceptions to the new series so that they continue to
  /// replace a weekly session. Independently moved dates stay fixed.
  static Future<TrainingProgram> _rebindSeries(
    DatabaseExecutor txn,
    TrainingProgram plan,
    String oldSlot,
    String newSlot,
    DateTime first, {
    int shift = 0,
    bool moveReplacements = false,
  }) async {
    final delta = '$shift days';
    final whereArgs = [plan.id, oldSlot, dateKey(first)];
    if (moveReplacements) {
      await txn.delete(
        'plan_slot_overrides',
        where:
            'plan_id=? AND slot_id=? AND original_date=? AND workout_id IS NULL',
        whereArgs: whereArgs,
      );
    }
    await txn.rawUpdate(
      '''UPDATE plan_slot_overrides SET slot_id=?,
      local_date=CASE WHEN ?=1 AND (original_date=? OR local_date=original_date)
                      THEN date(original_date,?) ELSE local_date END,
      original_date=date(original_date,?)
      WHERE plan_id=? AND slot_id=? AND original_date>=?''',
      [
        newSlot,
        moveReplacements ? 1 : 0,
        dateKey(first),
        delta,
        delta,
        ...whereArgs,
      ],
    );
    await txn.rawUpdate(
      '''UPDATE strength_occurrence_parts SET slot_id=?,
      source_occurrence_id=? || ':' || date(original_date,?), original_date=date(original_date,?)
      WHERE plan_id=? AND slot_id=? AND original_date>=?''',
      [newSlot, newSlot, delta, delta, ...whereArgs],
    );
    // Copies must share their completion with the original after a move.
    final raw = plan.strengthSettings['carryOverOrigins'];
    if (raw is! Map || raw.isEmpty) return plan;
    final origins = Map<String, String>.from(raw);
    for (final key in origins.keys.toList()) {
      if (!key.startsWith('$oldSlot:')) continue;
      final date = DateTime.tryParse(key.substring(oldSlot.length + 1));
      if (date == null || date.isBefore(first)) continue;
      final moved = DateTime(date.year, date.month, date.day + shift);
      origins['$newSlot:${dateKey(moved)}'] = origins.remove(key)!;
    }
    return plan.copyWith(
      strengthSettings: {...plan.strengthSettings, 'carryOverOrigins': origins},
    );
  }

  /// An editor can outlive calendar edits, imports, and session starts.
  /// Compare its baseline inside the same transaction that applies the edit.
  Future<String> revision(String planId) =>
      db.transaction((txn) => _revision(txn, planId));

  static Future<Map<String, dynamic>> _profileJson(
    DatabaseExecutor txn,
    String table,
  ) async {
    final rows = await txn.query(table, where: 'id=0');
    return rows.isEmpty ? {} : _json(rows.single['profile_json']);
  }

  static Map<String, dynamic> _strengthAnswers(UserTrainingProfile profile) =>
      profile.toJson()..removeWhere((key, _) => !key.startsWith('strength'));

  // The plan owns the athlete's answers, never app preferences or the
  // adjustment log. Merge these fields onto the latest persisted values.
  static Map<String, dynamic> _runningAnswers(AthleteRunningProfile profile) {
    final answers =
        profile.toJson()
          ..remove('units')
          ..remove('interests')
          ..remove('backupSensorData')
          ..remove('healthEnabled');
    (answers['planning'] as Map)
      ..remove('audio')
      ..remove('healthRoutes')
      ..remove('adaptationHistory')
      ..remove('dismissedAdaptations');
    return answers;
  }

  static Future<void> _applyProfiles(
    Transaction txn,
    TrainingProgram plan,
    PlanProfileChanges? profiles,
  ) async {
    final saved = await _profileJson(txn, 'user_training_profile');
    final current = UserTrainingProfile.fromJson(saved);
    final sports = {
      ...plan.currentSlots.map((s) => s.kind),
      if (plan.hasRunning) 'running',
    };
    final strength = sports.contains('strength') ? profiles?.user : null;
    if (strength != null) {
      await TrainingProfileRepository.applyPlanPlaces(
        txn,
        places: profiles!.places ?? const [],
        selectedIds: strength.strengthPlaces,
        preferredId: strength.strengthProfileId,
      );
      saved.addAll(_strengthAnswers(strength));
      if (const {
        'generalFitness',
        'buildMuscle',
        'getStronger',
      }.contains(current.strengthGoal)) {
        saved['strengthGoal'] = current.strengthGoal;
      }
    }
    await txn.insert('user_training_profile', {
      'id': 0,
      'profile_json': jsonEncode({
        ...saved,
        'interests': {...current.interests, ...sports}.toList(),
        'interestsVersion': 1,
      }),
    }, conflictAlgorithm: ConflictAlgorithm.replace);

    final running = plan.hasRunning ? profiles?.running : null;
    if (running == null) return;
    final previous = await _profileJson(txn, 'cardio_preferences');
    final answers = _runningAnswers(running);
    final defaults = Map<String, dynamic>.from(
      previous['planning'] as Map? ?? {},
    );
    // Older drafts without the route question must not clear existing routes.
    // An explicitly confirmed empty list is a genuine removal.
    if (!running.confirmedAnswers.contains('routes') &&
        running.planning.favoriteRoutes.isEmpty) {
      (answers['planning'] as Map).remove('favoriteRoutes');
    }
    final merged = {
      ...previous,
      ...answers,
      'planning': {
        ...defaults,
        ...answers['planning'] as Map<String, dynamic>,
        // Existing profile defaults remain independent of this plan's goal.
        if (const {
          'runFaster',
          'runFurther',
          'firstDistance',
        }.contains(defaults['goal']))
          'goal': defaults['goal'],
        if (defaults['audio'] == null && running.planning.audio != null)
          'audio': running.planning.audio,
      },
    };
    ProfileReadiness.requireRunning(AthleteRunningProfile.fromJson(merged));
    await txn.insert('cardio_preferences', {
      'id': 0,
      'profile_json': jsonEncode(merged),
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  static Future<String> _revision(
    DatabaseExecutor txn,
    String id, {
    bool calendarOnly = false,
  }) async {
    final active =
        (await txn.query('active_training_plan')).firstOrNull?['plan_id'];
    final state = <Object?>[active, id];
    for (final plan in {id, if (active is String) active}) {
      final rows = await txn.query(
        'training_programs',
        where: 'id=?',
        whereArgs: [plan],
      );
      if (rows.isEmpty) continue;
      state.add(_json(rows.single['program_json'])..remove('_lastSave'));
      for (final table in const [
        'plan_slot_overrides',
        'strength_occurrence_parts',
        'strength_session_links',
        'cardio_occurrences',
      ]) {
        state.add(
          await txn.query(
            table,
            where: 'plan_id=?',
            whereArgs: [plan],
            orderBy:
                table == 'plan_slot_overrides'
                    ? 'slot_id,original_date'
                    : table == 'strength_session_links'
                    ? 'occurrence_id'
                    : 'id',
          ),
        );
      }
    }
    state.add(
      await txn.query(
        'activity_sessions',
        columns: ['id'],
        where: "status='active'",
        orderBy: 'id',
      ),
    );
    if (calendarOnly) return _digest(state);
    final user = UserTrainingProfile.fromJson(
      await _profileJson(txn, 'user_training_profile'),
    );
    final running = AthleteRunningProfile.fromJson(
      await _profileJson(txn, 'cardio_preferences'),
    );
    state.addAll([
      _strengthAnswers(user),
      _runningAnswers(running),
      await txn.query('selected_training_profile', columns: ['profile_id']),
      await txn.rawQuery('''
        SELECT p.id, p.name, e.equipment_code
        FROM training_profiles_v2 p LEFT JOIN training_profile_equipment e
          ON e.profile_id = p.id
        WHERE p.is_archived = 0 ORDER BY p.id, e.equipment_code
      '''),
    ]);
    return _digest(state);
  }

  static Future<bool> _alreadyApplied(
    Transaction txn,
    String id,
    String baseline,
    String operation,
    Object? receipt,
  ) async {
    final current = await _revision(txn, id);
    if (receipt is Map &&
        receipt['operation'] == operation &&
        receipt['revision'] == current) {
      return true;
    }
    if (current != baseline) throw StateError('stale_proposal');
    return false;
  }

  static Future<void> _recordSave(
    Transaction txn,
    String id,
    Map<String, dynamic> program,
    String operation,
  ) async {
    await txn.update(
      'training_programs',
      {
        'program_json': jsonEncode({
          ...program,
          '_lastSave': {
            'operation': operation,
            'revision': await _revision(txn, id),
          },
        }),
      },
      where: 'id=?',
      whereArgs: [id],
    );
  }

  static Future<Map<String, String>> _activeRuns(DatabaseExecutor txn) async {
    final links = <String, String>{};
    for (final row in await txn.rawQuery('''
      SELECT d.session_id, d.snapshot_json FROM cardio_session_details d
      JOIN activity_sessions a ON a.id=d.session_id WHERE a.status='active'
    ''')) {
      final id = _json(row['snapshot_json'])['occurrenceId'];
      if (id is String) links[id] = row['session_id'] as String;
    }
    return links;
  }

  Future<void> save(
    TrainingProgram program, {
    PlanProfileChanges? profiles,
    RunningPlanProposal? running,
    StrengthPlanProposal? strength,
    String locale = 'en',
    Map<String, String> strengthMoves = const {},
    Map<String, String> strengthReplacements = const {},
    Set<String> runningEdits = const {},
    Map<String, DateTime> runningOrigins = const {},
    DateTime? effectiveFrom,
    String? expectedRevision,
    List<ProgramEntry> carryOver = const [],
    String? draftId,
    bool manualRunning = false,
    bool activate = true,
  }) async {
    program.validate();
    if (strength?.workouts.isEmpty == true) strength = null;
    if (strength != null && !await CatalogRepository.instance.load()) {
      throw StateError('Catalog unavailable');
    }
    await db.transaction((txn) async {
      final todayDate = DateTime.now();
      final today = DateTime(todayDate.year, todayDate.month, todayDate.day);
      final cutoff = [
        today,
        DateTime(program.start.year, program.start.month, program.start.day),
        if (effectiveFrom != null)
          DateTime(effectiveFrom.year, effectiveFrom.month, effectiveFrom.day),
      ].reduce((a, b) => a.isAfter(b) ? a : b);
      final existing = await txn.query(
        'training_programs',
        where: 'id=?',
        whereArgs: [program.id],
      );
      final previousJson =
          existing.isEmpty ? null : _json(existing.single['program_json']);
      final old =
          previousJson == null ? null : TrainingProgram.fromJson(previousJson);
      String? operation;
      if (expectedRevision != null) {
        operation = _digest([
          expectedRevision,
          program.toJson(),
          profiles?.toJson(),
          strength?.toJson(),
          running?.request.toJson(),
          if (running != null)
            for (final o in running.occurrences)
              [o.id, dateKey(o.date), o.workout.toJson(), o.locked],
          strengthMoves,
          strengthReplacements,
          runningEdits.toList()..sort(),
          runningOrigins.map((id, date) => MapEntry(id, dateKey(date))),
          carryOver.map((e) => [e.planId, e.id, dateKey(e.date)]).toList(),
          dateKey(cutoff),
          manualRunning,
          activate,
        ]);
        if (await _alreadyApplied(
          txn,
          program.id,
          expectedRevision,
          operation,
          previousJson?['_lastSave'],
        )) {
          return;
        }
      }
      final active = await txn.query('active_training_plan', where: 'id=0');
      final newlyActivating =
          activate &&
          (active.isEmpty || active.single['plan_id'] != program.id);
      final manual =
          manualRunning ||
          running == null && old?.strengthSettings['manualRunning'] == true;
      final settings = {...program.strengthSettings}..remove('manualRunning');
      if (manual && program.hasRunning) settings['manualRunning'] = true;
      if (old?.strengthSettings['carryOverOrigins'] != null) {
        settings['carryOverOrigins'] =
            old!.strengthSettings['carryOverOrigins'];
      } else {
        settings.remove('carryOverOrigins');
      }
      program = program.copyWith(strengthSettings: settings);
      if (activate) await _applyProfiles(txn, program, profiles);
      await _requireProfiles(
        txn,
        strength:
            program.currentSlots.any(
              (s) => s.kind == 'strength' && s.workoutId == null,
            ) &&
            (newlyActivating ||
                old == null ||
                !old.currentSlots.any((s) => s.kind == 'strength')),
        running:
            program.hasRunning &&
            !manual &&
            (newlyActivating ||
                old == null ||
                !old.hasRunning ||
                running != null),
      );
      if (strength != null) {
        final rows = await txn.query('user_training_profile');
        final user = UserTrainingProfile.fromJson(
          rows.isEmpty ? {} : _json(rows.single['profile_json']),
        );
        final places = [
          for (final r in await txn.query(
            'training_profiles_v2',
            where: 'is_archived=0',
          ))
            TrainingProfileRecord(
              id: r['id'] as String,
              name: r['name'] as String,
              equipmentCodes: const {},
              createdAtUtc: today,
              updatedAtUtc: today,
            ),
        ];
        final missing = ProfileReadiness.strengthForGeneration(user, places);
        if (missing.isNotEmpty) throw ProfileIncomplete('strength', missing);
        if (strength.workouts.map((w) => w.slotId).toSet().length !=
                strength.workouts.length ||
            strength.workouts.any(
              (w) =>
                  !program.slots.any(
                    (s) =>
                        s.id == w.slotId &&
                        s.kind == 'strength' &&
                        (s.workoutId == null ||
                            s.workoutId == w.id ||
                            old?.slots.any(
                                  (oldSlot) =>
                                      oldSlot.id == s.id &&
                                      oldSlot.workoutId == s.workoutId,
                                ) ==
                                true),
                  ),
            ) ||
            strength.workouts.any(
              (w) =>
                  w.variants.map((v) => v.profileId).toSet().length !=
                      user.strengthPlaces.length ||
                  !w.variants
                      .map((v) => v.profileId)
                      .toSet()
                      .containsAll(user.strengthPlaces),
            )) {
          throw StateError('Proposal does not match plan and places');
        }
        program = program.copyWith(
          strengthSettings: {
            ...program.strengthSettings,
            'proposal': strength.toJson(),
          },
        );
        final bindings = await WorkoutPlanningRepository.writeGenerated(
          txn,
          strength,
          CatalogRepository.instance,
          locale,
          previous: {
            for (final s in old?.slots ?? const <ProgramSlot>[])
              if (s.workoutId != null) s.id: s.workoutId!,
          },
        );
        program = program.copyWith(
          slots: [
            for (final s in program.slots)
              if (bindings.containsKey(s.id))
                s.copyWith(workoutId: bindings[s.id])
              else
                s,
          ],
        );
      }
      final replacedSlotIds = <String, String>{};
      final existingWorkouts = old?.slots.map((s) => s.workoutId).toSet() ?? {};
      if (old != null) {
        final oldIds = old.slots.map((s) => s.id).toSet();
        final added =
            program.slots
                .where((s) => !oldIds.contains(s.id) && s.until == null)
                .toList();
        final slots = [
          for (final s in program.slots)
            if (added.contains(s) &&
                (s.from == null || s.from!.isBefore(cutoff)))
              s.copyWith(from: cutoff)
            else
              s,
        ];
        for (final previous in old.slots) {
          final index = slots.indexWhere((s) => s.id == previous.id);
          final candidate = index < 0 ? null : slots[index];
          // A deleted slot may still be in the draft as a closed series.
          final next =
              previous.until == null && candidate?.until != null
                  ? null
                  : candidate;
          final changed =
              next == null ||
              next.workoutId != previous.workoutId ||
              next.weekday != previous.weekday ||
              next.label != previous.label ||
              next.focus
                  .toSet()
                  .difference(previous.focus.toSet())
                  .isNotEmpty ||
              previous.focus
                  .toSet()
                  .difference(next.focus.toSet())
                  .isNotEmpty ||
              next.cycleWeek != previous.cycleWeek;
          if (!changed) continue;
          var firstChange = cutoff;
          final protected = await txn.rawQuery(
            '''SELECT l.occurrence_id FROM strength_session_links l
            JOIN activity_sessions s ON s.id=l.session_id WHERE l.plan_id=? AND l.occurrence_id LIKE ? AND s.status!='discarded' ''',
            [program.id, '${previous.id}:%'],
          );
          for (final link in protected) {
            final occurrence = link['occurrence_id'] as String;
            final date = DateTime.tryParse(
              occurrence.substring(previous.id.length + 1),
            );
            if (date != null && !date.isBefore(firstChange)) {
              firstChange = DateTime(date.year, date.month, date.day + 1);
            }
          }
          // An explicit appointment keeps its original workout even if the
          // default template for this weekday changes.
          if (previous.workoutId != null &&
              previous.workoutId != next?.workoutId) {
            await txn.update(
              'plan_slot_overrides',
              {'workout_id': previous.workoutId},
              where:
                  'plan_id=? AND slot_id=? AND original_date>=? AND workout_id IS NULL',
              whereArgs: [program.id, previous.id, dateKey(firstChange)],
            );
          }
          // A future slot with no history does not require a second identity.
          if (next != null &&
              protected.isEmpty &&
              !old.start.isBefore(firstChange) &&
              next.kind == previous.kind) {
            if (next.weekday != previous.weekday) {
              program = await _rebindSeries(
                txn,
                program,
                previous.id,
                next.id,
                firstChange,
                shift: next.weekday - previous.weekday,
              );
            }
            continue;
          }
          if (index >= 0) slots.removeAt(index);
          slots.add(
            previous.until != null && previous.until!.isBefore(firstChange)
                ? previous
                : previous.copyWith(
                  until: DateTime(
                    firstChange.year,
                    firstChange.month,
                    firstChange.day - 1,
                  ),
                ),
          );
          // Regeneration creates fresh IDs. Transfer exceptions to the new
          // series only for an unambiguous match on sport and recurrence.
          final regenerated =
              next == null && previous.until == null
                  ? added
                      .where(
                        (s) =>
                            s.weekday == previous.weekday &&
                            s.kind == previous.kind &&
                            s.cycleWeek == previous.cycleWeek,
                      )
                      .toList()
                  : const <ProgramSlot>[];
          if (next != null || regenerated.length == 1) {
            final newId =
                next == null ? regenerated.single.id : UuidV4.generate();
            replacedSlotIds[previous.id] = newId;
            program = await _rebindSeries(
              txn,
              program,
              previous.id,
              newId,
              firstChange,
              shift: (next?.weekday ?? previous.weekday) - previous.weekday,
            );
            if (next == null) {
              added.remove(regenerated.single);
              final i = slots.indexWhere((s) => s.id == newId);
              if (slots[i].from!.isBefore(firstChange)) {
                slots[i] = slots[i].copyWith(from: firstChange);
              }
            } else {
              slots.add(
                ProgramSlot(
                  id: newId,
                  weekday: next.weekday,
                  label: next.label,
                  workoutId: next.workoutId,
                  kind: next.kind,
                  focus: next.focus,
                  cycleWeek: next.cycleWeek,
                  from: firstChange,
                  until: next.until,
                ),
              );
            }
          }
        }
        program = program.copyWith(slots: slots);
      }
      if (strength != null || replacedSlotIds.isNotEmpty) {
        program = _bindProposal(program, replacedSlotIds);
      }
      for (final slot in program.currentSlots.where(
        (s) => s.workoutId != null,
      )) {
        if ((await txn.query(
              'workout_templates',
              where: 'id=? AND is_archived=0',
              whereArgs: [slot.workoutId],
            )).isEmpty &&
            !existingWorkouts.contains(slot.workoutId)) {
          throw StateError('workoutUnavailable');
        }
      }
      final now = DateTime.now().toUtc().millisecondsSinceEpoch;
      await txn.insert('training_plans', {
        'id': program.id,
        'name': program.name.trim(),
        'source_type': 'manual',
        'status': 'draft',
        'created_at_utc': now,
        'updated_at_utc': now,
      }, conflictAlgorithm: ConflictAlgorithm.ignore);
      await txn.update(
        'training_plans',
        {
          'name': program.name.trim(),
          'updated_at_utc': now,
          'starts_at_utc': program.start.toUtc().millisecondsSinceEpoch,
          'ends_at_utc': program.endDate?.toUtc().millisecondsSinceEpoch,
        },
        where: 'id=?',
        whereArgs: [program.id],
      );
      if (carryOver.isNotEmpty) {
        if (old != null ||
            !newlyActivating ||
            active.firstOrNull?['plan_id'] != carryOver.first.planId) {
          throw StateError('stale_proposal');
        }
        program = await _carryOver(txn, program, carryOver, cutoff);
      }
      await txn.insert('training_programs', {
        'id': program.id,
        'program_json': jsonEncode(program.toJson()),
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      final edits = <String, String>{...strengthMoves};
      for (final id in strengthReplacements.keys) {
        if (edits.containsKey(id)) continue;
        final separator = id.lastIndexOf(':');
        if (separator < 1) throw StateError('Invalid occurrence replacement');
        final originalSlot = id.substring(0, separator);
        final originalDate = id.substring(separator + 1);
        final saved = await txn.query(
          'plan_slot_overrides',
          where: 'plan_id=? AND slot_id=? AND original_date=?',
          whereArgs: [
            program.id,
            replacedSlotIds[originalSlot] ?? originalSlot,
            originalDate,
          ],
        );
        edits[id] =
            saved.isEmpty ? originalDate : saved.single['local_date'] as String;
      }
      for (final move in edits.entries) {
        final separator = move.key.lastIndexOf(':');
        if (separator < 0) throw StateError('Invalid occurrence move');
        final originalSlotId = move.key.substring(0, separator);
        final slotId = replacedSlotIds[originalSlotId] ?? originalSlotId;
        final originalDate = move.key.substring(separator + 1);
        if (originalDate.compareTo(dateKey(cutoff)) < 0 ||
            move.value.compareTo(dateKey(cutoff)) < 0) {
          throw StateError('stale_proposal');
        }
        await _requireUnstarted(txn, '$originalSlotId:$originalDate');
        final slot = program.slots.where((s) => s.id == slotId).firstOrNull;
        if (slot == null) throw StateError('stale_proposal');
        final replacement = strengthReplacements[move.key];
        if (replacement != null &&
            (await txn.query(
              'workout_templates',
              where: 'id=? AND primary_goal_code=? AND is_archived=0',
              whereArgs: [replacement, slot.kind],
            )).isEmpty) {
          throw StateError('Replacement must keep the sport');
        }
        final target = DateTime.parse(move.value);
        if (target.isBefore(
              DateTime(
                program.start.year,
                program.start.month,
                program.start.day,
              ),
            ) ||
            (program.endDate != null && target.isAfter(program.endDate!))) {
          throw StateError('Date outside plan');
        }
        await _writeOverride(txn, {
          'plan_id': program.id,
          'slot_id': slotId,
          'original_date': originalDate,
          'local_date': move.value,
          if (replacement != null) 'workout_id': replacement,
        });
      }
      final activeRuns = await _activeRuns(txn);
      if (running != null) {
        await txn.insert('cardio_plans', {
          'id': program.id,
          'request_json': jsonEncode(running.request.toJson()),
          'version': 2,
        }, conflictAlgorithm: ConflictAlgorithm.ignore);
        await txn.update(
          'cardio_plans',
          {'request_json': jsonEncode(running.request.toJson()), 'version': 2},
          where: 'id=?',
          whereArgs: [program.id],
        );
        // Preserve history, in-progress sessions and every explicitly edited/moved occurrence.
        final firstDay = dateKey(cutoff);
        for (final id in runningEdits) {
          final replacement =
              running.occurrences.where((o) => o.id == id).firstOrNull;
          if (replacement == null) {
            throw StateError('Missing edited occurrence');
          }
          if (dateKey(replacement.date).compareTo(firstDay) < 0 ||
              (program.endDate != null &&
                  replacement.date.isAfter(program.endDate!))) {
            throw StateError('Occurrence outside plan dates');
          }
          final rows = await txn.query(
            'cardio_occurrences',
            where: 'id=? AND plan_id=?',
            whereArgs: [id, program.id],
          );
          if (rows.isEmpty) continue; // New proposal, inserted below.
          final current = rows.single;
          if (current['status'] != 'planned' ||
              current['session_id'] != null ||
              activeRuns.containsKey(id) ||
              (current['local_date'] as String).compareTo(firstDay) < 0) {
            throw StateError('Protected occurrence');
          }
          final oldWorkout = CardioWorkout.fromJson(
            _json(current['workout_json']),
          );
          if (oldWorkout.sport != replacement.workout.sport) {
            throw StateError('Replacement must keep the sport');
          }
          replacement.workout.validate();
          final lockDate =
              current['locked'] == 1 ||
              replacement.locked ||
              current['local_date'] != dateKey(replacement.date) ||
              !isRunTargetChange(oldWorkout, replacement.workout);
          await txn.insert(
            'cardio_occurrence_origins',
            {'occurrence_id': id, 'original_date': current['local_date']},
            conflictAlgorithm: ConflictAlgorithm.ignore,
          );
          await txn.update(
            'cardio_occurrences',
            {
              'local_date': dateKey(replacement.date),
              'workout_json': jsonEncode(replacement.workout.toJson()),
              'locked': lockDate ? 1 : 0,
            },
            where: 'id=?',
            whereArgs: [id],
          );
        }
        final rows = await txn.rawQuery(
          '''
          SELECT c.id, c.status, c.locked, c.session_id, c.local_date, o.original_date, c.workout_json
          FROM cardio_occurrences c
          LEFT JOIN cardio_occurrence_origins o ON o.occurrence_id=c.id
          WHERE c.plan_id=?
        ''',
          [program.id],
        );
        final removable = <String>{};
        final protected = <String>{};
        final dates = <String>{};
        for (final row in rows) {
          final id = row['id'] as String;
          final date = row['local_date'] as String;
          if (!manual &&
              row['status'] == 'planned' &&
              row['locked'] == 0 &&
              row['session_id'] == null &&
              !activeRuns.containsKey(id) &&
              date.compareTo(firstDay) >= 0 &&
              !_hasManualTarget(row)) {
            removable.add(id);
          } else {
            protected.add(id);
            dates.add(date);
            if (row['original_date'] is String) {
              dates.add(row['original_date'] as String);
            }
          }
        }
        if (manual &&
            running.occurrences.any(
              (o) =>
                  !protected.contains(o.id) &&
                  (!o.locked ||
                      dateKey(o.date).compareTo(firstDay) < 0 ||
                      program.endDate != null &&
                          o.date.isAfter(program.endDate!)),
            )) {
          throw StateError('invalid_manual_run');
        }
        final replacements =
            running.occurrences
                .where(
                  (o) =>
                      (program.endDate == null ||
                          !o.date.isAfter(program.endDate!)) &&
                      dateKey(o.date).compareTo(firstDay) >= 0 &&
                      !protected.contains(o.id) &&
                      (removable.contains(o.id) ||
                          o.locked ||
                          runningEdits.contains(o.id) ||
                          !dates.contains(dateKey(o.date))),
                )
                .toList();
        if (removable.isNotEmpty && replacements.isEmpty) {
          throw StateError('stale_proposal');
        }
        await _deleteRuns(txn, removable);
        for (final o in replacements) {
          o.workout.validate();
          await txn.insert('cardio_occurrences', {
            'id': o.id,
            'plan_id': program.id,
            'local_date': dateKey(o.date),
            'workout_json': jsonEncode(o.workout.toJson()),
            'locked': o.locked ? 1 : 0,
          });
          await txn.insert('cardio_occurrence_origins', {
            'occurrence_id': o.id,
            'original_date': dateKey(runningOrigins[o.id] ?? o.date),
          });
        }
      } else if (!program.hasRunning && old?.hasRunning == true) {
        final rows = await txn.query(
          'cardio_occurrences',
          columns: ['id', 'workout_json'],
          where:
              "plan_id=? AND status='planned' AND locked=0 AND session_id IS NULL AND local_date>=?",
          whereArgs: [program.id, dateKey(cutoff)],
        );
        await _deleteRuns(
          txn,
          rows
              .where((row) => !_hasManualTarget(row))
              .map((row) => row['id'] as String)
              .where((id) => !activeRuns.containsKey(id)),
        );
      }
      if (activate) await _activate(txn, program.id);
      for (final key in {
        if (draftId != null) draftId else 'plan:${program.id}',
        if (strength != null) 'strength-plan:${program.id}',
        if (running != null) 'running-plan:${program.id}',
      }) {
        await txn.delete('setup_drafts', where: 'id=?', whereArgs: [key]);
      }
      if (draftId == null && old == null) {
        // Legacy drafts share a global key. A different draft must survive.
        final drafts = await txn.query('setup_drafts', where: "id='plan:new'");
        if (drafts.isNotEmpty) {
          final draft = _json(drafts.single['payload_json'])['program'];
          if (draft is Map && draft['id'] == program.id) {
            await txn.delete('setup_drafts', where: "id='plan:new'");
          }
        }
      }
      if (operation != null) {
        await _recordSave(txn, program.id, program.toJson(), operation);
      }
    });
  }

  static bool _hasManualTarget(Map<String, Object?> row) =>
      CardioWorkout.fromJson(
        _json(row['workout_json']),
      ).steps.any((s) => s.targetSource == 'manual');

  static Future<void> _deleteRuns(
    DatabaseExecutor txn,
    Iterable<String> ids,
  ) async {
    // Stay below the SQLite host parameter limit even on older devices.
    final items = ids.toList();
    for (var i = 0; i < items.length; i += 500) {
      final chunk = items.skip(i).take(500).toList();
      await txn.delete(
        'cardio_occurrences',
        where: 'id IN (${List.filled(chunk.length, '?').join(',')})',
        whereArgs: chunk,
      );
    }
  }

  Future<void> activate(
    String id, {
    PlanProfileChanges? profiles,
    String? expectedRevision,
  }) => db.transaction((txn) async {
    final rows = await txn.query(
      'training_programs',
      where: 'id=?',
      whereArgs: [id],
    );
    if (rows.isEmpty) throw StateError('Plan not found');
    final json = _json(rows.single['program_json']);
    final p = TrainingProgram.fromJson(json);
    String? operation;
    if (expectedRevision != null) {
      operation = _digest([
        'activate',
        id,
        expectedRevision,
        profiles?.toJson(),
      ]);
      if (await _alreadyApplied(
        txn,
        id,
        expectedRevision,
        operation,
        json['_lastSave'],
      )) {
        return;
      }
    }
    if (profiles != null) await _applyProfiles(txn, p, profiles);
    await _requireProfiles(
      txn,
      strength: p.currentSlots.any(
        (s) => s.kind == 'strength' && s.workoutId == null,
      ),
      running: p.hasRunning && p.strengthSettings['manualRunning'] != true,
    );
    await _activate(txn, id);
    await txn.delete(
      'setup_drafts',
      where: 'id=?',
      whereArgs: ['activate:$id'],
    );
    if (operation != null) await _recordSave(txn, id, json, operation);
  });

  Future<void> addCardioOccurrence(
    TrainingProgram program,
    DateTime date,
    CardioWorkout workout,
  ) async {
    workout.validate();
    if (date.isBefore(
          DateTime(program.start.year, program.start.month, program.start.day),
        ) ||
        (program.endDate != null && date.isAfter(program.endDate!))) {
      throw const FormatException('Date outside plan');
    }
    await db.transaction((txn) async {
      await requireEditablePlan(txn, program.id);
      final rows = await txn.query(
        'training_programs',
        where: 'id=?',
        whereArgs: [program.id],
      );
      if (rows.isEmpty) throw StateError('Plan not found');
      final current = TrainingProgram.fromJson(
        _json(rows.single['program_json']),
      );
      if (calendarDays(date, current.start) < 0 ||
          (current.endDate != null &&
              calendarDays(date, current.endDate!) > 0)) {
        throw const FormatException('Date outside plan');
      }
      await _insertManualRun(txn, current, date, workout);
    });
  }

  static Future<String> _insertManualRun(
    DatabaseExecutor txn,
    TrainingProgram program,
    DateTime date,
    CardioWorkout workout,
  ) async {
    final id = UuidV4.generate();
    await txn.insert('cardio_plans', {
      'id': program.id,
      'request_json': jsonEncode(
        RunningPlanRequest(
          targetMeters: program.targetMeters,
          startDate: program.start,
        ).toJson(),
      ),
    }, conflictAlgorithm: ConflictAlgorithm.ignore);
    await txn.insert('cardio_occurrences', {
      'id': id,
      'plan_id': program.id,
      'local_date': dateKey(date),
      'workout_json': jsonEncode(workout.toJson()),
      'locked': 1,
    });
    return id;
  }

  /// Only explicit exceptions are transferable. A recurring slot cannot
  /// silently become a new series simply because it has a workout assigned.
  Future<List<ProgramEntry>> carryOverOptions(
    TrainingProgram previous, {
    DateTime? from,
  }) => db.transaction(
    (txn) => _carryOverOptions(txn, previous, from ?? DateTime.now()),
  );

  static Future<List<ProgramEntry>> _carryOverOptions(
    DatabaseExecutor txn,
    TrainingProgram previous,
    DateTime from,
  ) async {
    final first = dateKey(from);
    final dates = await txn.rawQuery(
      '''
      SELECT local_date FROM cardio_occurrences
        WHERE plan_id=? AND locked=1 AND status='planned' AND local_date>=?
      UNION SELECT local_date FROM plan_slot_overrides
        WHERE plan_id=? AND local_date>=?
      UNION SELECT local_date FROM strength_occurrence_parts
        WHERE plan_id=? AND local_date>=?
    ''',
      [previous.id, first, previous.id, first, previous.id, first],
    );
    final singles = {
      for (final s in previous.slots)
        if (s.from != null &&
            s.until == s.from &&
            dateKey(s.from!).compareTo(first) >= 0)
          s.id: s.from!,
    };
    final days = {
      for (final row in dates) DateTime.parse(row['local_date'] as String),
      ...singles.values,
    };
    if (days.isEmpty) return [];
    final overrides = {
      for (final row in await txn.query(
        'plan_slot_overrides',
        where: 'plan_id=? AND local_date>=?',
        whereArgs: [previous.id, first],
      ))
        '${row['slot_id']}:${row['original_date']}',
    };
    final firstDate = days.reduce((a, b) => a.isBefore(b) ? a : b);
    final lastDate = days.reduce((a, b) => a.isAfter(b) ? a : b);
    final entries = await _entries(
      txn,
      previous,
      firstDate,
      DateTime(lastDate.year, lastDate.month, lastDate.day + 1),
    );
    return entries
        .where(
          (e) =>
              !e.completed &&
              e.sessionId == null &&
              !e.needsWorkout &&
              (e.cardio?.locked == true ||
                  e.splitSourceId != null ||
                  singles.containsKey(e.slotId) ||
                  overrides.contains(e.id)),
        )
        .toList();
  }

  static Future<TrainingProgram> _carryOver(
    DatabaseExecutor txn,
    TrainingProgram program,
    List<ProgramEntry> selected,
    DateTime cutoff,
  ) async {
    final rows = await txn.query(
      'training_programs',
      where: 'id=?',
      whereArgs: [selected.first.planId],
    );
    if (rows.isEmpty) throw StateError('stale_proposal');
    final source = TrainingProgram.fromJson(_json(rows.single['program_json']));
    final candidates = {
      for (final entry in await _carryOverOptions(txn, source, cutoff))
        entry.id: entry,
    };
    final origins = <String, String>{};
    final previous = source.strengthSettings['carryOverOrigins'] as Map?;
    final extra = <ProgramSlot>[];
    final weeks = <DateTime, List<ProgramEntry>>{};
    for (final request in selected) {
      final entry = candidates.remove(request.id);
      if (entry == null ||
          request.planId != entry.planId ||
          request.date != entry.date ||
          request.workoutId != entry.workoutId ||
          jsonEncode(request.cardio?.workout.toJson()) !=
              jsonEncode(entry.cardio?.workout.toJson())) {
        throw StateError('stale_proposal');
      }
      final date = entry.date;
      if ((program.endDate != null && date.isAfter(program.endDate!)) ||
          (entry.cardio != null
              ? !program.hasRunning
              : !program.currentSlots.any((s) => s.kind == entry.kind))) {
        throw StateError('carry_over_conflict');
      }
      final origin =
          previous?[entry.id] as String? ??
          jsonEncode([entry.planId, entry.id]);
      if (entry.cardio != null) {
        final id = await _insertManualRun(
          txn,
          program,
          date,
          entry.cardio!.workout,
        );
        origins[id] = origin;
        continue;
      }
      // Reuse a free placement of the same sport in this week only. The
      // following week and all of the source plan stay untouched.
      final monday = DateTime(
        date.year,
        date.month,
        date.day - date.weekday + 1,
      );
      final week =
          weeks[monday] ??= await _entries(
            txn,
            program,
            monday,
            DateTime(monday.year, monday.month, monday.day + 7),
          );
      final slots = week.where(
        (s) =>
            s.kind == entry.kind &&
            !s.completed &&
            s.sessionId == null &&
            !origins.containsKey(s.id),
      );
      final slot =
          slots.where((s) => s.date == date).firstOrNull ?? slots.firstOrNull;
      if (slot == null) {
        final single = ProgramSlot(
          weekday: date.weekday,
          label: entry.name,
          workoutId: entry.workoutId,
          kind: entry.kind,
          from: date,
          until: date,
        );
        extra.add(single);
        origins['${single.id}:${dateKey(date)}'] = origin;
      } else {
        await _writeOverride(txn, {
          'plan_id': program.id,
          'slot_id': slot.slotId,
          'original_date': dateKey(slot.originalDate!),
          'local_date': dateKey(date),
          'workout_id': entry.workoutId,
        });
        origins[slot.id] = origin;
      }
    }
    return program.copyWith(
      slots: [...program.slots, ...extra],
      strengthSettings: {
        ...program.strengthSettings,
        'carryOverOrigins': origins,
      },
    );
  }

  Future<void> _requireProfiles(
    Transaction txn, {
    required bool strength,
    required bool running,
  }) async {
    if (running) {
      final rows = await txn.query('cardio_preferences');
      ProfileReadiness.requireRunning(
        AthleteRunningProfile.fromJson(
          rows.isEmpty ? {} : _json(rows.single['profile_json']),
        ),
      );
    }
    if (strength) {
      final rows = await txn.query('user_training_profile');
      final p = UserTrainingProfile.fromJson(
        rows.isEmpty ? {} : _json(rows.single['profile_json']),
      );
      final places = await txn.query(
        'training_profiles_v2',
        where: 'id=? AND is_archived=0',
        whereArgs: [p.strengthProfileId ?? ''],
      );
      final missing = ProfileReadiness.strengthStatus(
        p,
        hasPlace: places.isNotEmpty,
      );
      if (missing.isNotEmpty) {
        throw ProfileIncomplete('strength', missing);
      }
    }
  }

  Future<void> _activate(Transaction txn, String id) async {
    final active =
        (await txn.query('active_training_plan')).firstOrNull?['plan_id'];
    if (active != null &&
        active != id &&
        (await txn.query(
          'activity_sessions',
          columns: ['id'],
          where: "status='active'",
          limit: 1,
        )).isNotEmpty) {
      throw StateError('active_session');
    }
    if ((await txn.query(
      'training_programs',
      where: 'id=?',
      whereArgs: [id],
    )).isEmpty) {
      throw StateError('Plan not found');
    }
    await txn.update(
      'training_plans',
      {'status': 'archived'},
      where: "status='active' AND id!=?",
      whereArgs: [id],
    );
    await txn.update(
      'training_plans',
      {'status': 'active'},
      where: 'id=?',
      whereArgs: [id],
    );
    await txn.insert('active_training_plan', {
      'id': 0,
      'plan_id': id,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<List<ProgramEntry>> entries(
    TrainingProgram p,
    DateTime from,
    DateTime to,
  ) => db.transaction((txn) => _entries(txn, p, from, to));

  /// A copied appointment and its source share completion, never a second
  /// activity row. Preserve this across reactivation and chains of restarts.
  static Future<Map<String, Map<String, Object?>>> fulfilledCopies(
    DatabaseExecutor txn,
    String planId,
  ) async {
    final roots = <String, String>{};
    final local = <String, String>{};
    for (final row in await txn.rawQuery('''
      SELECT id, program_json FROM training_programs
      WHERE program_json LIKE '%"carryOverOrigins":%'
    ''')) {
      final settings = _json(row['program_json'])['strengthSettings'] as Map?;
      final origins = settings?['carryOverOrigins'];
      if (origins is! Map) continue;
      for (final copy in origins.entries) {
        final root = copy.value as String;
        roots[jsonEncode([row['id'], copy.key])] = root;
        final original = jsonDecode(root) as List;
        if (row['id'] == planId) local[root] = copy.key as String;
        if (original.first == planId) local[root] = original.last as String;
      }
    }
    if (local.isEmpty) return {};
    final result = <String, Map<String, Object?>>{};
    for (final row in await txn.rawQuery('''
      SELECT c.plan_id, c.id AS occurrence_id, c.session_id AS id, c.status, NULL AS selection_snapshot
      FROM cardio_occurrences c WHERE c.status='completed' OR (c.status='skipped' AND c.session_id IS NOT NULL)
      UNION ALL
      SELECT l.plan_id, l.occurrence_id, s.id, s.status, s.selection_snapshot
      FROM strength_session_links l JOIN activity_sessions s ON s.id=l.session_id
      WHERE s.status='completed'
    ''')) {
      if (row['plan_id'] == planId) continue;
      final key = jsonEncode([row['plan_id'], row['occurrence_id']]);
      final id = local[roots[key] ?? key];
      if (id != null) result[id] = row;
    }
    return result;
  }

  static Future<List<ProgramEntry>> _entries(
    DatabaseExecutor db,
    TrainingProgram p,
    DateTime from,
    DateTime to,
  ) async {
    // Calendar bounds are local civil dates, including UTC dates restored from drafts.
    from = DateTime(from.year, from.month, from.day);
    to = DateTime(to.year, to.month, to.day);
    final result = <ProgramEntry>[];
    final fulfilled = await fulfilledCopies(db, p.id);
    final overrides = await db.query(
      'plan_slot_overrides',
      where: 'plan_id=?',
      whereArgs: [p.id],
    );
    final links = await db.rawQuery(
      '''SELECT l.occurrence_id,s.* FROM strength_session_links l
      JOIN activity_sessions s ON s.id=l.session_id WHERE l.plan_id=? AND s.status!='discarded' ''',
      [p.id],
    );
    final parts = await db.query(
      'strength_occurrence_parts',
      where: 'plan_id=?',
      whereArgs: [p.id],
    );
    final sessions = await db.query(
      'activity_sessions',
      where: """status='completed' AND started_at_utc>=? AND started_at_utc<?
          AND workout_id IS NOT NULL
          AND (selection_snapshot IS NULL OR selection_snapshot NOT LIKE '%"explicitLink":true%')
          AND NOT EXISTS (SELECT 1 FROM strength_session_links l
          WHERE l.session_id=activity_sessions.id)""",
      whereArgs: [from.millisecondsSinceEpoch, to.millisecondsSinceEpoch],
    );
    final names = {
      for (final w in await db.query(
        'workout_templates',
        where: 'is_archived=0',
      ))
        w['id']: w['name'],
    };
    final monday = DateTime(
      p.start.year,
      p.start.month,
      p.start.day - p.start.weekday + 1,
    );
    bool occurs(ProgramSlot s, DateTime date) =>
        !date.isBefore(DateTime(p.start.year, p.start.month, p.start.day)) &&
        (p.endDate == null || !date.isAfter(p.endDate!)) &&
        date.weekday == s.weekday &&
        (s.from == null || !date.isBefore(s.from!)) &&
        (s.until == null || !date.isAfter(s.until!)) &&
        (s.cycleWeek == 0 ||
            (calendarDays(date, monday) ~/ 7) % 2 + 1 == s.cycleWeek);
    final consumedSessions = <Object?>{};
    ProgramEntry strength(
      ProgramSlot slot,
      DateTime original,
      DateTime date, {
      String? partId,
      String? splitSourceId,
    }) {
      final id = partId ?? '${slot.id}:${dateKey(original)}';
      final linked = links.where((r) => r['occurrence_id'] == id).firstOrNull;
      final candidates =
          sessions
              .where(
                (r) =>
                    !consumedSessions.contains(r['id']) &&
                    slot.workoutId != null &&
                    r['workout_id'] == slot.workoutId &&
                    dateKey(
                          DateTime.fromMillisecondsSinceEpoch(
                            r['started_at_utc'] as int,
                          ),
                        ) ==
                        dateKey(date),
              )
              .toList();
      // Never assign one of several identical same-day workouts by arbitrary order.
      final sameDaySlots =
          p.slots
              .where((s) => s.workoutId == slot.workoutId && occurs(s, date))
              .length;
      final match =
          linked ??
          fulfilled[id] ??
          (candidates.length == 1 && sameDaySlots <= 1
              ? candidates.single
              : null);
      if (match != null) consumedSessions.add(match['id']);
      final work = SessionWork.strength(match);
      final confirmed =
          SessionWork.decode(match?['selection_snapshot'])['confirmed'] == true;
      return ProgramEntry(
        id: id,
        planId: p.id,
        date: date,
        originalDate: original,
        slotId: slot.id,
        name:
            match?['name_snapshot'] as String? ??
            names[slot.workoutId] as String? ??
            slot.label,
        kind: slot.kind,
        workoutId:
            match != null || names.containsKey(slot.workoutId)
                ? slot.workoutId
                : null,
        completed:
            match?['status'] == 'completed' && (!work.partial || confirmed),
        partial: work.partial,
        progress: work.fraction,
        strengthSessionId: work.legacyId,
        strengthTimestamp: work.timestamp,
        sessionId: match?['id'] as String?,
        splitSourceId: splitSourceId,
      );
    }

    for (
      var date = from;
      date.isBefore(to);
      date = DateTime(date.year, date.month, date.day + 1)
    ) {
      for (final slot in p.slots.where((s) => occurs(s, date))) {
        if (parts.any(
          (r) => r['source_occurrence_id'] == '${slot.id}:${dateKey(date)}',
        )) {
          continue;
        }
        if (!overrides.any(
          (o) => o['slot_id'] == slot.id && o['original_date'] == dateKey(date),
        )) {
          result.add(strength(slot, date, date));
        }
      }
    }
    for (final o in overrides) {
      final date = DateTime.parse(o['local_date'] as String),
          original = DateTime.parse(o['original_date'] as String);
      final slot = p.slots.where((s) => s.id == o['slot_id']).firstOrNull;
      if (parts.any(
        (r) =>
            r['source_occurrence_id'] ==
            '${o['slot_id']}:${o['original_date']}',
      )) {
        continue;
      }
      if (slot != null && !date.isBefore(from) && date.isBefore(to)) {
        final entry = strength(
          o['workout_id'] == null
              ? slot
              : slot.copyWith(workoutId: o['workout_id'] as String),
          original,
          date,
        );
        if (p.endDate == null ||
            !date.isAfter(p.endDate!) ||
            entry.sessionId != null) {
          result.add(entry);
        }
      }
    }
    for (final part in parts) {
      final date = DateTime.parse(part['local_date'] as String);
      if (date.isBefore(from) || !date.isBefore(to)) continue;
      final slot = p.slots.where((s) => s.id == part['slot_id']).firstOrNull;
      if (slot == null) continue;
      final entry = strength(
        slot.copyWith(workoutId: part['workout_id'] as String),
        DateTime.parse(part['original_date'] as String),
        date,
        partId: part['id'] as String,
        splitSourceId: part['source_occurrence_id'] as String,
      );
      if (p.endDate == null ||
          !date.isAfter(p.endDate!) ||
          entry.sessionId != null) {
        result.add(entry);
      }
    }
    // A shortened plan never hides a session that was already started.
    for (final link in links) {
      final id = link['occurrence_id'] as String;
      if (result.any((e) => e.id == id)) continue;
      final slot = p.slots.where((s) => id.startsWith('${s.id}:')).firstOrNull;
      if (slot == null) continue;
      final original = DateTime.tryParse(id.substring(slot.id.length + 1));
      if (original == null) continue;
      final moved =
          overrides
              .where(
                (o) =>
                    o['slot_id'] == slot.id &&
                    o['original_date'] == dateKey(original),
              )
              .firstOrNull;
      final date =
          moved == null
              ? original
              : DateTime.parse(moved['local_date'] as String);
      if (!date.isBefore(from) && date.isBefore(to)) {
        result.add(strength(slot, original, date));
      }
    }
    final activeRuns = await _activeRuns(db);
    final runs = await db.query(
      'cardio_occurrences',
      where: 'plan_id=? AND local_date>=? AND local_date<?',
      whereArgs: [p.id, dateKey(from), dateKey(to)],
      orderBy: 'local_date,id',
    );
    final runWork = await SessionWork.runs(
      db,
      runs
          .map((r) => r['session_id'] ?? fulfilled[r['id']]?['id'])
          .whereType<String>(),
    );
    for (final r in runs) {
      final o = ScheduledCardioWorkout(
        id: r['id'] as String,
        planId: p.id,
        date: DateTime.parse(r['local_date'] as String),
        workout: CardioWorkout.fromJson(_json(r['workout_json'])),
        status:
            fulfilled[r['id']]?['status'] as String? ?? r['status'] as String,
        locked: r['locked'] == 1,
        sessionId:
            r['session_id'] as String? ??
            activeRuns[r['id']] ??
            fulfilled[r['id']]?['id'] as String?,
      );
      if (p.endDate != null &&
          o.date.isAfter(p.endDate!) &&
          o.status == 'planned' &&
          o.sessionId == null) {
        continue;
      }
      result.add(
        ProgramEntry(
          id: o.id,
          planId: p.id,
          date: o.date,
          name: o.workout.name,
          kind: 'running',
          cardio: o,
          completed: o.status == 'completed',
          partial:
              o.sessionId != null &&
              (o.status == 'skipped' || runWork[o.sessionId]?.partial == true),
          progress: runWork[o.sessionId]?.fraction,
          sessionId: o.sessionId,
        ),
      );
    }
    result.sort((a, b) {
      final d = a.date.compareTo(b.date);
      return d == 0 ? a.id.compareTo(b.id) : d;
    });
    return result;
  }

  static Future<void> _writeOverride(
    DatabaseExecutor txn,
    Map<String, Object?> values,
  ) async {
    final keys = values.keys.toList();
    await txn.rawInsert(
      'INSERT INTO plan_slot_overrides (${keys.join(',')}) VALUES (${List.filled(keys.length, '?').join(',')}) '
      'ON CONFLICT(plan_id,slot_id,original_date) DO UPDATE SET local_date=excluded.local_date'
      '${values.containsKey('workout_id') ? ', workout_id=excluded.workout_id' : ''}',
      keys.map((k) => values[k]).toList(),
    );
    if (values['original_date'] == values['local_date']) {
      // Returning to the original day must not turn a plain recurring slot
      // into a fixed exception. Explicit workout replacements still apply.
      await txn.delete(
        'plan_slot_overrides',
        where:
            'plan_id=? AND slot_id=? AND original_date=? AND workout_id IS NULL',
        whereArgs: [
          values['plan_id'],
          values['slot_id'],
          values['original_date'],
        ],
      );
    }
  }

  static Future<TrainingProgram> _requireCurrentEntry(
    DatabaseExecutor txn,
    ProgramEntry expected,
  ) async {
    final rows = await txn.query(
      'training_programs',
      where: 'id=?',
      whereArgs: [expected.planId],
    );
    if (rows.isEmpty) throw StateError('stale_proposal');
    final plan = TrainingProgram.fromJson(_json(rows.single['program_json']));
    final day = expected.date;
    final entries = await _entries(
      txn,
      plan,
      day,
      DateTime(day.year, day.month, day.day + 1),
    );
    final current = entries.where((e) => e.id == expected.id).firstOrNull;
    if (current == null ||
        current.sessionId != null ||
        current.completed ||
        current.kind != expected.kind ||
        (current.originalDate == null
                ? null
                : dateKey(current.originalDate!)) !=
            (expected.originalDate == null
                ? null
                : dateKey(expected.originalDate!)) ||
        current.workoutId != expected.workoutId ||
        current.slotId != expected.slotId ||
        current.splitSourceId != expected.splitSourceId ||
        current.cardio?.locked != expected.cardio?.locked ||
        jsonEncode(current.cardio?.workout.toJson()) !=
            jsonEncode(expected.cardio?.workout.toJson())) {
      throw StateError('stale_proposal');
    }
    return plan;
  }

  static const transferWeeks = 12;

  /// A restart can archive a previously selected plan while the chooser is open.
  static Future<void> requireEditablePlan(
    DatabaseExecutor txn,
    String id,
  ) async {
    final rows = await txn.query(
      'training_plans',
      columns: ['status'],
      where: 'id=?',
      whereArgs: [id],
    );
    if (rows.isEmpty || rows.single['status'] == 'archived') {
      throw StateError('stale_proposal');
    }
  }

  Future<List<ProgramEntry>> matchingStrengthOccurrences(
    ProgramEntry original,
  ) => db.transaction((txn) async {
    await requireEditablePlan(txn, original.planId);
    final plan = await _requireCurrentEntry(txn, original);
    return _matchingStrength(txn, plan, original);
  });

  static Future<List<ProgramEntry>> _matchingStrength(
    DatabaseExecutor txn,
    TrainingProgram plan,
    ProgramEntry original,
  ) async {
    final slot = plan.slots.where((s) => s.id == original.slotId).firstOrNull;
    if (slot == null ||
        slot.kind != 'strength' ||
        slot.workoutId == null ||
        slot.workoutId != original.workoutId ||
        original.splitSourceId != null ||
        (slot.until != null && slot.from == slot.until)) {
      return [];
    }
    final exceptions = {
      for (final row in await txn.query(
        'plan_slot_overrides',
        columns: ['original_date'],
        where: 'plan_id=? AND slot_id=?',
        whereArgs: [plan.id, slot.id],
      ))
        row['original_date'],
    };
    if (exceptions.contains(dateKey(original.originalDate!))) return [];
    final day = original.date;
    final today = dateKey(DateTime.now());
    final entries = await _entries(
      txn,
      plan,
      DateTime(day.year, day.month, day.day + 1),
      DateTime(day.year, day.month, day.day + 7 * transferWeeks + 1),
    );
    return entries
        .where(
          (e) =>
              e.slotId == slot.id &&
              e.workoutId == slot.workoutId &&
              e.splitSourceId == null &&
              !e.completed &&
              e.sessionId == null &&
              !exceptions.contains(dateKey(e.originalDate!)) &&
              dateKey(e.date).compareTo(today) >= 0,
        )
        .toList();
  }

  static Future<void> requireCurrentCalendar(
    DatabaseExecutor txn,
    String planId,
    String expectedRevision,
  ) async {
    if (await _revision(txn, planId) != expectedRevision) {
      throw StateError('stale_proposal');
    }
  }

  Future<void> replaceStrengthOccurrence(
    TrainingProgram p,
    ProgramEntry e,
    String workoutId, {
    List<ProgramEntry> also = const [],
    Future<String> Function(DatabaseExecutor txn)? createReplacement,
  }) async {
    if (e.completed ||
        e.sessionId != null ||
        e.slotId == null ||
        e.originalDate == null) {
      throw StateError('Protected occurrence');
    }
    await db.transaction((txn) async {
      if (p.id != e.planId) throw StateError('stale_proposal');
      await requireEditablePlan(txn, p.id);
      final current = await _requireCurrentEntry(txn, e);
      final selected = [e];
      if (also.isNotEmpty) {
        final available = {
          for (final entry in await _matchingStrength(txn, current, e))
            entry.id: entry,
        };
        for (final expected in also) {
          final entry = available.remove(expected.id);
          if (entry == null ||
              entry.planId != expected.planId ||
              entry.workoutId != expected.workoutId ||
              dateKey(entry.date) != dateKey(expected.date)) {
            throw StateError('stale_proposal');
          }
          selected.add(entry);
        }
      }
      if (createReplacement != null && workoutId != e.workoutId) {
        throw StateError('stale_proposal');
      }
      // Build a detached workout only after every selected date was checked.
      // A failure of the copy or any date rolls back the entire operation.
      final replacementId =
          createReplacement == null ? workoutId : await createReplacement(txn);
      if ((await txn.query(
        'workout_templates',
        where: 'id=? AND is_archived=0 AND primary_goal_code=?',
        whereArgs: [replacementId, e.kind],
      )).isEmpty) {
        throw StateError('Workout unavailable');
      }
      if (e.splitSourceId != null) {
        await txn.update(
          'strength_occurrence_parts',
          {'workout_id': replacementId},
          where: 'id=?',
          whereArgs: [e.id],
        );
        if (e.workoutId case final oldId?) {
          await _releaseStrengthCopy(txn, oldId);
        }
      } else {
        for (final entry in selected) {
          await _writeOverride(txn, {
            'plan_id': p.id,
            'slot_id': entry.slotId,
            'original_date': dateKey(entry.originalDate!),
            'local_date': dateKey(entry.date),
            'workout_id': replacementId,
          });
        }
      }
    });
  }

  Future<void> moveStrength(
    TrainingProgram p,
    ProgramEntry entry,
    DateTime date, {
    required bool future,
  }) async {
    if (entry.completed ||
        entry.sessionId != null ||
        entry.slotId == null ||
        entry.planId != p.id ||
        entry.originalDate == null) {
      throw StateError('Completed or invalid entry');
    }
    final original = entry.originalDate!;
    if (p.endDate != null && date.isAfter(p.endDate!)) {
      throw StateError('Date is after plan end');
    }
    if (dateKey(date).compareTo(dateKey(p.start)) < 0) {
      throw StateError('Date is before plan start');
    }
    await db.transaction((txn) async {
      p = await _requireCurrentEntry(txn, entry);
      if (calendarDays(date, p.start) < 0 ||
          (p.endDate != null && calendarDays(date, p.endDate!) > 0)) {
        throw StateError('outside_plan');
      }
      if (entry.splitSourceId != null) {
        if (future) throw StateError('A split only applies to this week');
        await txn.update(
          'strength_occurrence_parts',
          {'local_date': dateKey(date)},
          where: 'id=?',
          whereArgs: [entry.id],
        );
        return;
      }
      if (future) {
        final old = p.slots.firstWhere((s) => s.id == entry.slotId);
        if (old.until != null) {
          throw StateError('A fixed or superseded slot has no future series');
        }
        final end = p.endDate;
        if (end != null) {
          final interval = old.cycleWeek == 0 ? 7 : 14;
          final lastOffset =
              (calendarDays(end, original) ~/ interval) * interval;
          if (lastOffset > calendarDays(end, date)) {
            throw StateError('outside_plan');
          }
        }
        final linked = await txn.rawQuery(
          '''SELECT l.occurrence_id FROM strength_session_links l
          JOIN activity_sessions a ON a.id=l.session_id
          LEFT JOIN strength_occurrence_parts part ON part.id=l.occurrence_id
          WHERE l.plan_id=? AND a.status!='discarded' AND
          ((l.occurrence_id LIKE ? AND substr(l.occurrence_id,?)>=?) OR
           (part.slot_id=? AND part.original_date>=?))''',
          [
            p.id,
            '${old.id}:%',
            old.id.length + 2,
            dateKey(original),
            old.id,
            dateKey(original),
          ],
        );
        if (linked.isNotEmpty) {
          throw StateError(
            'Future sessions already started; move only this occurrence',
          );
        }
        final newId = UuidV4.generate();
        // Moving a later series back over its previous occurrence must
        // never erase that earlier appointment.
        final interval = old.cycleWeek == 0 ? 7 : 14;
        final prior = DateTime(
          original.year,
          original.month,
          original.day - interval,
        );
        if (!prior.isBefore(old.from ?? p.start) && !date.isAfter(prior)) {
          throw StateError('outside_plan');
        }
        // Split the recurrence instead of retroactively moving historical sessions.
        final slots = [
          for (final s in p.slots)
            s.id == old.id
                ? s.copyWith(
                  until: DateTime(
                    original.year,
                    original.month,
                    original.day - 1,
                  ),
                )
                : s,
          ProgramSlot(
            id: newId,
            weekday: date.weekday,
            label: old.label,
            workoutId: old.workoutId,
            kind: old.kind,
            focus: old.focus,
            cycleWeek:
                old.cycleWeek == 0
                    ? 0
                    : (calendarDays(
                                  date,
                                  DateTime(
                                    p.start.year,
                                    p.start.month,
                                    p.start.day - p.start.weekday + 1,
                                  ),
                                ) ~/
                                7) %
                            2 +
                        1,
            from: date,
          ),
        ];
        final shiftDays = calendarDays(date, original);
        final movedPlan = await _rebindSeries(
          txn,
          p.copyWith(slots: slots),
          old.id,
          newId,
          original,
          shift: shiftDays,
          moveReplacements: true,
        );
        await txn.update(
          'training_programs',
          {
            'program_json': jsonEncode(
              _bindProposal(movedPlan, {old.id: newId}).toJson(),
            ),
          },
          where: 'id=?',
          whereArgs: [p.id],
        );
      } else {
        await _writeOverride(txn, {
          'plan_id': p.id,
          'slot_id': entry.slotId,
          'original_date': dateKey(original),
          'local_date': dateKey(date),
        });
      }
    });
  }

  static Future<void> _requireUnstarted(DatabaseExecutor txn, String id) async {
    final rows = await txn.rawQuery(
      '''SELECT s.id FROM strength_session_links l JOIN activity_sessions s
      ON s.id=l.session_id WHERE l.occurrence_id=? AND s.status!='discarded' ''',
      [id],
    );
    if (rows.isNotEmpty) throw StateError('Started sessions cannot be changed');
  }

  /// Swaps dated placements atomically, never changes the recurring program.
  Future<void> swapEntries(ProgramEntry a, ProgramEntry b) async {
    if (a.planId != b.planId ||
        a.id == b.id ||
        a.completed ||
        b.completed ||
        a.sessionId != null ||
        b.sessionId != null) {
      throw StateError('Invalid swap');
    }
    await db.transaction((txn) async {
      await _requireCurrentEntry(txn, a);
      await _requireCurrentEntry(txn, b);
      for (final pair in [(a, b.date), (b, a.date)]) {
        final e = pair.$1, date = pair.$2;
        if (e.cardio != null) {
          final changed = await txn.update(
            'cardio_occurrences',
            {'local_date': dateKey(date), 'locked': 1},
            where:
                "id=? AND plan_id=? AND status='planned' AND session_id IS NULL",
            whereArgs: [e.id, e.planId],
          );
          if (changed != 1) throw StateError('Occurrence already started');
          await txn.insert(
            'cardio_occurrence_origins',
            {'occurrence_id': e.id, 'original_date': dateKey(e.date)},
            conflictAlgorithm: ConflictAlgorithm.ignore,
          );
        } else if (e.splitSourceId != null) {
          await txn.update(
            'strength_occurrence_parts',
            {'local_date': dateKey(date)},
            where: 'id=?',
            whereArgs: [e.id],
          );
        } else {
          await _writeOverride(txn, {
            'plan_id': e.planId,
            'slot_id': e.slotId,
            'original_date': dateKey(e.originalDate!),
            'local_date': dateKey(date),
          });
        }
      }
    });
  }

  Future<void> splitStrength(
    ProgramEntry entry,
    Set<String> firstSlotIds,
    DateTime secondDate,
  ) async {
    if (entry.completed ||
        entry.sessionId != null ||
        entry.workoutId == null ||
        entry.cardio != null ||
        entry.splitSourceId != null) {
      throw StateError('Invalid split');
    }
    final monday = DateTime(
      entry.date.year,
      entry.date.month,
      entry.date.day - entry.date.weekday + 1,
    );
    if (calendarDays(secondDate, monday) < 0 ||
        calendarDays(secondDate, monday) > 6 ||
        dateKey(entry.date) == dateKey(secondDate)) {
      throw StateError('Choose another day in this week');
    }
    await db.transaction((txn) async {
      final plan = await _requireCurrentEntry(txn, entry);
      if (dateKey(secondDate).compareTo(dateKey(plan.start)) < 0 ||
          (plan.endDate != null &&
              dateKey(secondDate).compareTo(dateKey(plan.endDate!)) > 0)) {
        throw StateError('Date is outside plan');
      }
      if ((await txn.query(
        'strength_occurrence_parts',
        where: 'source_occurrence_id=?',
        whereArgs: [entry.id],
      )).isNotEmpty) {
        throw StateError('Already split');
      }
      final setups = await txn.query(
        'workout_variants_v2',
        where: 'workout_id=?',
        whereArgs: [entry.workoutId],
        orderBy: 'is_default DESC,sort_order,id',
        limit: 1,
      );
      if (setups.isEmpty) throw StateError('No workout setup');
      final setup = setups.single;
      final slots = await txn.rawQuery(
        '''SELECT s.* FROM workout_slots_v2 s JOIN workout_variant_group_selections_v2 v
        ON s.group_variant_id=v.group_variant_id WHERE v.workout_variant_id=? ORDER BY s.sort_order,s.id''',
        [setup['id']],
      );
      final all = slots.map((s) => s['id'] as String).toSet();
      if (firstSlotIds.isEmpty ||
          firstSlotIds.length == all.length ||
          !all.containsAll(firstSlotIds)) {
        throw StateError('Both parts need exercises');
      }
      for (final part
          in [
            (firstSlotIds, entry.date),
            (all.difference(firstSlotIds), secondDate),
          ].indexed) {
        final workoutId = await cloneStrengthPart(
          txn,
          entry.workoutId!,
          setup,
          part.$2.$1,
          part.$1 + 1,
        );
        await txn.insert('strength_occurrence_parts', {
          'id':
              '${WorkoutPlanningRepository.occurrencePrefix}${UuidV4.generate()}',
          'plan_id': entry.planId,
          'source_occurrence_id': entry.id,
          'slot_id': entry.slotId,
          'original_date': dateKey(entry.originalDate!),
          'local_date': dateKey(part.$2.$2),
          'workout_id': workoutId,
        });
      }
    });
  }

  static Future<String> cloneStrengthPart(
    DatabaseExecutor txn,
    String sourceId,
    Map<String, Object?> setup,
    Set<String> slotIds,
    int? part, {
    Map<String, List<WorkoutSetupSlot>>? editedGroups,
  }) async {
    final original =
        (await txn.query(
          'workout_templates',
          where: 'id=?',
          whereArgs: [sourceId],
        )).single;
    final id =
            '${WorkoutPlanningRepository.occurrencePrefix}${UuidV4.generate()}',
        setupId = UuidV4.generate(),
        localId = DateTime.now().microsecondsSinceEpoch;
    final name =
        part == null
            ? original['name'] as String
            : '${original['name']} · $part';
    await txn.insert('workout_templates', {
      ...original,
      'id': id,
      'legacy_local_id': localId,
      'name': name,
    });
    for (final tag in await txn.query(
      'workout_tags',
      where: 'workout_id=?',
      whereArgs: [sourceId],
    )) {
      await txn.insert('workout_tags', {...tag, 'workout_id': id});
    }
    await txn.insert('workouts', {
      'id': localId,
      'name': name,
      'description': original['description'] ?? '',
      'goalCodes': jsonEncode([original['primary_goal_code'] ?? 'strength']),
    });
    await txn.insert('workout_variants_v2', {
      ...setup,
      'id': setupId,
      'workout_id': id,
      'is_default': 1,
      'sort_order': 0,
    });
    final selections = await txn.rawQuery(
      '''
      SELECT x.* FROM workout_variant_group_selections_v2 x
      JOIN workout_groups_v2 g ON g.id=x.workout_group_id
      WHERE x.workout_variant_id=?
      ORDER BY CASE g.group_kind WHEN 'warmup' THEN 0 WHEN 'cooldown' THEN 2 ELSE 1 END,
        g.sort_order, g.id
    ''',
      [setup['id']],
    );
    var order = 0;
    for (final selection in selections) {
      final edits = editedGroups?[selection['workout_group_id']];
      final selected =
          edits == null
              ? (await txn.query(
                'workout_slots_v2',
                where: 'group_variant_id=?',
                whereArgs: [selection['group_variant_id']],
                orderBy: 'sort_order,id',
              )).where((s) => slotIds.contains(s['id'])).toList()
              : [
                for (final s in edits)
                  <String, Object?>{
                    'id': s.id,
                    'exercise_id': s.exerciseId,
                    'slot_kind': s.isOptional ? 'optional' : 'core',
                    'movement_family_id': s.movementFamilyId,
                    'sort_order': s.sortOrder,
                  },
              ];
      if (selected.isEmpty && edits == null) continue;
      final group =
          (await txn.query(
            'workout_groups_v2',
            where: 'id=?',
            whereArgs: [selection['workout_group_id']],
          )).single;
      final variant =
          (await txn.query(
            'workout_group_variants_v2',
            where: 'id=?',
            whereArgs: [selection['group_variant_id']],
          )).single;
      final groupId = UuidV4.generate(), variantId = UuidV4.generate();
      await txn.insert('workout_groups_v2', {
        ...group,
        'id': groupId,
        'workout_id': id,
      });
      await txn.insert('workout_group_variants_v2', {
        ...variant,
        'id': variantId,
        'workout_group_id': groupId,
        'owner_setup_id': setupId,
      });
      await txn.insert('workout_variant_group_selections_v2', {
        'workout_variant_id': setupId,
        'workout_group_id': groupId,
        'group_variant_id': variantId,
      });
      for (final (index, slot) in selected.indexed) {
        final slotId = UuidV4.generate();
        await txn.insert('workout_slots_v2', {
          ...slot,
          'id': slotId,
          'group_variant_id': variantId,
        });
        if (edits != null) {
          final p = edits[index].prescription;
          if (p != null) {
            p.validate();
            await txn.insert('workout_slot_prescriptions', {
              'slot_id': slotId,
              'sets': p.sets,
              'min_reps': p.minReps,
              'max_reps': p.maxReps,
              'rest_seconds': p.restSeconds,
              'duration_seconds': p.durationSeconds,
              'source': p.source,
            });
          }
        } else {
          for (final p in await txn.query(
            'workout_slot_prescriptions',
            where: 'slot_id=?',
            whereArgs: [slot['id']],
          )) {
            await txn.insert('workout_slot_prescriptions', {
              ...p,
              'slot_id': slotId,
            });
          }
        }
        for (final alt in await txn.query(
          'workout_slot_alternatives_v2',
          where: 'workout_slot_id=?',
          whereArgs: [slot['id']],
        )) {
          if (alt['exercise_id'] == slot['exercise_id']) continue;
          await txn.insert('workout_slot_alternatives_v2', {
            ...alt,
            'id': UuidV4.generate(),
            'workout_slot_id': slotId,
          });
        }
        final exercise =
            (await txn.query(
              'exercise_items',
              where: 'id=?',
              whereArgs: [slot['exercise_id']],
            )).single;
        await txn.insert('exercises_in_workouts', {
          'id': localId + ++order,
          'workoutId': localId,
          'exerciseId': exercise['legacy_local_id'],
          'sort': order,
        });
      }
    }
    return id;
  }

  Future<void> undoSplit(String sourceId) async => db.transaction((txn) async {
    final parts = await txn.query(
      'strength_occurrence_parts',
      where: 'source_occurrence_id=?',
      whereArgs: [sourceId],
    );
    for (final part in parts) {
      await _requireUnstarted(txn, part['id'] as String);
    }
    await txn.delete(
      'strength_occurrence_parts',
      where: 'source_occurrence_id=?',
      whereArgs: [sourceId],
    );
    for (final part in parts) {
      await _releaseStrengthCopy(txn, part['workout_id'] as String);
    }
  });

  // A split may now point to a normal library template. Older IDs have no
  // ownership marker, so keep those rather than deleting someone's workout.
  static Future<void> _releaseStrengthCopy(
    DatabaseExecutor txn,
    String id,
  ) async {
    if (!id.startsWith(WorkoutPlanningRepository.occurrencePrefix)) return;
    final unused = await txn.rawQuery(
      '''
      SELECT legacy_local_id FROM workout_templates w WHERE w.id=?
        AND NOT EXISTS (SELECT 1 FROM strength_occurrence_parts WHERE workout_id=w.id)
        AND NOT EXISTS (SELECT 1 FROM plan_slot_overrides WHERE workout_id=w.id)
        AND NOT EXISTS (SELECT 1 FROM training_plan_workouts WHERE workout_id=w.id)
        AND NOT EXISTS (SELECT 1 FROM training_programs WHERE instr(program_json,w.id)>0)
        AND NOT EXISTS (SELECT 1 FROM activity_sessions WHERE workout_id=w.id)
        AND NOT EXISTS (SELECT 1 FROM workout_sessions WHERE workoutId=w.legacy_local_id)
    ''',
      [id],
    );
    if (unused.isEmpty) return;
    final local = unused.single['legacy_local_id'];
    await txn.delete(
      'exercises_in_workouts',
      where: 'workoutId=?',
      whereArgs: [local],
    );
    await txn.delete('workouts', where: 'id=?', whereArgs: [local]);
    await txn.delete('workout_templates', where: 'id=?', whereArgs: [id]);
  }

  /// Only propose an open appointment on the recording's local start day.
  /// The same checks run again inside the write transaction.
  static Future<List<ProgramEntry>> _matches(
    DatabaseExecutor txn,
    String sessionId,
  ) async {
    final sessions = await txn.rawQuery(
      """
      SELECT a.*, d.snapshot_json,d.runtime_json FROM activity_sessions a
      LEFT JOIN cardio_session_details d ON d.session_id=a.id
      WHERE a.id=? AND a.status='completed' AND a.source='manual'
        AND NOT EXISTS (SELECT 1 FROM strength_session_links WHERE session_id=a.id)
        AND NOT EXISTS (SELECT 1 FROM cardio_occurrences WHERE session_id=a.id)
    """,
      [sessionId],
    );
    if (sessions.isEmpty) return [];
    final row = sessions.single;
    final active = await txn.rawQuery("""
      SELECT program_json FROM training_programs p JOIN active_training_plan a
        ON a.plan_id=p.id
    """);
    if (active.isEmpty) return [];
    final plan = TrainingProgram.fromJson(_json(active.single['program_json']));
    final start = DateTime.fromMillisecondsSinceEpoch(
      row['started_at_utc'] as int,
      isUtc: true,
    ).add(Duration(minutes: row['timezone_offset_minutes'] as int));
    final day = DateTime(start.year, start.month, start.day);
    final entries = await _entries(
      txn,
      plan,
      day,
      DateTime(day.year, day.month, day.day + 1),
    );
    if (entries.any((e) => e.sessionId == sessionId)) return [];
    final run = row['activity_type'] == 'running';
    final snapshot = SessionWork.decode(row['snapshot_json']);
    final runtime = SessionWork.decode(row['runtime_json']);
    final selection = SessionWork.decode(row['selection_snapshot']);
    if (run &&
        (snapshot['occurrenceId'] != null ||
            snapshot['workout'] == null ||
            (runtime['activeSeconds'] as num? ?? 0) <= 0)) {
      return [];
    }
    if (!run &&
        (row['workout_id'] == null ||
            selection['explicitLink'] != true ||
            selection['recordedSets'] == 0)) {
      return [];
    }
    final source = run ? CardioWorkout.fromJson(snapshot['workout']) : null;
    return entries.where((e) {
      if (e.completed || e.sessionId != null || e.partial) return false;
      if (source == null) {
        return e.workoutId == row['workout_id'] &&
            e.kind == row['activity_type'];
      }
      if (e.cardio?.status != 'planned') return false;
      final target = e.cardio!.workout;
      if (target.sport != source.sport) return false;
      // Edited and beginner variants may retain the same template code with
      // different targets, e.g. 20 minutes instead of 5 kilometres.
      final a = TrainingCompletion.workSteps(source),
          b = TrainingCompletion.workSteps(target);
      if (a == null || b == null || a.length != b.length) return false;
      for (var i = 0; i < a.length; i++) {
        if (a[i].goal != b[i].goal ||
            a[i].needsPerformanceTest != b[i].needsPerformanceTest) {
          return false;
        }
      }
      return true;
    }).toList();
  }

  Future<List<ProgramEntry>> matchingAppointments(String sessionId) =>
      db.transaction((txn) => _matches(txn, sessionId));

  Future<void> assignSession(
    String sessionId,
    ProgramEntry choice,
  ) => db.transaction((txn) async {
    final options = await _matches(txn, sessionId);
    final current =
        options
            .where(
              (e) =>
                  e.id == choice.id &&
                  e.planId == choice.planId &&
                  dateKey(e.date) == dateKey(choice.date) &&
                  e.workoutId == choice.workoutId &&
                  jsonEncode(e.cardio?.workout.toJson()) ==
                      jsonEncode(choice.cardio?.workout.toJson()),
            )
            .firstOrNull;
    if (current == null) throw StateError('stale_appointment');
    final target = current.cardio?.workout;
    if (target == null) {
      await txn.delete(
        'strength_session_links',
        where:
            "occurrence_id=? AND session_id IN (SELECT id FROM activity_sessions WHERE status='discarded')",
        whereArgs: [current.id],
      );
      await txn.insert('strength_session_links', {
        'occurrence_id': current.id,
        'plan_id': current.planId,
        'session_id': sessionId,
      });
      return;
    }
    final row =
        (await txn.query(
          'cardio_session_details',
          where: 'session_id=?',
          whereArgs: [sessionId],
        )).single;
    final snapshot = _json(row['snapshot_json']),
        runtime = _json(row['runtime_json']);
    final source = CardioWorkout.fromJson(snapshot['workout']);
    final fraction = TrainingCompletion.running(
      source,
      runtime,
      target: target,
    );
    final partial =
        TrainingCompletion.interrupted(runtime) ||
        fraction == null ||
        fraction < 0.999999;
    final updated = await txn.update(
      'cardio_occurrences',
      {'status': partial ? 'skipped' : 'completed', 'session_id': sessionId},
      where: "id=? AND plan_id=? AND status='planned' AND session_id IS NULL",
      whereArgs: [current.id, current.planId],
    );
    if (updated != 1) throw StateError('stale_appointment');
    await txn.update(
      'cardio_session_details',
      {
        'snapshot_json': jsonEncode({
          ...snapshot,
          'occurrenceId': current.id,
          'assignedTarget': target.toJson(),
          // Finishing the original free run need not fulfil this appointment.
          // Plan confirmation must never rewrite the recorded performance.
          'assignedPartial': partial,
        }),
      },
      where: 'session_id=?',
      whereArgs: [sessionId],
    );
  });

  Future<void> confirmPartial(ProgramEntry entry) => db.transaction((
    txn,
  ) async {
    if (entry.isFree ||
        !entry.partial ||
        entry.completed ||
        entry.sessionId == null) {
      throw StateError('not_partial');
    }
    final id = entry.sessionId!;
    if (entry.kind == 'running') {
      final count = await txn.update(
        'cardio_occurrences',
        {'status': 'completed'},
        where: "session_id=? AND status='skipped'",
        whereArgs: [id],
      );
      if (count != 1) throw StateError('stale_appointment');
    } else {
      final row =
          (await txn.rawQuery(
            """
        SELECT s.selection_snapshot FROM activity_sessions s JOIN strength_session_links l
          ON l.session_id=s.id WHERE s.id=? AND s.status='completed'
      """,
            [id],
          )).single;
      final selection = _json(row['selection_snapshot']);
      if (selection['partial'] != true) throw StateError('stale_appointment');
      await txn.update(
        'activity_sessions',
        {
          'selection_snapshot': jsonEncode({...selection, 'confirmed': true}),
        },
        where: 'id=?',
        whereArgs: [id],
      );
    }
  });

  Future<List<ProgramEntry>> weekEntries(
    TrainingProgram? p,
    DateTime from,
    DateTime to,
  ) => db.transaction((txn) async {
    final result =
        p == null ? <ProgramEntry>[] : await _entries(txn, p, from, to);
    // A linked workout may have been recorded before or after its appointment.
    // Narrowing the visible range must never turn it into a free workout.
    final rows = await txn.query(
      'activity_sessions',
      where: """
        status='completed' AND started_at_utc>=? AND started_at_utc<?
        AND id NOT IN (SELECT session_id FROM cardio_occurrences
          WHERE plan_id=? AND session_id IS NOT NULL)
        AND id NOT IN (SELECT session_id FROM strength_session_links
          WHERE plan_id=? AND session_id IS NOT NULL)
        """,
      whereArgs: [
        from.millisecondsSinceEpoch,
        to.millisecondsSinceEpoch,
        p?.id,
        p?.id,
      ],
    );
    final linked = result.map((e) => e.sessionId).toSet();
    final extras = rows.where((r) => !linked.contains(r['id']));
    final runs = await SessionWork.runs(
      txn,
      extras
          .where((r) => r['workout_id'] == null)
          .map((r) => r['id'] as String),
    );
    for (final row in extras) {
      final work = runs[row['id']] ?? SessionWork.strength(row);
      result.add(
        ProgramEntry(
          id: row['id'] as String,
          sessionId: row['id'] as String,
          planId: '',
          isFree: true,
          partial: work.partial,
          progress: work.fraction,
          strengthTimestamp: work.timestamp,
          strengthSessionId: work.legacyId,
          date: DateTime.fromMillisecondsSinceEpoch(
            row['started_at_utc'] as int,
          ),
          name: row['name_snapshot'] as String,
          kind:
              row['activity_type'] == 'strength'
                  ? 'strength'
                  : row['activity_type'] == 'mobility'
                  ? 'mobility'
                  : 'running',
          workoutId: row['workout_id'] as String?,
          completed: !work.partial,
        ),
      );
    }
    return result;
  });

  Future<AthleteRunningProfile> withRecentLoad(
    AthleteRunningProfile p,
    DateTime now,
  ) async {
    final from = DateTime(now.year, now.month, now.day - 28);
    final history = await db.rawQuery(
      '''SELECT s.started_at_utc,s.ended_at_utc,d.snapshot_json,d.runtime_json FROM activity_sessions s
      JOIN cardio_session_details d ON d.session_id=s.id WHERE s.status='completed' AND s.activity_type='running' AND s.started_at_utc>=? AND s.started_at_utc<=?''',
      [from.millisecondsSinceEpoch, now.millisecondsSinceEpoch],
    );
    // Profile estimates may become new training targets. Use only completed
    // work here, even when the calendar was subsequently marked complete.
    final rows =
        history.where((r) {
          final snapshot = SessionWork.decode(r['snapshot_json']);
          final runtime = SessionWork.decode(r['runtime_json']);
          return snapshot['assignedPartial'] != true &&
              runtime['recovered'] != true &&
              !TrainingCompletion.interrupted(runtime);
        }).toList();
    if (rows.isEmpty) return p;
    final weeks =
        rows
            .map(
              (r) =>
                  calendarDays(
                    DateTime.fromMillisecondsSinceEpoch(
                      r['started_at_utc'] as int,
                    ),
                    from,
                  ) ~/
                  7,
            )
            .toSet();
    // An incomplete import is not evidence of a whole month's training volume.
    if (weeks.length < 3) return p;
    final json = p.toJson();
    json['recentRunsPerWeek'] ??= (rows.length / 4).round().clamp(0, 7);
    final distances =
        rows
            .map((r) {
              final runtime =
                  r['runtime_json'] == null
                      ? <String, dynamic>{}
                      : _json(r['runtime_json']);
              return (runtime['distanceMeters'] as num?)?.toDouble() ?? 0;
            })
            .where((d) => d.isFinite && d > 0)
            .toList();
    if (distances.length == rows.length) {
      json['weeklyMeters'] = distances.fold<double>(0, (a, b) => a + b) / 4;
      if (p.longestMeters == 0) {
        json['longestMeters'] = distances.reduce((a, b) => a > b ? a : b);
      }
    }
    return AthleteRunningProfile.fromJson(json);
  }

  static Map<String, dynamic> _json(Object? value) =>
      Map<String, dynamic>.from(jsonDecode(value as String) as Map);
}
