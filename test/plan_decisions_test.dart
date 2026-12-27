import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trainy/l10n/generated/app_localizations.dart';
import 'package:trainy/models/cardio.dart';
import 'package:trainy/models/training_program.dart';
import 'package:trainy/services/running_week_schedule.dart';
import 'package:trainy/widgets/plan_controls.dart';
import 'package:trainy/widgets/plan_move_sheet.dart';
import 'package:trainy/widgets/plan_week_setup.dart';

void main() {
  final start = DateTime(2030, 1, 7);
  final plan = TrainingProgram(
    id: 'mixed',
    name: 'Mix',
    start: start,
    slots: [ProgramSlot(id: 's', weekday: 1, label: 'upper')],
    runningDays: const [2],
    strengthSettings: const {'minutes': 45, 'dailyLimit': 60},
  );
  final first = ProgramEntry(
    id: 'lift',
    planId: plan.id,
    slotId: 's',
    date: start,
    name: 'Upper',
    kind: 'strength',
  );
  final second = ProgramEntry(
    id: 'second',
    planId: plan.id,
    date: DateTime(2030, 1, 8),
    name: 'Legs',
    kind: 'strength',
  );

  Widget app(WidgetBuilder builder) => MaterialApp(
    locale: const Locale('en'),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(body: Builder(builder: builder)),
  );

  testWidgets(
    'a conflicting change waits for confirmation and offers the exact swap',
    (tester) async {
      ProgramEntry? choice;
      await tester.pumpWidget(
        app(
          (context) => TextButton(
            onPressed: () async {
              choice = await chooseMoveTarget(
                context,
                plan,
                first,
                second.date,
                [first, second],
              );
            },
            child: const Text('Open'),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(choice, isNull);
      expect(find.textContaining('Swap with'), findsOneWidget);
      expect(
        tester
            .widget<ListTile>(
              find.widgetWithText(ListTile, 'Schedule alongside'),
            )
            .enabled,
        isFalse,
      );
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(choice, isNull);
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('Swap with'));
      await tester.pumpAndSettle();
      expect(choice?.id, 'second');
      expect(first.date, start);
    },
  );

  testWidgets(
    'a swap checks both days and the series checks later collisions',
    (tester) async {
      ProgramEntry run(DateTime day, String id) => ProgramEntry(
        id: id,
        date: day,
        planId: plan.id,
        kind: 'running',
        name: id,
        cardio: ScheduledCardioWorkout(
          id: id,
          planId: plan.id,
          date: day,
          workout: CardioWorkout(name: id, steps: [CardioStep(amount: 1800)]),
        ),
      );
      final otherLift = ProgramEntry(
        id: 'later',
        planId: plan.id,
        slotId: 's',
        date: DateTime(2030, 1, 14),
        kind: 'strength',
        name: 'Later',
      );
      final targetRun = run(second.date, 'Target');
      final laterRun = run(DateTime(2030, 1, 15), 'Run');
      await tester.pumpWidget(
        app(
          (context) => Column(
            children: [
              TextButton(
                onPressed:
                    () => chooseMoveTarget(context, plan, first, second.date, [
                      first,
                      targetRun,
                      ProgramEntry(
                        id: 'busy',
                        planId: plan.id,
                        date: start,
                        name: 'Stays',
                        kind: 'strength',
                      ),
                    ]),
                child: const Text('Open'),
              ),
              TextButton(
                onPressed:
                    () => confirmSeriesMove(context, plan, first, second.date, [
                      first,
                      otherLift,
                      laterRun,
                    ]),
                child: const Text('Series'),
              ),
            ],
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<ListTile>(find.widgetWithText(ListTile, 'Swap with Target'))
            .enabled,
        isFalse,
      );
      expect(find.textContaining('75 / 60 min'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Series'));
      await tester.pumpAndSettle();
      expect(find.textContaining('75 / 60 min'), findsOneWidget);
      expect(find.text('Apply changes'), findsNothing);
      expect(find.text('Cancel'), findsOneWidget);
    },
  );

  testWidgets(
    'a blank opening week links to the earliest upcoming planned run',
    (tester) async {
      ScheduledCardioWorkout run(int offset, {String status = 'planned'}) =>
          ScheduledCardioWorkout(
            id: '$offset',
            planId: plan.id,
            date: start.add(Duration(days: offset)),
            status: status,
            workout: CardioWorkout(name: 'Run $offset', steps: [CardioStep()]),
          );
      DateTime? opened;
      Widget show(List<ScheduledCardioWorkout> runs) => app(
        (_) => NextRunLink(
          runs: runs,
          start: start,
          onOpen: (date) => opened = date,
        ),
      );
      await tester.pumpWidget(
        show([run(14), run(2, status: 'completed'), run(8), run(-1)]),
      );
      await tester.tap(find.text('Run 8'));
      expect(opened, DateTime(2030, 1, 15));
      await tester.pumpWidget(show([run(10), run(6)]));
      expect(find.textContaining('Next session'), findsNothing);
    },
  );

  testWidgets('a restart keeps all, selected or no fixed appointments', (
    tester,
  ) async {
    var selected = <String>{};
    await tester.pumpWidget(
      app(
        (context) => StatefulBuilder(
          builder:
              (context, setState) => SingleChildScrollView(
                child: CarryOverSelection(
                  entries: [first, second],
                  selected: selected,
                  onChanged: (ids) => setState(() => selected = ids),
                ),
              ),
        ),
      ),
    );
    await tester.tap(find.text('Select all'));
    await tester.pumpAndSettle();
    expect(selected, {'lift', 'second'});
    await tester.tap(find.text('Upper'));
    await tester.pumpAndSettle();
    expect(selected, {'second'});
    await tester.tap(find.text('Keep none'));
    await tester.pumpAndSettle();
    expect(selected, isEmpty);
  });

  testWidgets(
    'five requested sessions on four days show choices, never pre-commit',
    (tester) async {
      final options = RunningWeekSchedule.options(
        available: {1, 2, 3, 4},
        strengthDays: [1, 2, 3],
        runningCount: 2,
        dayMinutes: {1: 90, 2: 90, 3: 90, 4: 90},
        heavyDays: {2},
      );
      WeekOption? result;
      await tester.pumpWidget(
        app(
          (context) => TextButton(
            onPressed: () async {
              result = await chooseWeek(
                context,
                options,
                requestedStrength: 3,
                requestedRunning: 2,
                changedMinutes: const {'strength': (60, 45)},
              );
            },
            child: const Text('Choose'),
          ),
        ),
      );
      await tester.tap(find.text('Choose'));
      await tester.pumpAndSettle();
      expect(result, isNull);
      expect(find.textContaining('60 → 45 min'), findsOneWidget);
      expect(find.textContaining('Recommended'), findsOneWidget);
      await tester.tap(find.textContaining('Recommended'));
      await tester.pumpAndSettle();
      expect(result!.combinedDays, hasLength(1));
      expect(result!.combinedDays, isNot(contains(2)));
      expect(result!.runningDays, hasLength(2));
      expect(result!.strengthDays, hasLength(3));
    },
  );
}
