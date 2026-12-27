import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:sqflite/sqflite.dart';
import '../models/cardio.dart';
import '../models/training_program.dart';
import '../repositories/cardio_repository.dart';
import '../repositories/training_program_repository.dart';
import 'cardio_training.dart';
import 'running_plan_engine.dart';
import 'running_rules.dart';
import 'running_week_schedule.dart';

class RunningReplanPreview {
  const RunningReplanPreview(
    this.planId,
    this.fingerprint,
    this.before,
    this.after,
    this.request,
    this.profile,
    this.warnings,
  );
  final String planId, fingerprint;
  final List<ScheduledCardioWorkout> before, after;
  final RunningPlanRequest request;
  final AthleteRunningProfile profile;
  final List<String> warnings;
}

class RunningReplan {
  const RunningReplan(this.repository);
  final CardioRepository repository;
  static Future<String> _fingerprint(DatabaseExecutor db, String plan) async =>
      sha256
          .convert(
            utf8.encode(
              jsonEncode([
                await db.query('cardio_preferences'),
                await db.query(
                  'cardio_occurrences',
                  where: 'plan_id=?',
                  whereArgs: [plan],
                  orderBy: 'id',
                ),
                await db.rawQuery(
                  '''SELECT o.* FROM cardio_occurrence_origins o
                   JOIN cardio_occurrences c ON c.id=o.occurrence_id
                   WHERE c.plan_id=? ORDER BY o.occurrence_id''',
                  [plan],
                ),
                for (final table in [
                  'plan_slot_overrides',
                  'strength_occurrence_parts',
                ])
                  await db.query(
                    table,
                    where: 'plan_id=?',
                    whereArgs: [plan],
                    orderBy: 'slot_id,original_date,local_date',
                  ),
                await db.rawQuery('''SELECT s.id, s.status, d.snapshot_json,
                  CASE WHEN s.status='completed' THEN d.runtime_json ELSE NULL END AS runtime_json
                  FROM activity_sessions s JOIN cardio_session_details d ON s.id=d.session_id
                  ORDER BY s.id'''),
                await db.query(
                  'training_programs',
                  where: 'id=?',
                  whereArgs: [plan],
                ),
                await db.query(
                  'cardio_plans',
                  where: 'id=?',
                  whereArgs: [plan],
                ),
                await db.query('active_training_plan'),
              ]),
            ),
          )
          .toString();

  static bool isProtected(ScheduledCardioWorkout o) =>
      o.status != 'planned' ||
      o.sessionId != null ||
      o.locked ||
      o.workout.steps.any((s) => s.targetSource == 'manual');

  /// Common calendar inputs for both the plan editor and stand-alone replan.
  /// Earlier sessions in the same week consume budget without becoming editable.
  Future<
    ({
      List<ScheduledCardioWorkout> fixed,
      Map<String, DateTime> origins,
      Set<DateTime>? heavyDates,
    })
  >
  constraints(
    TrainingProgram plan, {
    DateTime? now,
    DateTime? effectiveFrom,
    List<ScheduledCardioWorkout>? occurrences,
  }) async {
    final start = RunningWeekSchedule.startDate(
      plan.start,
      now: now,
      effectiveFrom: effectiveFrom,
    );
    final monday = DateTime(
      start.year,
      start.month,
      start.day - start.weekday + 1,
    );
    final rows = occurrences ?? await repository.occurrences();
    final fixed =
        rows
            .where(
              (o) =>
                  o.planId == plan.id &&
                  !o.date.isBefore(monday) &&
                  (isProtected(o) || o.date.isBefore(start)),
            )
            .toList();
    final origins = <String, DateTime>{
      for (final row in await repository.db.rawQuery(
        '''SELECT o.* FROM cardio_occurrence_origins o
        JOIN cardio_occurrences c ON c.id=o.occurrence_id
        WHERE c.plan_id=? AND o.original_date>=? AND
        (c.locked=1 OR c.status!='planned' OR c.session_id IS NOT NULL OR c.local_date<>o.original_date)''',
        [plan.id, dateKey(monday)],
      ))
        row['occurrence_id'] as String: DateTime.parse(
          row['original_date'] as String,
        ),
    };
    final heavySlots =
        plan.slots
            .where((s) => s.kind == 'strength' && s.legHeavy)
            .map((s) => s.id)
            .toSet();
    Set<DateTime>? heavyDates;
    // For ordinary repeating slots the request weekdays are sufficient.
    // Only calendar exceptions and alternating slots require dated expansion.
    if (heavySlots.isNotEmpty &&
        (plan.slots.any(
              (s) =>
                  s.legHeavy &&
                  (s.from != null || s.until != null || s.cycleWeek != 0),
            ) ||
            (await repository.db.rawQuery(
              '''SELECT 1 FROM plan_slot_overrides WHERE plan_id=?
         UNION ALL SELECT 1 FROM strength_occurrence_parts WHERE plan_id=? LIMIT 1''',
              [plan.id, plan.id],
            )).isNotEmpty)) {
      final until = DateTime(
        monday.year,
        monday.month,
        monday.day + 104 * 7 + 1,
      );
      final calendar = await TrainingProgramRepository(
        database: repository.db,
      ).entries(
        plan,
        DateTime(monday.year, monday.month, monday.day - 1),
        plan.endDate != null && plan.endDate!.isBefore(until)
            ? DateTime(
              plan.endDate!.year,
              plan.endDate!.month,
              plan.endDate!.day + 1,
            )
            : until,
      );
      heavyDates = {
        for (final e in calendar)
          if (heavySlots.contains(e.slotId)) e.date,
      };
    }
    return (fixed: fixed, origins: origins, heavyDates: heavyDates);
  }

  Future<RunningReplanPreview> preview(
    TrainingProgram plan,
    CardioTranslate translate, {
    DateTime? now,
    DateTime? effectiveFrom,
  }) async {
    final fingerprint = await repository.db.transaction(
      (db) => _fingerprint(db, plan.id),
    );
    final date = now ?? DateTime.now();
    final start = RunningWeekSchedule.startDate(
      plan.start,
      now: date,
      effectiveFrom: effectiveFrom,
    );
    if (plan.endDate != null && calendarDays(plan.endDate!, start) < 0) {
      throw StateError('plan_expired');
    }
    final stored = await repository.profile();
    final profile =
        plan.runningDays.isEmpty
            ? stored
            : AthleteRunningProfile.fromJson({
              ...stored.toJson(),
              'weekdays': plan.runningDays,
              'planning': {
                ...stored.planning.toJson(),
                'desiredDays': plan.runningDays.length,
                if (plan.strengthSettings['runMinutes'] is int)
                  'minutesPerSession': plan.strengthSettings['runMinutes'],
                'dayMinutes': {
                  for (final day in plan.runningDays)
                    if (plan.runningBudget(stored, day) case final int minutes)
                      '$day': minutes,
                },
                if (plan.runningGoal.isNotEmpty) 'goal': plan.runningGoal,
              },
            });
    final request = RunningPlanRequest(
      startDate: start,
      targetMeters: plan.targetMeters,
      targetDate:
          plan.targetDate != null && calendarDays(plan.targetDate!, start) > 0
              ? plan.targetDate
              : null,
      targetSeconds: plan.targetSeconds,
      goal: profile.planning.goal,
      hardTrainingDays:
          plan.currentSlots
              .where((s) => s.kind == 'strength' && s.legHeavy)
              .map((s) => s.weekday)
              .toList(),
      fitness: await repository.fitness(now: date),
    );
    final rows = await repository.occurrences();
    final calendar = await constraints(
      plan,
      now: date,
      effectiveFrom: start,
      occurrences: rows,
    );
    final generated = AdaptiveRunningPlanEngine().generate(
      profile,
      request,
      translate,
      endDate: plan.endDate,
      fixed: calendar.fixed,
      origins: calendar.origins,
      heavyDates: calendar.heavyDates,
    );
    final before =
        rows
            .where(
              (o) =>
                  o.planId == plan.id &&
                  !o.date.isBefore(start) &&
                  (plan.endDate == null ||
                      calendarDays(o.date, plan.endDate!) <= 0),
            )
            .toList();
    final protectedRows = before.where(isProtected).toList();
    final unused = before.where((o) => !isProtected(o)).toList();
    if (generated.occurrences.isEmpty &&
        (unused.isNotEmpty || protectedRows.isEmpty)) {
      throw StateError('no_week');
    }
    final after = [...protectedRows];
    for (final next in generated.occurrences) {
      final old = unused.where((o) => o.date == next.date).firstOrNull;
      after.add(
        ScheduledCardioWorkout(
          id: old?.id ?? next.id,
          planId: plan.id,
          date: next.date,
          workout: CardioWorkout.fromJson({
            ...next.workout.toJson(),
            if (old != null) 'id': old.workout.id,
          }),
        ),
      );
    }
    after.sort((a, b) => a.date.compareTo(b.date));
    if (fingerprint !=
        await repository.db.transaction((db) => _fingerprint(db, plan.id))) {
      throw StateError('stale_proposal');
    }
    return RunningReplanPreview(
      plan.id,
      fingerprint,
      before,
      after,
      request,
      profile,
      generated.warnings,
    );
  }

  Future<void> apply(RunningReplanPreview preview) async =>
      repository.db.transaction((db) async {
        if (preview.fingerprint != await _fingerprint(db, preview.planId)) {
          throw StateError('stale_proposal');
        }
        final today = CardioRepository.dateKey(DateTime.now());
        if (preview.after.any(
          (o) =>
              o.status == 'planned' &&
              o.sessionId == null &&
              !o.locked &&
              CardioRepository.dateKey(o.date).compareTo(today) < 0,
        )) {
          throw StateError('stale_proposal');
        }
        final ids = preview.after.map((o) => o.id).toSet();
        for (final old in preview.before) {
          if (!ids.contains(old.id)) {
            await db.delete(
              'cardio_occurrence_origins',
              where: 'occurrence_id=?',
              whereArgs: [old.id],
            );
            await db.delete(
              'cardio_occurrences',
              where: 'id=?',
              whereArgs: [old.id],
            );
          }
        }
        for (final next in preview.after) {
          if (next.status != 'planned' ||
              next.locked ||
              next.sessionId != null ||
              next.workout.steps.any((s) => s.targetSource == 'manual')) {
            continue;
          }
          next.workout.validate();
          final values = {
            'plan_id': next.planId,
            'local_date': CardioRepository.dateKey(next.date),
            'workout_json': jsonEncode(next.workout.toJson()),
            'status': 'planned',
            'locked': 0,
          };
          final changed = await db.update(
            'cardio_occurrences',
            values,
            where: 'id=?',
            whereArgs: [next.id],
          );
          if (changed == 0) {
            await db.insert('cardio_occurrences', {'id': next.id, ...values});
            await db.insert('cardio_occurrence_origins', {
              'occurrence_id': next.id,
              'original_date': values['local_date'],
            });
          }
        }
        await db.update(
          'cardio_plans',
          {'request_json': jsonEncode(preview.request.toJson())},
          where: 'id=?',
          whereArgs: [preview.planId],
        );
        final programRows = await db.query(
          'training_programs',
          where: 'id=?',
          whereArgs: [preview.planId],
        );
        if (programRows.isNotEmpty) {
          final program = TrainingProgram.fromJson(
            jsonDecode(programRows.single['program_json'] as String)
                as Map<String, dynamic>,
          );
          await db.update(
            'training_programs',
            {
              'program_json': jsonEncode(
                program
                    .copyWith(
                      // Locked exceptions must not become a new weekly rule.
                      runningDays: preview.profile.weekdays,
                      runningGoal: preview.profile.planning.goal,
                      targetMeters: preview.request.targetMeters,
                      targetDate: preview.request.targetDate,
                      clearTargetDate: preview.request.targetDate == null,
                      targetSeconds: preview.request.targetSeconds,
                      clearTargetTime: preview.request.targetSeconds == null,
                    )
                    .toJson(),
              ),
            },
            where: 'id=?',
            whereArgs: [preview.planId],
          );
        }
        final profileRows = await db.query('cardio_preferences');
        final profile =
            jsonDecode(profileRows.single['profile_json'] as String)
                as Map<String, dynamic>;
        final planning = Map<String, dynamic>.from(
          profile['planning'] as Map? ?? {},
        );
        planning['adaptationHistory'] = [
          ...planning['adaptationHistory'] as List? ?? [],
          {
            'createdAt': DateTime.now().toIso8601String(),
            'reason': 'replan',
            'ruleVersion': RunningRules.bundled.version,
            'fitness': preview.request.fitness?.toJson(),
          },
        ];
        profile['planning'] = planning;
        await db.update('cardio_preferences', {
          'profile_json': jsonEncode(profile),
        }, where: 'id=0');
      });
}
