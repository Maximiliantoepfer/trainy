import 'dart:math' as math;
import '../models/cardio.dart';
import '../models/training_program.dart';
import '../utils/uuid_v4.dart';
import 'cardio_training.dart';
import 'profile_readiness.dart';
import 'running_assessment.dart';
import 'running_rules.dart';
import 'running_week_schedule.dart';
import 'running_routes.dart';
import '../models/running_preferences.dart';

/// Original, deterministic time-based templates. Calendar dates never graduate
/// a run/walk stage; only a confirmed adaptation can do that.
class AdaptiveRunningPlanEngine {
  AdaptiveRunningPlanEngine({RunningRules? rules})
    : rules = rules ?? RunningRules.bundled;
  final RunningRules rules;
  RunningPlanProposal generate(
    AthleteRunningProfile p,
    RunningPlanRequest request,
    CardioTranslate t, {
    DateTime? endDate,
    List<ScheduledCardioWorkout> fixed = const [],
    Map<String, DateTime> origins = const {},
    Set<DateTime>? heavyDates,
  }) {
    ProfileReadiness.requireRunning(p, now: request.startDate);
    if (![5000, 10000, 21097.5, 42195].contains(request.targetMeters) ||
        request.dayMinutes.entries.any(
          (e) => e.key < 1 || e.key > 7 || e.value < 10 || e.value > 300,
        ) ||
        request.hardTrainingDays.any((d) => d < 1 || d > 7) ||
        (request.targetSeconds != null &&
            (!request.targetSeconds!.isFinite ||
                request.targetSeconds! <= 0))) {
      throw const FormatException('Invalid plan goal');
    }
    final config = rules.distance(request.targetMeters), planning = p.planning;
    final level = RunningAssessment.level(p);
    final novice = level == RunningLevel.starting;
    if (novice && (planning.walkMinutes ?? 0) <= 0) {
      throw const ProfileIncomplete('running', ['walkMinutes']);
    }
    final beginner = novice || level == RunningLevel.beginner;
    final goal = request.goal ?? planning.goal ?? 'runFaster';
    final hard = {...planning.hardTrainingDays, ...request.hardTrainingDays};
    final days =
        RunningWeekSchedule.options(
          available: p.weekdays.toSet(),
          strengthDays: const [],
          runningCount: math.min(planning.desiredDays ?? p.weekdays.length, 6),
          heavyDays: hard,
        ).first.runningDays;
    final id = UuidV4.generate();
    final start = RunningWeekSchedule.startDate(
      request.startDate,
      now: request.startDate,
    );
    if (endDate != null && calendarDays(endDate, start) < 0) {
      throw StateError('plan_expired');
    }
    final monday = DateTime(
      start.year,
      start.month,
      start.day - start.weekday + 1,
    );
    final fitness = request.fitness;
    final restricted = planning.restricted || fitness?.difficult == true;
    final returningBase =
        p.returningAfterBreak &&
        (fitness?.toleratedRuns ?? 0) <
            rules.integer('returningSuccessfulSessions');
    final strenuousLong =
        (planning.longestEffort ?? 0) >= rules.number('strenuousLongEffort');
    final returningEasyOnly =
        returningBase &&
        (planning.breakWeeks ?? 0) >= rules.integer('returningLongBreakWeeks');
    final easy =
        CardioTraining.prescribe(p, CardioIntensity.easy, now: start).maxSpeed;
    final reported =
        planning.weeklyMinutes != null
            ? planning.weeklyMinutes! * 60
            : p.weeklyMeters > 0 && easy != null
            ? p.weeklyMeters / easy
            : 0.0;
    final measured = fitness?.weeklySeconds ?? 0;
    // History is averaged over 28 days. One recorded workout is not proof
    // of three weeks at rest. Prefer a confirmed typical week until coverage
    // matches the athlete's own recent frequency.
    final covered =
        (fitness?.sourceIds.toSet().length ?? 0) >=
        math.max(1, p.recentRunsPerWeek ?? days.length) * 4;
    final base =
        measured > 0 &&
                (covered || reported == 0 && p.recentRunsPerWeek == null)
            ? measured
            : reported > 0
            ? reported
            : math.max(
              10 * 60.0 * days.length,
              math.max(10, math.min(p.continuousMinutes, 45)) *
                  60.0 *
                  math.min(
                    days.length,
                    math.max(1, p.recentRunsPerWeek ?? days.length),
                  ),
            );
    final insufficient =
        !novice && base / 60 < (config['minimumMinutes'] as num);
    final baseWeeks =
        novice
            ? 9
            : insufficient
            ? 8
            : 0;
    final requestedWeeks =
        request.targetDate == null
            ? 0
            : (calendarDays(request.targetDate!, monday) / 7).ceil();
    if (requestedWeeks > 104) {
      throw const FormatException('Goal must be within two years');
    }
    final block = config['weeks'] as int;
    // Insufficient foundations receive a base block, not a disguised race plan.
    final weeks =
        novice || insufficient
            ? baseWeeks
            : requestedWeeks > 0
            ? requestedWeeks
            : block;
    final warnings = <String>[
      if (novice || insufficient) 'basePhase',
      if (days.length == 1 || (request.targetMeters > 42000 && days.length < 4))
        'infeasible',
      if (request.targetDate != null && requestedWeeks < baseWeeks + block)
        'infeasible',
      if (request.targetSeconds != null) 'targetTimeInfo',
      if (restricted) 'restrictedTraining',
    ];
    final recentLong =
        (fitness?.longestSeconds ?? 0) > 0 && (covered || reported == 0)
            ? fitness!.longestSeconds
            : !strenuousLong &&
                planning.longestMinutes != null &&
                planning.longestDate != null &&
                !planning.longestDate!.isAfter(start) &&
                start.difference(planning.longestDate!).inDays <=
                    rules.integer('longRunDays')
            ? planning.longestMinutes! * 60
            : !strenuousLong &&
                p.longestMeters > 0 &&
                easy != null &&
                planning.longestDate != null &&
                !planning.longestDate!.isAfter(start) &&
                start.difference(planning.longestDate!).inDays <=
                    rules.integer('longRunDays')
            ? p.longestMeters / easy
            : math.min(
              p.continuousMinutes * 60.0,
              !strenuousLong && p.longestMeters > 0 && easy != null
                  ? p.longestMeters / easy
                  : double.infinity,
            );
    final initialLong = math.max(600.0, recentLong);
    final rotation = rules.rotation(beginner);
    final occurrences = <ScheduledCardioWorkout>[];
    bool separated(int a, int b) =>
        math.min((a - b).abs(), 7 - (a - b).abs()) >= 2;
    double budget(int day) => ((request.dayMinutes[day] ??
                    planning.dayMinutes[day] ??
                    planning.minutesPerSession ??
                    60) *
                60.0 -
            360)
        .clamp(240, 17640);
    final blocked = {
      for (final o in fixed) dateKey(o.date),
      for (final origin in origins.values) dateKey(origin),
    };
    final byWeek = <int, List<ScheduledCardioWorkout>>{};
    for (final o in fixed) {
      final offset = calendarDays(o.date, monday);
      if (offset >= 0) byWeek.putIfAbsent(offset ~/ 7, () => []).add(o);
    }
    for (var week = 0; week < weeks; week++) {
      DateTime dateFor(int day) =>
          DateTime(monday.year, monday.month, monday.day + week * 7 + day - 1);
      if (endDate != null && calendarDays(dateFor(1), endDate) > 0) break;
      final thisWeek = byWeek[week] ?? const <ScheduledCardioWorkout>[];
      final available =
          days.where((day) {
            final date = dateFor(day);
            return !date.isBefore(start) &&
                !blocked.contains(dateKey(date)) &&
                (endDate == null || calendarDays(date, endDate) <= 0) &&
                (request.targetDate == null ||
                    calendarDays(date, request.targetDate!) < 0);
          }).toList();
      // An extra manual run or a run moved into this week consumes a slot.
      // Keep the remaining dates as far from fixed commitments as possible.
      final capacity = math.max(0, days.length - thisWeek.length);
      while (available.length > capacity) {
        int closest(int d) =>
            thisWeek.map((o) => (o.date.weekday - d).abs()).reduce(math.min);
        available.remove(
          available.reduce((a, b) => closest(a) <= closest(b) ? a : b),
        );
      }
      if (available.isEmpty) continue;
      final weeklyHard =
          heavyDates == null
              ? hard
              : {
                ...planning.hardTrainingDays,
                for (var d = 0; d <= 8; d++)
                  if (heavyDates.contains(dateFor(d))) dateFor(d).weekday,
              };
      final schedule = RunningWeekSchedule.assign(
        available,
        weeklyHard,
        budget: budget,
      );
      if (!novice && !restricted && schedule.qualityIndex < 0) {
        warnings.add('qualityScheduleConflict');
      }
      final alreadyHard = thisWeek.any(
        (o) => o.workout.steps.any(
          (s) =>
              s.intensity != CardioIntensity.easy &&
              s.intensity != CardioIntensity.recovery,
        ),
      );
      final taper =
          !novice && !insufficient && week >= weeks - (config['taper'] as int);
      final recovery = !taper && (week + 1) % 4 == 0;
      final loadFactor =
          recovery
              ? rules.number('recoveryFactor')
              : taper
              ? math
                  .pow(
                    rules.number('recoveryFactor'),
                    week - weeks + (config['taper'] as int) + 1,
                  )
                  .toDouble()
              : 1.0;
      // If pace was just updated, this generation does not also increase volume.
      final paceRecentlyChanged =
          planning.paceUpdatedAt != null &&
          start.difference(planning.paceUpdatedAt!).inDays < 7;
      final growth =
          paceRecentlyChanged ||
                  novice ||
                  restricted ||
                  strenuousLong ||
                  returningBase
              ? 1.0
              : math
                  .pow(
                    1 + rules.number('loadIncrease'),
                    math.min(week, block - 1) ~/ 2,
                  )
                  .toDouble();
      final total =
          base *
          growth *
          loadFactor *
          (restricted || returningEasyOnly
              ? rules.number('recoveryFactor')
              : 1);
      final spent = thisWeek.fold<double>(
        0,
        (sum, o) => sum + _seconds(o.workout, budget(o.date.weekday)),
      );
      // Do not redistribute a missed Monday's minutes over the rest of the
      // week. All fixed appointments and routines count toward the budget.
      final remaining = math.min(
        total - spent,
        total * available.length / days.length,
      );
      final active = remaining - 360 * available.length;
      if (active < 120 * available.length) {
        warnings.add('infeasible');
        continue;
      }
      final longIndex = schedule.longIndex;
      final longDay = available[longIndex];
      final qualityIndex = alreadyHard ? -1 : schedule.qualityIndex;
      final longLimit = math.min(
        initialLong * growth * loadFactor,
        (config['longCapMinutes'] as num) * 60.0,
      );
      final reserveLong =
          !novice &&
          available.length > 2 &&
          !thisWeek.any((o) => o.workout.templateCode == 'longRun');
      final longSeconds = math.min(
        math.min(budget(longDay), longLimit),
        math.min(active * .5, active - 120 * (available.length - 1)),
      );
      final regular =
          reserveLong
              ? (active - longSeconds) / (available.length - 1)
              : active / available.length;
      for (var index = 0; index < available.length; index++) {
        final day = available[index];
        final date = dateFor(day);
        final cap = budget(day);
        final qualityWeek =
            goal == 'runFaster' ||
            goal == 'speed' ||
            (goal == 'firstDistance' ? week >= 2 && week.isEven : week.isEven);
        final quality =
            !novice &&
            !restricted &&
            !returningEasyOnly &&
            !recovery &&
            !taper &&
            qualityWeek &&
            (available.length > 1 || days.length == 1 && week % 3 == 1) &&
            index == qualityIndex &&
            weeklyHard.every((d) => separated(day, d));
        final secondQuality =
            !quality &&
            !returningBase &&
            !restricted &&
            level == RunningLevel.experienced &&
            planning.highLoadTolerated == true &&
            available.length >= 5 &&
            index == 0 &&
            qualityIndex > 0 &&
            separated(available.first, available[qualityIndex]) &&
            separated(available.first, longDay) &&
            weeklyHard.every((d) => separated(available.first, d)) &&
            !recovery &&
            !taper;
        final isLong =
            !quality &&
            index == longIndex &&
            !thisWeek.any((o) => o.workout.templateCode == 'longRun') &&
            (available.length > 1 || days.length == 1 && week % 3 == 2);
        final duration = math.min(
          cap,
          reserveLong && isLong
              ? longSeconds
              : novice
              ? regular
              : math.min(regular, longLimit),
        );
        CardioWorkout workout;
        if (novice) {
          final stage = planning.runWalkStage.clamp(
            0,
            rules.runWalk.length - 1,
          );
          final template = rules.runWalk[stage];
          final walking = planning.walkPreparation == true;
          final work = (template['run'] as num).toDouble(),
              rest = (template['walk'] as num).toDouble();
          final count = math.max(
            1,
            math.min(
              template['repeat'] as int,
              ((duration - 60 + rest) / (work + rest)).floor(),
            ),
          );
          workout = CardioWorkout(
            name: t(walking ? 'walkPreparation' : 'runWalk'),
            templateCode: walking ? 'walkPreparation' : 'runWalk',
            ruleVersion: rules.version,
            runWalkStage: stage,
            targetsUpdatedAt: start,
            trainingPhase: recovery ? 'recovery' : 'base',
            steps:
                walking
                    ? [
                      CardioStep(
                        role: CardioStepRole.work,
                        amount: math.min(
                          duration,
                          (planning.walkMinutes ?? 15) * 60.0,
                        ),
                        movement: 'walk',
                        primaryTarget: 'effort',
                        targetSource: 'effort',
                      ),
                    ]
                    : [
                      CardioStep(
                        role: CardioStepRole.work,
                        amount: math.min(work, duration - 60),
                        repeat: count,
                        recoverySeconds: rest,
                        primaryTarget: 'effort',
                        targetSource: 'effort',
                      ),
                      CardioStep(
                        amount: 60,
                        role: CardioStepRole.cooldown,
                        movement: 'walk',
                        primaryTarget: 'effort',
                        targetSource: 'effort',
                      ),
                    ],
            warmup: CardioTraining.routine('running'),
            cooldown: CardioTraining.routine('running', cooling: true),
          );
        } else {
          final code =
              quality || secondQuality
                  ? returningBase
                      ? 'progression'
                      : rotation[(week - week ~/ 4 + (secondQuality ? 2 : 0)) %
                          rotation.length]
                  : isLong
                  ? 'longRun'
                  : 'easySession';
          final steps = <CardioStep>[];
          CardioStep prescribe(
            double amount,
            CardioIntensity intensity, {
            CardioStepRole role = CardioStepRole.work,
          }) => CardioTraining.prescribe(
            p,
            intensity,
            amount: amount,
            now: start,
          ).copyWith(role: role);
          if (!quality && !secondQuality) {
            steps.add(prescribe(duration, CardioIntensity.easy));
          } else if (code == 'progression') {
            final easyTarget = prescribe(duration * .5, CardioIntensity.easy);
            final normal = prescribe(duration * .2, CardioIntensity.steady);
            steps.addAll([
              easyTarget.copyWith(role: CardioStepRole.warmup),
              CardioTraining.progressionMid(
                normal.copyWith(
                  id: UuidV4.generate(),
                  amount: duration * .15,
                  targetVariant: 'progressionMid',
                ),
                easyTarget.maxSpeed,
              ),
              normal,
              prescribe(
                duration * .15,
                CardioIntensity.easy,
                role: CardioStepRole.cooldown,
              ),
            ]);
          } else {
            final warm = duration * .35,
                cool = duration * .2,
                available = duration - warm - cool;
            final repetitions =
                code == 'tempo'
                    ? 1
                    : math.min(
                      beginner ? 4 : 6,
                      math.max(1, (available / (beginner ? 150 : 240)).floor()),
                    );
            final rest =
                repetitions > 1
                    ? math.min(
                      beginner ? 90.0 : 120.0,
                      available / (repetitions * 2),
                    )
                    : 0.0;
            final work = math.min(
              beginner ? 90.0 : double.infinity,
              (available - rest * (repetitions - 1)) / repetitions,
            );
            final remainder =
                available - work * repetitions - rest * (repetitions - 1);
            var stimulus = prescribe(
              work,
              beginner
                  ? CardioIntensity.steady
                  : ['tempo', 'threshold'].contains(code)
                  ? CardioIntensity.threshold
                  : CardioIntensity.interval,
            ).copyWith(repeat: repetitions, recoverySeconds: rest);
            if (beginner) {
              stimulus = CardioTraining.refreshTarget(
                stimulus.copyWith(targetVariant: 'lightInterval'),
                p,
                now: start,
              );
            }
            if (code == 'hills') {
              stimulus = stimulus.copyWith(
                clearTargets: true,
                primaryTarget: 'effort',
                targetSource: 'effort',
              );
            }
            steps.addAll([
              prescribe(
                warm + remainder,
                CardioIntensity.easy,
                role: CardioStepRole.warmup,
              ),
              stimulus,
              prescribe(
                cool,
                CardioIntensity.easy,
                role: CardioStepRole.cooldown,
              ),
            ]);
          }
          FavoriteRunningRoute? route;
          double? estimated;
          if (easy != null && !restricted) {
            // Legacy distances migrate on read. An explicitly empty list means
            // that the user removed them; never resurrect the old preference.
            final preferences = planning.favoriteRoutes;
            // Fixed quality/recovery repetitions remain unchanged. Only the last easy
            // portion fills the chosen total, using live total distance at runtime.
            double estimateMeters(CardioStep s) =>
                s.goal == StepGoal.distance
                    ? s.amount
                    : s.amount * s.repeat * (s.maxSpeed ?? easy) +
                        s.recoverySeconds *
                            (s.repeat - 1) *
                            easy *
                            rules.number('recoverySpeedFactor');
            final priorMeters = steps
                .take(steps.length - 1)
                .fold<double>(0, (sum, s) => sum + estimateMeters(s));
            final priorSeconds = steps
                .take(steps.length - 1)
                .fold<double>(
                  0,
                  (sum, s) =>
                      sum +
                      (s.goal == StepGoal.time
                          ? s.amount * s.repeat +
                              s.recoverySeconds * (s.repeat - 1)
                          : s.amount / easy),
                );
            // 10% time reserve: an easy ceiling is not a promised speed.
            final maximum =
                math.min(duration, cap) *
                easy /
                rules.number('routeTimeReserveFactor');
            route = RunningRoutes.select(
              preferences,
              weekday: day,
              maximumMeters: maximum,
              minimumMeters:
                  (quality || secondQuality)
                      ? priorMeters + easy * 60
                      : isLong
                      ? maximum * .8
                      : 0,
              defaultMeters: rules.number('defaultRouteMeters'),
            );
            if (route != null) {
              final last = steps.removeLast();
              steps.add(
                last.copyWith(
                  goal: StepGoal.distance,
                  amount: route.meters - priorMeters,
                  routeTotalMeters: route.meters,
                ),
              );
              estimated =
                  priorSeconds + (route.meters - priorMeters) / easy + 360;
            }
          }
          workout = CardioWorkout(
            routeName: route?.name,
            routeMeters: route?.meters,
            estimatedSeconds: estimated ?? duration + 360,
            name: t(code),
            templateCode: code,
            ruleVersion: rules.version,
            steps: steps,
            targetsUpdatedAt: start,
            trainingPhase:
                taper
                    ? 'taper'
                    : recovery
                    ? 'recovery'
                    : insufficient
                    ? 'base'
                    : 'build',
            warmup: CardioTraining.routine('running'),
            cooldown: CardioTraining.routine('running', cooling: true),
          );
        }
        workout.validate();
        occurrences.add(
          ScheduledCardioWorkout(
            id: UuidV4.generate(),
            planId: id,
            date: date,
            workout: workout,
          ),
        );
      }
    }
    return RunningPlanProposal(
      id: id,
      request: request,
      occurrences: occurrences,
      baseWeeks: baseWeeks,
      warnings: warnings.toSet().toList(),
    );
  }

  static double _seconds(CardioWorkout workout, double fallback) {
    var seconds = [
      ...workout.warmup,
      ...workout.cooldown,
    ].fold<double>(0, (s, e) => s + e.seconds);
    for (final step in workout.expandedSteps()) {
      if (step.goal == StepGoal.distance && step.maxSpeed == null) {
        return workout.estimatedSeconds ?? fallback + 360;
      }
      seconds +=
          step.goal == StepGoal.time
              ? step.amount
              : step.amount / step.maxSpeed!;
    }
    return seconds;
  }
}
