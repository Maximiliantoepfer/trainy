import 'package:flutter_test/flutter_test.dart';
import 'package:trainy/models/cardio.dart';
import 'package:trainy/models/strength_plan.dart';
import 'package:trainy/models/training_program.dart';
import 'package:trainy/models/workout_planning.dart';
import 'package:trainy/services/plan_calendar_conflicts.dart';

void main() {
  final monday = DateTime(2026, 12, 21);
  final tuesday = DateTime(2026, 12, 22);

  TrainingProgram plan({
    int limit = 60,
    String label = 'upper',
    StrengthPlanProposal? proposal,
  }) => TrainingProgram(
    id: 'new',
    name: 'Mix',
    start: monday,
    slots: [ProgramSlot(id: 's', weekday: 1, label: label)],
    strengthSettings: {
      'dailyLimit': limit,
      'minutes': 45,
      if (proposal != null) 'proposal': proposal.toJson(),
    },
  );

  ProgramEntry lift({
    String id = 'lift',
    DateTime? day,
    String? session,
    bool completed = false,
    String? split,
    String workout = 'w',
  }) => ProgramEntry(
    id: id,
    planId: 'new',
    slotId: 's',
    workoutId: workout,
    date: day ?? monday,
    name: 'Gym',
    kind: 'strength',
    sessionId: session,
    completed: completed,
    splitSourceId: split,
  );

  ProgramEntry run({
    String id = 'run',
    DateTime? day,
    String status = 'planned',
    String? session,
    CardioWorkout? workout,
  }) => ProgramEntry(
    id: id,
    planId: 'old',
    date: day ?? monday,
    name: 'Run',
    kind: 'running',
    cardio: ScheduledCardioWorkout(
      id: id,
      planId: 'old',
      locked: true,
      date: day ?? monday,
      status: status,
      sessionId: session,
      workout:
          workout ??
          CardioWorkout(name: 'Run', steps: [CardioStep(amount: 1800)]),
    ),
  );

  final first = PlanCalendarConflicts.first;

  test('20 or 40 min strength plus a 30 min run warns in both orders', () {
    StrengthVariantDraft variant(String id, int minutes) =>
        StrengthVariantDraft(
          profileId: id,
          name: id,
          warmupSeconds: 0,
          exercises: [
            StrengthExerciseDraft(
              catalogId: 'timed',
              prescription: StrengthPrescription(
                sets: 1,
                durationSeconds: minutes * 60 - 45,
              ),
            ),
          ],
        );
    final home = variant('Home', 20), gym = variant('Gym', 40);
    for (final variants in [
      [home, gym],
      [gym, home],
    ]) {
      final proposal = StrengthPlanProposal(
        workouts: [
          StrengthWorkoutDraft(
            id: 'w',
            slotId: 's',
            name: 'Upper',
            variants: variants,
          ),
        ],
      );
      final conflict = first(plan(proposal: proposal), [lift(), run()]);
      expect(conflict, isNotNull);
      expect(conflict!.minutes, 70);
      expect(conflict.minimumMinutes, 50);
      expect(conflict.durationLabel, '50–70');
      expect(conflict.fitsAtSomeLocations, isTrue);
      expect(conflict.shortestLocations, ['Home']);
      expect(
        first(plan(proposal: proposal, limit: 49), [
          lift(),
          run(),
        ])!.fitsAtSomeLocations,
        isFalse,
      );
      expect(
        first(plan(proposal: proposal, limit: 70), [lift(), run()]),
        isNull,
      );
    }
  });

  test('incomplete older drafts and runs without a pace use plan budgets', () {
    final old = plan().copyWith(
      strengthSettings: {
        'dailyLimit': 50,
        'minutes': 35,
        'runMinutes': 23,
        'proposal': {
          'workouts': [
            {'slotId': 's', 'id': 'w'},
          ],
        },
      },
    );
    final route = CardioWorkout(
      name: 'Distance',
      steps: [CardioStep(goal: StepGoal.distance, amount: 3000)],
    );
    expect(first(old, [lift(), run(workout: route)])!.minutes, 58);
  });

  test(
    'a kept run also present in fixed runs counts once, by calendar day',
    () {
      final kept = run(day: DateTime(2026, 12, 21, 17));
      final entries = [lift(), kept, kept];
      final conflict = first(plan(), entries)!;
      expect(conflict.date, monday);
      expect(conflict.minutes, 75);
      expect(conflict.limit, 60);
      expect(conflict.heavyLegs, isFalse);
      expect(conflict.entries, [entries.first, kept]);
      expect(entries, hasLength(3));
      expect(first(plan(limit: 75), entries), isNull);
    },
  );

  test('returns the earliest actual conflict, not a recurring weekday', () {
    final later = [
      lift(id: 'moved', day: tuesday),
      run(id: 'later', day: tuesday),
    ];
    expect(first(plan(), [lift(), later.last]), isNull);
    expect(first(plan(), [...later, run(), lift()])!.date, monday);
    expect(first(plan(), later)!.date, tuesday);
  });

  test('leg-heavy training conflicts even when both sessions fit', () {
    final conflict =
        first(plan(limit: 90, label: 'fullBody'), [run(), lift()])!;
    expect(conflict.heavyLegs, isTrue);
    expect(conflict.minutes, 75);
    expect(first(plan(limit: 90), [run(), lift()]), isNull);
  });

  test(
    'counts timed intervals, between-repeat recovery and both routines once',
    () {
      final workout = CardioWorkout(
        name: 'Intervals',
        steps: [CardioStep(amount: 240, repeat: 3, recoverySeconds: 60)],
        warmup: const [RoutineStep('warm')],
        cooldown: const [RoutineStep('cool', seconds: 31)],
        estimatedSeconds: 840,
      );
      expect(first(plan(), [lift(), run(workout: workout)])!.minutes, 61);
    },
  );

  test('distance estimate covers warmup and cooldown already', () {
    final workout = CardioWorkout(
      name: 'Route',
      steps: [CardioStep(amount: 2000, goal: StepGoal.distance)],
      warmup: const [RoutineStep('warm')],
      cooldown: const [RoutineStep('cool')],
      estimatedSeconds: 900,
    );
    expect(first(plan(), [lift(), run(workout: workout)]), isNull);
  });

  test('uses the preview strength variant with routines unless replaced', () {
    const exercise = StrengthExerciseDraft(
      catalogId: 'timed',
      prescription: StrengthPrescription(sets: 1, durationSeconds: 300),
    );
    const proposal = StrengthPlanProposal(
      workouts: [
        StrengthWorkoutDraft(
          id: 'w',
          slotId: 's',
          name: 'Gym',
          variants: [
            StrengthVariantDraft(
              profileId: 'home',
              name: 'Home',
              warmupSeconds: 0,
              exercises: [exercise],
              warmup: [exercise],
              cooldown: [exercise],
            ),
          ],
        ),
      ],
    );
    final p = plan(limit: 45, proposal: proposal);
    expect(first(p, [lift(), run()])!.minutes, 46);
    expect(first(p, [lift(workout: 'swap'), run()])!.minutes, 75);
  });

  test('started and completed entries stay fixed and consume time', () {
    final done = lift(completed: true, session: 'finished');
    final active = run(session: 'started');
    expect(first(plan(), [done, active]), isNull);
    expect(
      first(plan(), [lift(session: 'active'), run(status: 'completed')]),
      isNull,
    );
    expect(first(plan(), [done, run()])!.entries.first, same(done));
    expect(first(plan(), [lift(), active])!.minutes, 75);
    expect(active.cardio!.sessionId, 'started');
  });

  test('same-day split parts share a budget, distinct runs still add up', () {
    final parts = [
      lift(id: 'a', split: 'original'),
      lift(id: 'b', split: 'original'),
    ];
    expect(first(plan(limit: 75), [...parts, run()]), isNull);
    expect(first(plan(), [...parts, run(), run(id: 'second')])!.minutes, 105);
  });

  test('ignores skipped runs, unrelated sports and single-sport days', () {
    final bike = CardioWorkout(
      name: 'Bike',
      sport: CardioSport.cycling,
      steps: [CardioStep(amount: 3600)],
    );
    expect(
      first(plan(), [
        run(status: 'skipped'),
        run(id: 'bike', workout: bike),
        lift(),
      ]),
      isNull,
    );
    expect(first(plan(), [lift(), lift(id: 'second')]), isNull);
    expect(first(plan(limit: 15), [run()]), isNull);
  });
}
