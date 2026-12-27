import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:trainy/l10n/generated/app_localizations.dart';
import 'package:trainy/models/cardio.dart';
import 'package:trainy/models/training_program.dart';
import 'package:trainy/providers/cardio_provider.dart';
import 'package:trainy/providers/training_program_provider.dart';
import 'package:trainy/repositories/cardio_repository.dart';
import 'package:trainy/repositories/training_program_repository.dart';
import 'package:trainy/screens/training_plan_screen.dart';
import 'package:trainy/widgets/plan_week_block.dart';

class _Receipt extends Fake implements CardioMoveReceipt {}

class _Runs extends Fake implements CardioRepository {
  final plan = TrainingProgram(
    name: 'Plan',
    start: DateTime(2030, 1, 7),
    runningDays: [1],
  );
  final workout = CardioWorkout(name: 'Testlauf', steps: [CardioStep()]);
  final receipt = _Receipt();
  DateTime? destination;
  int moves = 0;
  bool failRefresh = false;
  bool started = false;

  ProgramEntry get entry {
    final date = destination ?? plan.start;
    return ProgramEntry(
      id: 'run',
      planId: plan.id,
      date: date,
      name: workout.name,
      kind: 'running',
      sessionId: started ? 'active' : null,
      cardio: ScheduledCardioWorkout(
        id: 'run',
        planId: plan.id,
        date: date,
        workout: workout,
        locked: destination != null,
      ),
    );
  }

  @override
  Future<CardioMoveReceipt?> move(
    ScheduledCardioWorkout occurrence,
    DateTime date, {
    bool future = false,
  }) async {
    moves++;
    destination = date;
    return receipt;
  }

  @override
  Future<void> undoMove(CardioMoveReceipt? value) async {
    if (!identical(value, receipt)) throw StateError('wrong receipt');
    destination = null;
  }
}

class _Plans extends Fake implements TrainingProgramRepository {
  _Plans(this.runs);
  final _Runs runs;

  @override
  Future<List<ProgramEntry>> weekEntries(
    TrainingProgram? p,
    DateTime from,
    DateTime to,
  ) async {
    if (runs.failRefresh && runs.destination != null) {
      runs.failRefresh = false;
      throw StateError('Refresh failed');
    }
    return [runs.entry];
  }

  @override
  Future<List<ProgramEntry>> entries(
    TrainingProgram p,
    DateTime from,
    DateTime to,
  ) async => [runs.entry];
}

class _Cardio extends CardioProvider {
  _Cardio(_Runs runs) : super(repository: runs);
  @override
  Future<void> load() async {
    revision++;
    notifyListeners();
  }
}

class _Store extends TrainingProgramProvider {
  _Store(_Runs runs) : super(repository: _Plans(runs));
  // The key changes and disposes the original week before loading completes.
  @override
  Future<void> load() => WidgetsBinding.instance.endOfFrame;
}

void main() {
  for (final (started, retry) in [
    (false, false),
    (true, false),
    (false, true),
  ]) {
    testWidgets(
      'undo survives a week rebuild, run started: $started, retry: $retry',
      (tester) async {
        final runs = _Runs()..failRefresh = retry;
        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider<CardioProvider>(
                create: (_) => _Cardio(runs),
              ),
              ChangeNotifierProvider<TrainingProgramProvider>(
                create: (_) => _Store(runs),
              ),
            ],
            child: MaterialApp(
              locale: const Locale('de'),
              supportedLocales: AppLocalizations.supportedLocales,
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              home: Scaffold(
                body: SingleChildScrollView(
                  child: Consumer<CardioProvider>(
                    builder:
                        (_, cardio, __) => PlanWeekView(
                          key: ValueKey(cardio.revision),
                          date: runs.plan.start,
                          program: runs.plan,
                          onDateChanged: (_) {},
                        ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final week = tester.widget<PlanWeekBlock>(find.byType(PlanWeekBlock));
        final destination = DateTime(2030, 1, 8);
        week.onMove!(week.entries.single, destination);
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey(1)), findsOneWidget);
        expect(runs.destination, destination);
        if (retry) {
          await tester.tap(find.text('Erneut versuchen'));
          await tester.pumpAndSettle();
        }
        expect(runs.moves, 1);
        final refreshed = tester.widget<PlanWeekBlock>(
          find.byType(PlanWeekBlock),
        );
        expect(refreshed.entries.single.date, destination);
        runs.started = started;
        await tester.tap(find.text('Rückgängig'));
        await tester.pumpAndSettle();
        expect(runs.destination, started ? destination : null);
        if (started) {
          expect(
            find.text('Nicht gespeichert. Bitte erneut versuchen.'),
            findsOneWidget,
          );
        } else {
          expect(find.byKey(const ValueKey(2)), findsOneWidget);
        }
        expect(tester.takeException(), isNull);
      },
    );
  }
}
