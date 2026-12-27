import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:trainy/l10n/generated/app_localizations.dart';
import 'package:trainy/models/training_program.dart';
import 'package:trainy/navigation/main_navigation.dart';
import 'package:trainy/providers/active_workout_provider.dart';
import 'package:trainy/providers/cardio_provider.dart';
import 'package:trainy/providers/progress_provider.dart';
import 'package:trainy/providers/training_program_provider.dart';
import 'package:trainy/repositories/training_program_repository.dart';
import 'package:trainy/screens/plan_home_screen.dart';
import 'package:trainy/screens/training_plan_screen.dart';
import 'package:trainy/themes/app_theme.dart';
import 'package:trainy/widgets/trainy_icon.dart';
import 'package:trainy/widgets/week_activity_card.dart';

class _RestDays extends TrainingProgramRepository {
  @override
  Future<List<ProgramEntry>> weekEntries(
    TrainingProgram? p,
    DateTime from,
    DateTime to,
  ) async => [];
}

Widget _homeFixture({
  Widget child = const MainNavigation(),
  DateTime? end,
  String language = 'de',
  double scale = 1,
}) {
  final plan = TrainingProgram(
    name: 'Trainingsplan',
    runningGoal: 'runFaster',
    runningDays: [1, 3, 5],
    start: DateTime(2026, 10, 27),
    endDate: end,
  );
  return MultiProvider(
    providers: [
      ChangeNotifierProvider(
        create:
            (_) =>
                TrainingProgramProvider(repository: _RestDays())
                  ..loaded = true
                  ..active = plan
                  ..plans = [plan],
      ),
      ChangeNotifierProvider(create: (_) => ActiveWorkoutProvider()),
      ChangeNotifierProvider(create: (_) => CardioProvider()),
      ChangeNotifierProvider(create: (_) => ProgressProvider()),
    ],
    child: MaterialApp(
      debugShowCheckedModeBanner: false,
      locale: Locale(language),
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      theme: AppTheme.dark(const Color(0xFFFF5F1F)),
      builder:
          (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
      home: child,
    ),
  );
}

void main() {
  for (final language in ['de', 'en']) {
    testWidgets(
      'icon navigation preserves tooltips and tab semantics in $language',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(360, 844);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        await tester.pumpWidget(_homeFixture(language: language));
        await tester.pumpAndSettle();
        final nav = tester.widget<NavigationBar>(find.byType(NavigationBar));
        expect(
          nav.labelBehavior,
          NavigationDestinationLabelBehavior.alwaysHide,
        );
        final sunday = find.text(language == 'de' ? 'So' : 'Sun');
        expect(sunday.hitTestable(), findsOneWidget);
        expect(tester.getRect(sunday).right, lessThanOrEqualTo(360));
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
        expect(
          find.descendant(
            of: find.byType(NavigationBar),
            matching: find.byType(TrainyIcon),
          ),
          findsNWidgets(4),
        );
        for (final item in nav.destinations.cast<NavigationDestination>()) {
          expect(find.byTooltip(item.label), findsOneWidget);
          expect(
            find.bySemanticsLabel(RegExp('^${item.label}\\n')),
            findsWidgets,
          );
        }
        expect(
          find.descendant(
            of: find.byType(WeekActivityCard),
            matching: find.text(language == 'de' ? 'Ruhetag' : 'Rest day'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byType(TrainingPlanCard),
            matching: find.text(
              language == 'de' ? 'Frei trainieren' : 'Train freely',
            ),
          ),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'week weekdays keep full dates accessible and expired plans open the calendar',
    (tester) async {
      final today = DateTime(2026, 12, 26);
      DateTime? opened;
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 860);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      await tester.pumpWidget(
        _homeFixture(
          end: DateTime(2026, 12, 18),
          scale: 1.8,
          child: PlanHomeScreen(
            todayOverride: today,
            onOpenCalendar: (date) => opened = date,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Mo'), findsOneWidget);
      expect(find.text('Mo\n21'), findsNothing);
      expect(find.bySemanticsLabel(RegExp('21.*2026')), findsWidgets);
      expect(find.text('Ruhetag'), findsNothing);
      await tester.ensureVisible(find.text('Nächste Wochen planen'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Nächste Wochen planen'));
      expect(opened, today);
      await tester.scrollUntilVisible(
        find.text('Spruch des Tages'),
        240,
        scrollable: find.byType(Scrollable).first,
      );
      expect(tester.takeException(), isNull);
    },
  );
}
