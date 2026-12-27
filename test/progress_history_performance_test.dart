import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:trainy/l10n/generated/app_localizations.dart';
import 'package:trainy/models/workout_entry.dart';
import 'package:trainy/providers/active_workout_provider.dart';
import 'package:trainy/providers/exercise_provider.dart';
import 'package:trainy/providers/progress_provider.dart';
import 'package:trainy/providers/workout_provider.dart';
import 'package:trainy/screens/progress_screen.dart';

class _History extends ProgressProvider {
  _History(int count)
    : entries = List.generate(
        count,
        (i) => WorkoutEntry(
          id: i.toString(),
          workoutId: '1',
          date: DateTime(2026, 12, 27).subtract(Duration(days: i)),
          results: const {
            '1': {'sets': 3},
          },
          durationSeconds: 2400,
        ),
      );
  @override
  final List<WorkoutEntry> entries;
  @override
  Future<void> loadData() async {}
  void refreshView() => notifyListeners();
}

class _Workouts extends WorkoutProvider {
  @override
  Future<void> loadWorkouts() async {}
}

void main() {
  for (final count in [50, 500, 2000]) {
    testWidgets('Scroll and rebuild history with $count sessions', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(392, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final history = _History(count);
      addTearDown(history.dispose);
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<ProgressProvider>.value(value: history),
            ChangeNotifierProvider<WorkoutProvider>(create: (_) => _Workouts()),
            ChangeNotifierProvider(create: (_) => ActiveWorkoutProvider()),
            ChangeNotifierProvider(create: (_) => ExerciseProvider()),
          ],
          child: const MaterialApp(
            locale: Locale('de'),
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            home: ProgressScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final list = find.byType(ListView).first;
      final delegate = tester.widget<ListView>(list).childrenDelegate;
      final built =
          delegate is SliverChildListDelegate ? delegate.children.length : 0;
      expect(delegate, isA<SliverChildBuilderDelegate>());
      final samples = <int>[];
      for (var i = 0; i < 9; i++) {
        final clock = Stopwatch()..start();
        await tester.drag(list, const Offset(0, -320));
        history.refreshView();
        await tester.pumpAndSettle();
        if (i > 1) samples.add(clock.elapsedMicroseconds);
      }
      samples.sort();
      debugPrint(
        'progress: $count sessions, eager rows $built, median scroll + rebuild ${samples[3]} us',
      );
      expect(tester.takeException(), isNull);
    });
  }
}
