import 'package:flutter_test/flutter_test.dart';
import 'package:trainy/models/cardio.dart';
import 'package:trainy/models/training_program.dart';
import 'package:trainy/services/cardio_training.dart';
import 'package:trainy/services/running_fitness.dart';
import 'package:trainy/services/running_plan_engine.dart';
import 'package:trainy/services/running_week_schedule.dart';
import 'package:trainy/services/strength_planning.dart';
import 'support/confirmed_profiles.dart';

void main() {
  final monday = DateTime(2030, 1, 7);
  DateTime day(int offset) => DateTime(2030, 1, 7 + offset);
  final engine = AdaptiveRunningPlanEngine();
  RunningPlanProposal calculate({
    int minutes = 120,
    int continuous = 60,
    int start = 0,
    int end = 13,
    int? goal,
    double meters = 5000,
    List<ScheduledCardioWorkout> fixed = const [],
    Map<String, DateTime> origins = const {},
    RunningFitnessSnapshot? fitness,
    Set<DateTime>? heavyDates,
    bool returning = false,
  }) => engine.generate(
    confirmedRunner({
      'continuousMinutes': continuous,
      'returningAfterBreak': returning,
      'planning': {
        ...confirmedPlanning.toJson(),
        'minutesPerSession': 120,
        'weeklyMinutes': minutes,
        if (returning) 'breakWeeks': 12,
      },
    }),
    RunningPlanRequest(
      targetMeters: meters,
      startDate: day(start),
      targetDate: goal == null ? null : day(goal),
      fitness: fitness,
    ),
    (s) => s,
    endDate: day(end),
    fixed: fixed,
    origins: origins,
    heavyDates: heavyDates,
  );
  double duration(ScheduledCardioWorkout o) =>
      o.workout.expandedSteps().fold<double>(
        0,
        (n, s) =>
            n + (s.goal == StepGoal.time ? s.amount : s.amount / s.maxSpeed!),
      ) +
      [
        ...o.workout.warmup,
        ...o.workout.cooldown,
      ].fold<double>(0, (n, r) => n + r.seconds);
  double weekly(RunningPlanProposal plan, int week) => plan.occurrences
      .where((o) => calendarDays(o.date, monday) ~/ 7 == week)
      .fold<double>(0, (n, o) => n + duration(o));

  test(
    'draft round trip retains manual locks, sessions and legacy plan IDs',
    () {
      final plan = calculate();
      final data = plan.toJson();
      final first = (data['occurrences'] as List).first as Map;
      first
        ..remove('planId')
        ..['locked'] = true
        ..['status'] = 'completed'
        ..['sessionId'] = 'session';
      final draft = RunningPlanProposal.fromJson(data, planId: 'legacy');
      expect(draft.occurrences.first.planId, 'legacy');
      expect(draft.occurrences.first.sessionId, 'session');
      expect(draft.occurrences.first.locked, isTrue);
      expect(draft.occurrences.first.status, 'completed');
      expect(draft.occurrences.first.date, plan.occurrences.first.date);
      expect(draft.occurrences.last.planId, plan.occurrences.last.planId);
      expect(
        RunningPlanProposal.fromJson(draft.toJson(), planId: 'other').toJson(),
        draft.toJson(),
      );
    },
  );

  test(
    'a narrow week offers fewer sessions in both sports without dropping either',
    () {
      final choices = RunningWeekSchedule.options(
        available: {1, 4},
        strengthDays: [1, 4],
        runningCount: 3,
        dayMinutes: {1: 45, 4: 45},
        heavyDays: {1, 4},
      );
      expect(choices.first.strengthDays, hasLength(1));
      expect(choices.first.runningDays, hasLength(1));
      expect(choices.first.combinedDays, isEmpty);
    },
  );

  test('a reduced automatic split recalculates heavy days and recovery', () {
    for (final budget in [60, 90]) {
      final options = RunningWeekSchedule.options(
        available: {1, 2, 3, 4},
        strengthDays: [1, 2, 4],
        runningCount: budget == 60 ? 2 : 3,
        dayMinutes: {
          for (final day in [1, 2, 3, 4]) day: budget,
        },
        generatedFocus:
            (n) =>
                StrengthPlanning.splitLabels(
                  n,
                ).map(StrengthPlanning.focus).toList(),
      );
      expect(options, isNotEmpty);
      if (budget == 60) {
        expect(
          options.any(
            (o) => o.strengthDays.length == 2 && o.runningDays.length == 2,
          ),
          isTrue,
        );
      }
      for (final option in options) {
        final focus =
            StrengthPlanning.splitLabels(
              option.strengthDays.length,
            ).map(StrengthPlanning.focus).toList();
        expect(
          StrengthPlanning.recoveryConflicts(option.strengthDays, focus),
          0,
        );
        for (final day in option.combinedDays) {
          expect(
            focus[option.strengthDays.indexOf(day)],
            isNot(contains('legs')),
          );
        }
      }
    }
  });

  test('quality role influences date choice before assigning a hard day', () {
    final selected =
        RunningWeekSchedule.options(
          available: {1, 2, 3, 4, 5, 6, 7},
          strengthDays: [1, 4],
          heavyDays: {1, 4},
          preferredRuns: [2, 5],
          runningCount: 2,
        ).single;
    expect(selected.hasQuality, isTrue);
    expect(selected.runningDays, contains(6));
    expect(selected.combinedDays, isEmpty);
    expect(selected.strengthDays, [1, 4]);
  });

  test('a combined day needs enough time, no heavy legs and user choice', () {
    List<WeekOption> options(int free, {Set<int> hard = const {1, 5}}) =>
        RunningWeekSchedule.options(
          available: {1, 3, 5, 7},
          strengthDays: [1, 3, 5],
          runningCount: 2,
          dayMinutes: {3: free},
          occupiedMinutes: {3: 5},
          heavyDays: hard,
        );
    final choices = options(80);
    expect(choices.first.combinedDays, {3});
    expect(choices.first.minutesByDay[3], 80);
    expect(choices.map((o) => (o.strengthDays.length, o.runningDays.length)), [
      (3, 2),
      (3, 1),
      (2, 2),
    ]);
    for (final constrained in [
      options(79),
      options(80, hard: {1, 3, 5}),
    ]) {
      expect(
        constrained.map((o) => (o.strengthDays.length, o.runningDays.length)),
        [(3, 1), (2, 2)],
      );
    }
    expect(
      RunningWeekSchedule.options(
        available: {1},
        strengthDays: [1],
        runningCount: 1,
        heavyDays: {1},
        dayMinutes: {1: 120},
      ),
      isEmpty,
    );
  });

  test('fixed sessions stay fixed even in reduced alternatives', () {
    final options = RunningWeekSchedule.options(
      available: {1, 2, 3, 4},
      strengthDays: [1, 2, 3],
      runningCount: 2,
      fixedRuns: {4},
      fixedStrength: {1, 3},
    );
    expect(options, isNotEmpty);
    for (final option in options) {
      expect(option.runningDays, contains(4));
      expect(option.strengthDays, containsAll([1, 3]));
    }
  });

  test('start and end are inclusive calendar dates, without catch-up', () {
    final start = RunningWeekSchedule.startDate(
      DateTime(2023),
      now: DateTime.utc(2030, 1, 7, 23),
      effectiveFrom: DateTime(2030, 1, 9, 10),
    );
    expect(start, day(2));
    final partial = calculate(start: 2, end: 9);
    expect(partial.occurrences.map((o) => o.date), [
      day(2),
      day(4),
      day(7),
      day(9),
    ]);
    expect(weekly(partial, 0), lessThanOrEqualTo(80 * 60));
    expect(weekly(partial, 1), lessThanOrEqualTo(80 * 60));
    expect(() => calculate(start: 2, end: 1), throwsStateError);
  });

  test('editing a moved run twice keeps its content and identity', () {
    final first = calculate(), next = calculate();
    final old = first.occurrences.first;
    final moved = ScheduledCardioWorkout(
      id: old.id,
      planId: old.planId,
      date: day(1),
      workout: CardioWorkout(name: 'My run', steps: [CardioStep(amount: 710)]),
    );
    final edited = RunningPlanProposal(
      id: first.id,
      request: first.request,
      occurrences: [moved, ...first.occurrences.skip(1)],
      baseWeeks: first.baseWeeks,
      warnings: first.warnings,
    );
    final result = RunningWeekSchedule.reconcileEdits(
      edited,
      next,
      {old.id},
      origins: {old.id: day(0)},
    );
    expect(
      result.occurrences.map((o) => o.id),
      first.occurrences.map((o) => o.id),
    );
    expect(result.occurrences.first, same(moved));
    expect(
      () => RunningWeekSchedule.reconcileEdits(
        edited,
        next,
        {old.id},
        origins: {old.id: day(18)},
      ),
      throwsStateError,
    );
    expect(
      () => RunningWeekSchedule.reconcileEdits(edited, next, {'missing'}),
      throwsStateError,
    );
  });

  test('a moved fixed run counts once for frequency and duration', () {
    final fixed = ScheduledCardioWorkout(
      id: 'moved',
      planId: 'p',
      date: day(1),
      locked: true,
      workout: CardioWorkout(name: 'Fixed', steps: [CardioStep(amount: 3600)]),
    );
    final adjusted = calculate(fixed: [fixed], origins: {'moved': day(0)});
    expect(adjusted.occurrences.map((o) => o.date.weekday), [3, 5, 1, 3, 5]);
    expect(weekly(adjusted, 0) + duration(fixed), lessThanOrEqualTo(120 * 60));
  });

  test(
    'a single manual appointment consumes capacity even without an origin',
    () {
      final fixed = ScheduledCardioWorkout(
        id: 'manual',
        planId: 'p',
        date: day(5),
        locked: true,
        workout: CardioWorkout(
          name: 'Fixed',
          steps: [CardioStep(amount: 1200)],
        ),
      );
      final proposal = calculate(fixed: [fixed]);
      expect(proposal.occurrences.map((o) => o.date.weekday), [1, 3, 1, 3, 5]);
    },
  );

  test(
    'sparse tracking does not erase a confirmed week or inflate the long run',
    () {
      final sparse = calculate(
        fitness: RunningFitnessSnapshot(
          asOf: monday,
          sourceIds: const ['one'],
          weeklySeconds: 600,
          longestSeconds: 2400,
        ),
      );
      expect(weekly(sparse, 0), weekly(calculate(), 0));
      expect(weekly(sparse, 0), lessThanOrEqualTo(120 * 60));
      expect(weekly(calculate(minutes: 45), 0), lessThanOrEqualTo(45 * 60));
      expect(
        weekly(calculate(returning: true), 0),
        lessThan(weekly(calculate(), 0)),
      );
    },
  );

  test('walk breaks, warmup and cooldown fit the same recovery budget', () {
    final plan = calculate(minutes: 60, continuous: 10, end: 27);
    expect(plan.occurrences, hasLength(12));
    expect(weekly(plan, 0), lessThanOrEqualTo(60 * 60));
    expect(weekly(plan, 3), lessThanOrEqualTo(48 * 60));
    expect(weekly(plan, 3), lessThan(weekly(plan, 0)));
  });

  test('race taper precedes the event and wins over the fourth week rule', () {
    final plan = calculate(
      minutes: 240,
      continuous: 90,
      meters: 42195,
      goal: 140,
      end: 180,
    );
    expect(plan.occurrences.last.date.isBefore(day(140)), isTrue);
    expect(weekly(plan, 17), greaterThan(weekly(plan, 18)));
    expect(weekly(plan, 18), greaterThan(weekly(plan, 19)));
    expect(plan.occurrences.last.workout.trainingPhase, 'taper');
    final early = calculate(goal: 11, end: 20);
    expect(early.occurrences.last.date, day(9));
    expect(early.occurrences.last.workout.trainingPhase, 'taper');
    expect(early.warnings, contains('infeasible'));
  });
}
