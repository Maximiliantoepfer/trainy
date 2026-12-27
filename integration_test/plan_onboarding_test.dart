import 'package:trainy/screens/strength_profile_screen.dart';
import 'package:trainy/screens/training_plan_screen.dart';
import 'package:trainy/services/catalog_repository.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:provider/provider.dart';
import 'package:sqflite/sqflite.dart';
import 'package:trainy/l10n/generated/app_localizations.dart';
import 'package:trainy/providers/active_workout_provider.dart';
import 'package:trainy/providers/cardio_provider.dart';
import 'package:trainy/providers/training_program_provider.dart';
import 'package:trainy/providers/workout_provider.dart';
import 'package:trainy/providers/progress_provider.dart';
import 'package:trainy/repositories/cardio_repository.dart';
import 'package:trainy/repositories/training_program_repository.dart';
import 'package:trainy/repositories/workout_planning_repository.dart';
import 'package:trainy/screens/cardio_profile_screen.dart';
import 'package:trainy/screens/plan_home_screen.dart';
import 'package:trainy/screens/training_plan_setup_screen.dart';
import 'package:trainy/screens/welcome_setup_screen.dart';
import 'package:trainy/services/app_database.dart';
import 'package:trainy/services/database_service.dart';
import 'package:trainy/themes/app_theme.dart';
import 'package:trainy/providers/training_profile_provider.dart';
import 'package:trainy/repositories/training_profile_repository.dart';
import 'package:trainy/services/data_lifecycle_coordinator.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:trainy/models/cardio.dart';
import 'package:trainy/models/training_program.dart';
import 'package:trainy/models/running_preferences.dart';
import 'package:trainy/services/cardio_training.dart';
import 'package:trainy/services/cardio_health_service.dart';
import 'package:trainy/widgets/running_recommendation_card.dart';
import 'package:trainy/widgets/running_forecast_view.dart';

AthleteRunningProfile _runningProfile() => AthleteRunningProfile(
  referenceSeconds: 2700,
  continuousMinutes: 45,
  recentRunsPerWeek: 3,
  level: RunningLevel.beginner,
  experienceMonths: 2,
  referenceKind: 'normal',
  setupVersion: 1,
  weekdays: const [2, 4, 6],
  confirmedAnswers: const {
    'goal',
    'complaints',
    'weeklyMinutes',
    'desiredDays',
    'availableDays',
    'minutesPerSession',
    'hardTrainingDays',
    'routePreference',
    'walkBreaks',
    'audio',
    'level',
    'experience',
    'continuous',
    'frequency',
    'volume',
    'reference',
    'referenceKind',
  },
  planning: RunningPreferences(
    goal: 'runFaster',
    complaints: 'none',
    desiredDays: 3,
    minutesPerSession: 60,
    hardTrainingDays: [5],
    routePreference: 'time',
    walkBreaks: true,
    audio: true,
  ),
);

/// Real Android SQLite + complete local running setup. Android integration targets
/// build as com.example.trainy.integration, separately from the installed app.
/// Uses an isolated in-memory database as an additional guard.
/// Run via tool/test_android_integration.ps1, which prebuilds/verifies the test
/// package before Flutter captures its identity for uninstall during teardown.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'future forecast and accepted Health evidence lead to a single confirmed update',
    (tester) async {
      final db = await AppDatabase.instance.openIsolated(inMemoryDatabasePath);
      final repo = CardioRepository(database: DatabaseService(database: db));
      final provider = CardioProvider(repository: repo);
      final now = DateTime.now();
      final profile = _runningProfile();
      try {
        await repo.saveProfile(profile);
        final plan = RunningPlanGenerator().generate(
          profile,
          RunningPlanRequest(targetMeters: 5000, startDate: now),
          (key) => key,
        );
        await repo.savePlan(plan, 'Forecast integration');
        final health = CardioHealthService(repo);
        for (final day in [1, 3, 5]) {
          final start =
              now.subtract(Duration(days: day)).millisecondsSinceEpoch;
          await health.accept({
            'provider': 'health_connect',
            'externalId': 'fixture-$day',
            'sourceId': 'integration.fixture',
            'sport': 'running',
            'start': start,
            'end': start + 1800000,
            'distance': 3420,
            'indoor': false,
          }, name: 'Test run');
        }
        for (final row in await repo.history()) {
          await repo.feedback(
            row['id'] as String,
            4,
            false,
            talkComfort: true,
            recovery: 'ready',
            environment: 'flat',
            runType: 'easy',
            continuous: true,
          );
        }
        await provider.load();
        expect(provider.recommendation?.reason, 'easyPaceEvidence');
        expect(provider.recommendation!.fitness.easySourceIds, hasLength(3));
        await tester.pumpWidget(
          ChangeNotifierProvider<CardioProvider>.value(
            value: provider,
            child: MaterialApp(
              locale: const Locale('de'),
              supportedLocales: AppLocalizations.supportedLocales,
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              home: Scaffold(
                body: ListView(
                  children: [
                    const RunningRecommendationCard(),
                    RunningForecastView(occurrences: provider.occurrences),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Deine nächsten Wochen'));
        await tester.pumpAndSettle();
        expect(find.textContaining('intervalSession'), findsWidgets);
        await tester.ensureVisible(find.text('Vorschlag ansehen'));
        await tester.tap(find.text('Vorschlag ansehen'));
        await tester.pumpAndSettle();
        expect((await repo.profile()).planning.adaptationHistory, isEmpty);
        final accept = find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(FilledButton),
        );
        await tester.tap(accept);
        await tester.pumpAndSettle();
        expect((await repo.profile()).planning.adaptationHistory, hasLength(1));
        expect(
          (await repo.occurrences()).map((o) => o.id),
          plan.occurrences.map((o) => o.id),
        );
        expect(provider.recommendation, isNull);
        expect(await db.rawQuery('PRAGMA foreign_key_check'), isEmpty);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        provider.dispose();
        await db.close();
      }
    },
  );
  testWidgets(
    'isolated Android local reset drains polling and retains visual settings',
    (tester) async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('test_visual_accent', 'orange');
      final db = await AppDatabase.instance.database;
      await db.insert('workout_templates', {
        'id': 'reset-fixture',
        'created_at_utc': 1,
        'updated_at_utc': 1,
        'name': 'Disposable reset fixture',
        'description': '',
      });
      final polling = CardioProvider();
      await polling.initialize();
      try {
        await DataLifecycleCoordinator.instance.resetLocalTrainingData();
        expect(
          await (await AppDatabase.instance.database).query(
            'workout_templates',
          ),
          isEmpty,
        );
        expect(prefs.getString('test_visual_accent'), 'orange');
        await DataLifecycleCoordinator.instance.resetLocalTrainingData();
        await AppDatabase.instance.assertIntegrity();
      } finally {
        polling.dispose();
        await AppDatabase.instance.close();
        await prefs.remove('test_visual_accent');
      }
    },
  );
  testWidgets(
    'welcome keeps both running times in the draft until plan activation',
    (tester) async {
      final db = await AppDatabase.instance.openIsolated(inMemoryDatabasePath);
      final database = DatabaseService(database: db);
      final repo = TrainingProgramRepository(database: database);
      final plans = TrainingProgramProvider(repository: repo);
      final cardio = CardioProvider(
        repository: CardioRepository(database: database),
      );
      final workouts = WorkoutProvider(
        repository: WorkoutPlanningRepository(database: database),
      );
      final active = ActiveWorkoutProvider();
      try {
        await plans.load();
        await cardio.load();
        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider.value(value: plans),
              ChangeNotifierProvider.value(value: cardio),
              ChangeNotifierProvider.value(value: workouts),
              ChangeNotifierProvider.value(value: active),
              ChangeNotifierProvider(create: (_) => ProgressProvider()),
              ChangeNotifierProvider(
                create:
                    (_) => TrainingProfileProvider(
                      store: TrainingProfileRepository(database: database),
                    ),
              ),
            ],
            child: MaterialApp(
              theme: AppTheme.light(const Color(0xFF0EC7FF)),
              locale: const Locale('de'),
              supportedLocales: AppLocalizations.supportedLocales,
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              home: const PlanHomeScreen(),
            ),
          ),
        );
        await tester.pumpAndSettle();
        var completions = 0;
        final welcome = Navigator.of(
          tester.element(find.byType(PlanHomeScreen)),
        ).push<bool>(
          MaterialPageRoute(
            builder:
                (_) => WelcomeSetupScreen(
                  completeSetup: () async {
                    completions++;
                  },
                ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('Trainingsplan erstellen'));
        await tester.tap(find.text('Trainingsplan erstellen'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Laufen'));
        await tester.tap(find.text('Weiter'));
        await tester.pumpAndSettle();
        expect(find.byType(CardioProfileScreen), findsOneWidget);
        Future<void> next() async {
          await tester.tap(find.text('Weiter'));
          await tester.pumpAndSettle();
        }

        Future<void> choose(String text) async {
          await Scrollable.ensureVisible(
            tester.element(find.text(text).first),
            alignment: .5,
          );
          await tester.pumpAndSettle();
          await tester.tap(find.text(text).first);
        }

        Future<void> result(String prefix, String value) async {
          final field = find.byKey(ValueKey('$prefix-time'));
          await tester.ensureVisible(field);
          await tester.enterText(field, value);
          await tester.pumpAndSettle();
          final date = find.byKey(ValueKey('$prefix-date'));
          await Scrollable.ensureVisible(tester.element(date), alignment: .5);
          await tester.pumpAndSettle();
          await tester.tap(date);
          await tester.pumpAndSettle();
          await tester.tap(find.text('OK').last);
          await tester.pumpAndSettle();
        }

        await choose('Keine');
        await next();
        await choose('Anfänger');
        await next();
        await tester.enterText(
          find.byKey(const ValueKey('running-continuous')),
          '45',
        );
        await next();
        await choose('2');
        await next(); // weekly volume may be unknown
        await result('running', '35:00');
        await result('running-best', '25:00');
        await next();
        await next(); // review, optional pulse and route details stay closed
        expect(find.byType(CardioProfileScreen), findsNothing);
        expect(find.byType(TrainingPlanSetupScreen), findsOneWidget);
        await tester.tap(find.text('Vorschau'));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byType(TextFormField).first,
          'Offline 5 km',
        );
        expect(completions, 0);
        expect((await cardio.repository.profile()).referenceSeconds, isNull);
        expect(await repo.activeId(), isNull);
        await tester.tap(find.text('Plan aktivieren'));
        await tester.pumpAndSettle();
        expect(await welcome.timeout(const Duration(seconds: 15)), isFalse);
        await tester.pumpAndSettle();
        expect(completions, 1);
        expect(find.byType(WelcomeSetupScreen), findsNothing);
        expect(find.byType(TrainingPlanSetupScreen), findsNothing);
        expect(find.text('Offline 5 km'), findsOneWidget);
        expect(plans.active?.name, 'Offline 5 km');
        final profile = await cardio.repository.profile();
        expect(profile.referenceSeconds, 2100);
        expect(profile.referenceKind, 'easy');
        expect(profile.bestSeconds, 1500);
        expect(profile.setupVersion, 4);
        expect(profile.continuousMinutes, 45);
        expect((await cardio.repository.occurrences()).length, greaterThan(15));
        expect(await db.rawQuery('PRAGMA foreign_key_check'), isEmpty);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        plans.dispose();
        cardio.dispose();
        workouts.dispose();
        active.dispose();
        await db.close();
      }
    },
  );
  testWidgets(
    'strength-only setup activates complete workouts without running prompts',
    (tester) async {
      final db = await AppDatabase.instance.openIsolated(inMemoryDatabasePath);
      final database = DatabaseService(database: db);
      final repo = TrainingProgramRepository(database: database);
      final plans = TrainingProgramProvider(repository: repo);
      final cardio = CardioProvider(
        repository: CardioRepository(database: database),
      );
      final workouts = WorkoutProvider(
        repository: WorkoutPlanningRepository(database: database),
      );
      final active = ActiveWorkoutProvider();
      final profiles = TrainingProfileProvider(
        store: TrainingProfileRepository(database: database),
      );
      try {
        await plans.load();
        await cardio.load();
        await profiles.reload();
        expect(await CatalogRepository.instance.load(), isTrue);
        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider.value(value: plans),
              ChangeNotifierProvider.value(value: cardio),
              ChangeNotifierProvider.value(value: workouts),
              ChangeNotifierProvider.value(value: active),
              ChangeNotifierProvider.value(value: profiles),
              ChangeNotifierProvider(create: (_) => ProgressProvider()),
            ],
            child: MaterialApp(
              theme: AppTheme.dark(const Color(0xFFFF5722)),
              locale: const Locale('de'),
              supportedLocales: AppLocalizations.supportedLocales,
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              home: const PlanHomeScreen(),
            ),
          ),
        );
        await tester.pumpAndSettle();
        Future<void> tap(String label) async {
          final target = find.text(label).first;
          await Scrollable.ensureVisible(
            tester.element(target),
            alignment: 0.5,
          );
          await tester.pumpAndSettle();
          await tester.tap(target);
          await tester.pumpAndSettle();
        }

        await tap('Trainingsplan erstellen');
        await tap('Kraft');
        await tap('Weiter');
        expect(find.byType(StrengthProfileScreen), findsOneWidget);
        await tap('Anfänger');
        await tap('Weiter');
        await tap('Gym');
        await tap('Weiter');
        await tap('Weiter');
        expect((await repo.userProfile()).strengthSetupVersion, isNot(2));
        expect(await repo.activeId(), isNull);
        expect(find.byType(CardioProfileScreen), findsNothing);
        expect(find.text('Dein Kraftplan ist vorbereitet.'), findsNothing);
        await tap('Vorschau');
        expect(find.byType(CardioProfileScreen), findsNothing);
        await tester.enterText(
          find.byType(TextFormField).first,
          'Kraft komplett',
        );
        await tap('Plan aktivieren');
        for (
          var i = 0;
          i < 150 && find.byType(TrainingPlanSetupScreen).evaluate().isNotEmpty;
          i++
        ) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        await tester.pumpAndSettle();
        expect(find.byType(TrainingPlanSetupScreen), findsNothing);
        expect(plans.active?.name, 'Kraft komplett');
        expect((await repo.userProfile()).strengthSetupVersion, 2);
        expect(plans.active!.hasRunning, isFalse);
        expect(workouts.workouts.length, 3);
        for (final slot in plans.active!.currentSlots) {
          expect(slot.workoutId, isNotNull);
          final setups = await WorkoutPlanningRepository(
            database: database,
          ).setupsForWorkout(slot.workoutId!);
          expect(setups.single.exerciseCount, greaterThan(2));
        }
        // Exercise the real editor, then read the launchable workout through
        // a new repository. The title alone was already correct in v7.
        final original = plans.active!;
        final slot = original.currentSlots.first;
        final storage = WorkoutPlanningRepository(database: database);
        final before = (await storage.setupsForWorkout(slot.workoutId!)).single;
        final home = tester.element(find.byType(PlanHomeScreen));
        final edit = openPlanSetup(home, plan: original, section: 'strength');
        for (
          var i = 0;
          i < 100 && find.text('Geprüft · öffnen').evaluate().isEmpty;
          i++
        ) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        await tester.pumpAndSettle();
        await tap('Geprüft · öffnen');
        await tap('Entfernen');
        await tap('Workout bestätigen');
        await tap('Vorschau');
        await tap('Änderungen übernehmen');
        for (
          var i = 0;
          i < 150 && find.byType(TrainingPlanSetupScreen).evaluate().isNotEmpty;
          i++
        ) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        await tester.pumpAndSettle();
        expect(find.byType(TrainingPlanSetupScreen), findsNothing);
        await edit;
        final cold = TrainingProgramRepository(database: database);
        final revised = (await cold.plans()).singleWhere(
          (p) => p.id == original.id,
        );
        final entries = await cold.entries(
          revised,
          original.start,
          original.start.add(const Duration(days: 7)),
        );
        final launch = entries.firstWhere((e) => e.slotId == slot.id);
        final after =
            (await storage.setupsForWorkout(launch.workoutId!)).single;
        expect(after.exerciseCount, before.exerciseCount - 1);
        expect(await cold.draft('plan:${original.id}:strength'), isNull);
        expect(await cold.activeId(), original.id);

        // Add running to the edited plan. Reuse an existing running profile
        // without repeating its questions or regenerating the strength side.
        await cardio.repository.saveProfile(_runningProfile());
        await cardio.load();
        await tester.pumpAndSettle();
        final addition = openPlanSetup(home, plan: revised, section: 'running');
        for (
          var i = 0;
          i < 120 && find.byType(TrainingPlanSetupScreen).evaluate().isEmpty;
          i++
        ) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        await tester.pumpAndSettle();
        expect(find.byType(CardioProfileScreen), findsNothing);
        expect(find.byType(StrengthProfileScreen), findsNothing);
        await tester.scrollUntilVisible(
          find.text('Laufziel'),
          220,
          scrollable: find.byType(Scrollable).first,
        );
        await tap('Laufziel');
        await tap('Weiter laufen');
        await tap('Vorschau');
        await tap('Änderungen übernehmen');
        for (
          var i = 0;
          i < 150 && find.byType(TrainingPlanSetupScreen).evaluate().isNotEmpty;
          i++
        ) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        await tester.pumpAndSettle();
        expect(find.byType(TrainingPlanSetupScreen), findsNothing);
        await addition;
        final mixed = (await cold.plans()).singleWhere(
          (p) => p.id == original.id,
        );
        expect(mixed.runningGoal, 'runFurther');
        expect(mixed.runningDays, [2, 4, 6]);
        expect(
          mixed.currentSlots.map((s) => s.workoutId),
          revised.currentSlots.map((s) => s.workoutId),
        );
        final upcoming = await cold.entries(
          mixed,
          original.start,
          original.start.add(const Duration(days: 14)),
        );
        expect(upcoming.where((e) => e.cardio != null), isNotEmpty);
        final lift = upcoming.firstWhere((e) => e.slotId == slot.id);
        expect(
          (await storage.setupsForWorkout(
            lift.workoutId!,
          )).single.exerciseCount,
          after.exerciseCount,
        );
        expect(await db.rawQuery('PRAGMA foreign_key_check'), isEmpty);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        plans.dispose();
        cardio.dispose();
        workouts.dispose();
        active.dispose();
        profiles.dispose();
        await db.close();
      }
    },
  );

  testWidgets(
    'discard and resume drafts, carry one run and edit without automatic questions',
    (tester) async {
      final db = await AppDatabase.instance.openIsolated(inMemoryDatabasePath);
      final database = DatabaseService(database: db);
      final repo = TrainingProgramRepository(database: database);
      final cardio = CardioProvider(
        repository: CardioRepository(database: database),
      );
      final plans = TrainingProgramProvider(repository: repo);
      final workouts = WorkoutProvider(
        repository: WorkoutPlanningRepository(database: database),
      );
      final active = ActiveWorkoutProvider();
      final profiles = TrainingProfileProvider(
        store: TrainingProfileRepository(database: database),
      );
      final now = DateTime.now();
      final date = DateTime(now.year, now.month, now.day + 9);
      final plan = TrainingProgram(
        name: 'Original',
        start: date,
        runningDays: [date.weekday],
      );
      const runName = 'Mein Testlauf';
      try {
        await repo.save(
          plan,
          manualRunning: true,
          running: RunningPlanProposal(
            id: plan.id,
            request: RunningPlanRequest(startDate: date, targetMeters: 5000),
            baseWeeks: 0,
            warnings: [],
            occurrences: [
              ScheduledCardioWorkout(
                id: 'source',
                planId: plan.id,
                date: date,
                locked: true,
                workout: CardioWorkout(name: runName, steps: [CardioStep()]),
              ),
            ],
          ),
        );
        await plans.load();
        await cardio.load();
        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider.value(value: plans),
              ChangeNotifierProvider.value(value: cardio),
              ChangeNotifierProvider.value(value: workouts),
              ChangeNotifierProvider.value(value: active),
              ChangeNotifierProvider.value(value: profiles),
              ChangeNotifierProvider(create: (_) => ProgressProvider()),
            ],
            child: MaterialApp(
              locale: const Locale('de'),
              supportedLocales: AppLocalizations.supportedLocales,
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              home: const Scaffold(body: Text('Test home')),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final home = tester.element(find.text('Test home'));
        Future<void> tap(String text) async {
          final finder = find.text(text);
          for (var i = 0; i < 60 && finder.evaluate().isEmpty; i++) {
            await tester.pump(const Duration(milliseconds: 100));
          }
          expect(finder, findsWidgets, reason: text);
          await tester.ensureVisible(finder.last);
          await tester.pumpAndSettle();
          await tester.tap(finder.last);
          await tester.pumpAndSettle();
        }

        Future<void> closeDraft(Future<bool> route) async {
          await tester.tap(find.byType(CloseButton));
          await tester.pumpAndSettle();
          expect(await route.timeout(const Duration(seconds: 15)), isFalse);
          expect(await repo.draft('plan:new'), isNotNull);
          expect(await repo.activeId(), plan.id);
        }

        final abandoned = openPlanSetup(home);
        await tap('Laufen');
        await closeDraft(abandoned);
        final first = openPlanSetup(home);
        await tap('Entwurf verwerfen');
        expect(await repo.draft('plan:new'), isNull);
        expect(await repo.activeId(), plan.id);
        await tap('Laufen');
        await tap('Selbst planen');
        await tap(runName);
        await tap('Weiter');
        expect(find.byType(CardioProfileScreen), findsNothing);
        await tester.scrollUntilVisible(
          find.text(runName),
          220,
          scrollable: find.byType(Scrollable).first,
        );
        await closeDraft(first);
        final resumed = openPlanSetup(home);
        await tap('Entwurf fortsetzen');
        await tap('Vorschau');
        expect(find.text('Einzelne Läufe'), findsOneWidget);
        await tester.tap(find.textContaining('Nächste Einheit'));
        await tester.pumpAndSettle();
        expect(find.text('Zur ersten Woche'), findsOneWidget);
        expect(find.textContaining('Nächste Einheit'), findsNothing);
        await tap('Plan aktivieren');
        await resumed.timeout(const Duration(seconds: 15));
        expect(await repo.draft('plan:new'), isNull);
        final saved = plans.active!;
        expect(saved.id, isNot(plan.id));
        expect(saved.strengthSettings['manualRunning'], true);
        final entries = await repo.entries(
          saved,
          date,
          date.add(const Duration(days: 15)),
        );
        expect(entries.single.name, runName);
        expect(entries.single.date, date);
        final edit = openPlanSetup(home, plan: saved, section: 'running');
        await tap('Vorschau');
        expect(find.textContaining('Einzelne Läufe'), findsWidgets);
        await tap('Änderungen übernehmen');
        await edit.timeout(const Duration(seconds: 15));
        expect(
          (await repo.entries(
            plans.active!,
            date,
            date.add(const Duration(days: 15)),
          )).single.id,
          entries.single.id,
        );
        expect(
          (await repo.entries(
            plan,
            date,
            date.add(const Duration(days: 15)),
          )).single.id,
          'source',
        );
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        active.dispose();
        workouts.dispose();
        profiles.dispose();
        cardio.dispose();
        plans.dispose();
        await db.close();
      }
    },
  );
}
