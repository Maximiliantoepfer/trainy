import 'dart:async';
import 'package:trainy/models/strength_equipment.dart';
import 'package:trainy/services/strength_planning.dart';
import 'package:trainy/screens/strength_proposal_screen.dart';
import 'package:trainy/services/catalog_repository.dart';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:trainy/l10n/generated/app_localizations.dart';
import 'package:trainy/models/cardio.dart';
import 'package:trainy/navigation/main_navigation.dart';
import 'package:trainy/models/training_program.dart';
import 'package:trainy/providers/active_workout_provider.dart';
import 'package:trainy/providers/cardio_provider.dart';
import 'package:trainy/providers/cloud_sync_provider.dart';
import 'package:trainy/providers/data_lifecycle_provider.dart';
import 'package:trainy/screens/settings_screen.dart';
import 'package:trainy/services/data_operation.dart';
import 'package:trainy/providers/locale_provider.dart';
import 'package:trainy/providers/progress_provider.dart';
import 'package:trainy/providers/training_program_provider.dart';
import 'package:trainy/providers/workout_provider.dart';
import 'package:trainy/providers/theme_provider.dart';
import 'package:trainy/repositories/cardio_repository.dart';
import 'package:trainy/repositories/training_program_repository.dart';
import 'package:trainy/screens/cardio_profile_screen.dart';
import 'package:trainy/screens/plan_home_screen.dart';
import 'package:trainy/screens/training_plan_setup_screen.dart';
import 'package:trainy/screens/training_plan_screen.dart';
import 'package:trainy/screens/welcome_setup_screen.dart';
import 'package:trainy/widgets/language_preference_picker.dart';
import 'package:trainy/widgets/plan_controls.dart';
import 'package:trainy/providers/training_profile_provider.dart';
import 'package:trainy/repositories/training_profile_repository.dart';
import 'package:trainy/models/training_profile.dart';
import 'package:trainy/themes/app_theme.dart';
import 'package:trainy/widgets/week_activity_card.dart';
import 'package:trainy/widgets/activity_day_badge.dart';
import 'package:trainy/widgets/plan_week_block.dart';
import 'package:trainy/services/cardio_training.dart';

import 'support/confirmed_profiles.dart';
import 'package:trainy/screens/strength_profile_screen.dart';
import 'package:trainy/screens/cardio_editor_screen.dart';
import 'package:trainy/screens/running_workout_picker.dart';
import 'package:trainy/widgets/running_forecast_view.dart';
import 'package:trainy/widgets/running_recommendation_card.dart';
import 'package:trainy/services/running_fitness.dart';

class EmptyEquipment extends TrainingProfileRepository {
  @override
  Future<void> save(TrainingProfileRecord p) async {
    items.removeWhere((e) => e.id == p.id);
    items.add(p);
  }

  final items = <TrainingProfileRecord>[
    TrainingProfileRecord(
      id: 'home',
      name: 'Home Gym',
      equipmentCodes: {'dumbbell'},
      createdAtUtc: DateTime.utc(2026),
      updatedAtUtc: DateTime.utc(2026),
    ),
  ];
  @override
  Future<void> completeSetup({
    required List<TrainingProfileRecord> profiles,
    required String preferredProfileId,
  }) async {
    for (final p in profiles) {
      items.removeWhere((e) => e.id == p.id);
      items.add(p);
    }
  }

  @override
  Future<List<TrainingProfileRecord>> profiles({
    bool includeArchived = false,
  }) async => items;
  @override
  Future<String?> selectedProfileId() async => null;
  @override
  Future<ProfileSetupState> setupState() async => ProfileSetupState.required;
}

class _RetryEquipment extends EmptyEquipment {
  final attempts = <List<String>>[];
  @override
  Future<void> completeSetup({
    required List<TrainingProfileRecord> profiles,
    required String preferredProfileId,
  }) async {
    attempts.add(profiles.map((place) => place.id).toList());
    if (attempts.length == 1) throw StateError('Storage unavailable');
    await super.completeSetup(
      profiles: profiles,
      preferredProfileId: preferredProfileId,
    );
  }
}

class MemoryPrograms extends TrainingProgramRepository {
  UserTrainingProfile user = const UserTrainingProfile();
  @override
  Future<void> saveUserProfile(UserTrainingProfile p) async {
    user = p;
  }

  @override
  Future<AthleteRunningProfile> withRecentLoad(
    AthleteRunningProfile p,
    DateTime now,
  ) async => p;
  @override
  Future<List<ProgramEntry>> weekEntries(
    TrainingProgram? p,
    DateTime from,
    DateTime to,
  ) async => p == null ? [] : entries(p, from, to);
  final drafts = <String, Map<String, dynamic>>{};
  Completer<void>? pendingRead;
  bool failDraftRead = false;
  int loads = 0;
  bool failProfileDrafts = false;
  final saved = <TrainingProgram>[];
  String? selected;
  @override
  Future<void> initialize() async {
    loads++;
  }

  @override
  Future<UserTrainingProfile> userProfile() async => user;
  @override
  Future<List<TrainingProgram>> plans() async => saved;
  @override
  Future<String?> activeId() async => selected;
  @override
  Future<String> revision(String planId) async => 'current';
  @override
  Future<Map<String, dynamic>?> draft(String id) async {
    if (failDraftRead) throw StateError('Storage unavailable');
    if (pendingRead != null) await pendingRead!.future;
    return drafts[id];
  }

  @override
  Future<void> saveDraft(String id, Map<String, dynamic> data) async {
    if (failProfileDrafts && (id == 'strength-profile' || id == 'plan:new')) {
      throw StateError('Storage unavailable');
    }
    drafts[id] = data;
  }

  @override
  Future<void> clearDraft(String id) async {
    drafts.remove(id);
  }

  @override
  Future<List<ProgramEntry>> entries(
    TrainingProgram p,
    DateTime from,
    DateTime to,
  ) async => [
    for (final s in p.currentSlots)
      ProgramEntry(
        id: s.id,
        planId: p.id,
        date: DateTime(from.year, from.month, from.day + s.weekday - 1),
        name: s.label,
        kind: s.kind,
        slotId: s.id,
        workoutId: s.workoutId,
      ),
  ];
}

class MemoryCardio extends CardioRepository {
  @override
  Future<Map<String, CardioWorkout>> targetAdjustment(
    AthleteRunningProfile p,
  ) async => {};

  AthleteRunningProfile value = const AthleteRunningProfile();
  @override
  Future<AthleteRunningProfile> profile() async => value;
  @override
  Future<void> saveProfile(AthleteRunningProfile p) async {
    p.validate();
    value = p;
  }

  @override
  Future<List<CardioWorkout>> workouts() async => [];
  @override
  Future<List<ScheduledCardioWorkout>> occurrences() async => [];
  @override
  Future<List<Map<String, Object?>>> history() async => [];
}

class _PendingCloud extends ChangeNotifier implements CloudSyncProvider {
  final login = Completer<bool>();
  final lookup = Completer<CloudBackup?>();
  int signIns = 0;
  int lookups = 0;

  @override
  bool isSignedIn = false;
  @override
  bool get isBusy => false;
  @override
  bool get pendingLocalDeletion => false;
  @override
  bool get syncEnabled => false;

  @override
  Future<void> signInWithGoogle() async {
    signIns++;
    isSignedIn = await login.future;
    notifyListeners();
  }

  @override
  Future<CloudBackup?> latestBackup() {
    lookups++;
    return lookup.future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    expect(await CatalogRepository.instance.load(), isTrue);
    final config = File('.dart_tool/package_config.json').absolute;
    final packages =
        jsonDecode(await config.readAsString())['packages'] as List;
    final flutter = packages.firstWhere((p) => p['name'] == 'flutter');
    final font = config.uri
        .resolve('${flutter['rootUri']}/')
        .resolve('../../bin/cache/artifacts/material_fonts/roboto-regular.ttf');
    await (FontLoader('Roboto')..addFont(
      File.fromUri(font).readAsBytes().then(ByteData.sublistView),
    )).load();
    await (FontLoader('MaterialIcons')
      ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
  });
  late MemoryPrograms programs;
  late TrainingProgramProvider plans;
  late MemoryCardio cardioRepo;
  late CardioProvider cardio;
  late ThemeProvider appearance;
  late LocaleProvider language;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    programs = MemoryPrograms();
    plans = TrainingProgramProvider(repository: programs);
    await plans.load();
    cardioRepo = MemoryCardio();
    cardio = CardioProvider(repository: cardioRepo);
    await cardio.load();
    appearance = ThemeProvider();
    language = LocaleProvider();
    await language.init();
  });
  tearDown(() {
    plans.dispose();
    cardio.dispose();
    appearance.dispose();
    language.dispose();
  });
  Future<void> mount(
    WidgetTester tester,
    Widget child, {
    bool dark = false,
    double width = 390,
    double scale = 1,
    String locale = 'de',
    TrainingProfilePreferencesStore? profileStore,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = Size(width, 844);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var theme =
        dark
            ? AppTheme.dark(const Color(0xFF0EC7FF))
            : AppTheme.light(const Color(0xFF0EC7FF));
    ButtonStyle? button(ButtonStyle? style) => style?.copyWith(
      textStyle: WidgetStateProperty.resolveWith(
        (states) =>
            style.textStyle?.resolve(states)?.copyWith(fontFamily: 'Roboto'),
      ),
    );
    theme = theme.copyWith(
      textTheme: theme.textTheme.apply(fontFamily: 'Roboto'),
      appBarTheme: theme.appBarTheme.copyWith(
        titleTextStyle: theme.appBarTheme.titleTextStyle?.copyWith(
          fontFamily: 'Roboto',
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: button(theme.filledButtonTheme.style),
      ),
      textButtonTheme: TextButtonThemeData(
        style: button(theme.textButtonTheme.style),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: button(theme.outlinedButtonTheme.style),
      ),
      chipTheme: theme.chipTheme.copyWith(
        labelStyle: theme.chipTheme.labelStyle?.copyWith(fontFamily: 'Roboto'),
      ),
    );
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: plans),
          ChangeNotifierProvider.value(value: cardio),
          ChangeNotifierProvider.value(value: appearance),
          ChangeNotifierProvider.value(value: language),
          ChangeNotifierProvider(create: (_) => WorkoutProvider()),
          ChangeNotifierProvider(create: (_) => ActiveWorkoutProvider()),
          ChangeNotifierProvider(create: (_) => ProgressProvider()),
          ChangeNotifierProvider(
            create:
                (_) => TrainingProfileProvider(
                  store: profileStore ?? EmptyEquipment(),
                ),
          ),
        ],
        child: Consumer<LocaleProvider>(
          builder:
              (context, language, _) => MaterialApp(
                theme: theme,
                locale: language.localeOverride ?? Locale(locale),
                supportedLocales: AppLocalizations.supportedLocales,
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                builder:
                    (context, child) => MediaQuery(
                      data: MediaQuery.of(
                        context,
                      ).copyWith(textScaler: TextScaler.linear(scale)),
                      child: child!,
                    ),
                home: RepaintBoundary(
                  key: const ValueKey('plan-golden'),
                  child: child,
                ),
              ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      final c = tester.element(
        find.byKey(const ValueKey('plan-golden'), skipOffstage: false),
      );
      await Future.wait([
        precacheImage(const AssetImage('assets/icons/sofa.png'), c),
        precacheImage(const AssetImage('assets/icons/hantel.png'), c),
        precacheImage(const AssetImage('assets/icons/muskel.png'), c),
      ]);
    });
    await tester.pumpAndSettle();
  }

  for (final dark in [false, true]) {
    testWidgets('adaptive forecast overview visual $dark', (tester) async {
      final profile = confirmedRunner({
        'weekdays': [2, 4, 6],
      });
      final labels = {
        'easySession': 'Dauerlauf',
        'longRun': 'Long Run',
        'progression': 'Progressionslauf',
        'fartlek': 'Fahrtspiel',
        'intervalSession': 'Kontrollierte Intervalle',
      };
      final result = RunningPlanGenerator().generate(
        profile,
        RunningPlanRequest(
          targetMeters: 5000,
          startDate: DateTime(2030, 1, 7),
          hardTrainingDays: [5],
        ),
        (key) => labels[key] ?? key,
      );
      cardio.profile = profile;
      cardio.occurrences = result.occurrences;
      cardio.recommendation = RunningAdaptationProposal(
        createdAt: DateTime(2030, 1, 7),
        ruleVersion: 5,
        fitness: RunningFitnessSnapshot(asOf: DateTime(2030, 1, 7)),
        reason: 'easyPaceEvidence',
        changes: {
          result.occurrences.first.id: result.occurrences.first.workout,
        },
      );
      await mount(
        tester,
        Scaffold(
          appBar: AppBar(title: const Text('Trainingsplan')),
          body: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              const RunningRecommendationCard(),
              RunningForecastView(occurrences: result.occurrences),
            ],
          ),
        ),
        dark: dark,
      );
      await tester.tap(find.text('Deine nächsten Wochen'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await expectLater(
        find.byKey(const ValueKey('plan-golden')),
        matchesGoldenFile(
          'goldens/running_forecast_${dark ? 'dark' : 'light'}.png',
        ),
      );
    });
  }

  for (final large in [false, true]) {
    testWidgets(
      'calendar controls and shared running preview remain compact, large $large',
      (tester) async {
        final date = DateTime(2030, 1, 7);
        final plan = TrainingProgram(
          id: 'p',
          name: 'Mein Trainingsplan',
          start: date,
          slots: [ProgramSlot(weekday: 1, label: 'Push + Abs')],
          runningDays: [2, 4, 6],
        );
        programs.saved.add(plan);
        programs.selected = plan.id;
        await plans.load();
        await mount(
          tester,
          TrainingPlanScreen(initialDate: date),
          dark: !large,
          width: large ? 320 : 390,
          scale: large ? 1.8 : 1,
          locale: large ? 'en' : 'de',
        );
        expect(find.byType(ActionChip), findsNothing);
        if (!large) {
          await expectLater(
            find.byKey(const ValueKey('plan-golden')),
            matchesGoldenFile('goldens/calendar_v8_dark.png'),
          );
        }
        expect(tester.takeException(), isNull);
        final w = CardioTraining.replacementTemplate(
          'progression',
          const AthleteRunningProfile(
            continuousMinutes: 45,
            referenceSeconds: 2700,
            referenceKind: 'normal',
            level: RunningLevel.beginner,
          ),
          (s) =>
              s == 'progression'
                  ? (large ? 'Progression run' : 'Progressionslauf')
                  : s,
        );
        final o = ScheduledCardioWorkout(
          id: 'o',
          planId: 'p',
          date: date,
          workout: w,
        );
        await mount(
          tester,
          PlannedCardioScreen(
            entry: ProgramEntry(
              id: 'o',
              planId: 'p',
              date: date,
              name: 'Progressionslauf',
              kind: 'running',
              cardio: o,
            ),
            preview: true,
            onSave: (_) async {},
          ),
          dark: !large,
          width: large ? 320 : 390,
          scale: large ? 1.8 : 1,
          locale: large ? 'en' : 'de',
        );
        expect(find.text('Verschieben'), findsNothing);
        expect(find.text('Einheiten tauschen'), findsNothing);
        if (!large) {
          await expectLater(
            find.byKey(const ValueKey('plan-golden')),
            matchesGoldenFile('goldens/run_preview_v8_dark.png'),
          );
        }
        expect(tester.takeException(), isNull);
        await mount(
          tester,
          CardioEditorScreen(
            workout: w,
            units: DistanceSystem.metric,
            lockSport: true,
          ),
          dark: !large,
          width: large ? 320 : 390,
          scale: large ? 1.8 : 1,
          locale: large ? 'en' : 'de',
        );
        expect(find.text(large ? 'Save' : 'Speichern'), findsOneWidget);
        if (!large) {
          await expectLater(
            find.byKey(const ValueKey('plan-golden')),
            matchesGoldenFile('goldens/run_editor_v8_dark.png'),
          );
        }
        expect(tester.takeException(), isNull);
      },
    );
  }
  testWidgets(
    'replacement picker exposes intervals absent from the current plan',
    (tester) async {
      await mount(tester, const RunningWorkoutPicker());
      await tester.scrollUntilVisible(
        find.text('4 × 4 Minuten'),
        250,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('4 × 4 Minuten'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
  for (final dark in [false, true]) {
    testWidgets('completed mixed week and true streak, reduced motion $dark', (
      tester,
    ) async {
      final today = DateTime(2030, 1, 2);
      final monday = DateTime(2029, 12, 31);
      final entries = [
        for (var i = 0; i < 3; i++)
          ProgramEntry(
            id: 's$i',
            planId: 'p',
            date: monday.add(Duration(days: i)),
            name: 'Push + Bauch',
            kind: 'strength',
            completed: i < 2,
          ),
        ProgramEntry(
          id: 'run',
          planId: 'p',
          date: today,
          name: 'Easy',
          kind: 'running',
          completed: true,
        ),
      ];
      DateTime? selected;
      await mount(
        tester,
        Scaffold(
          body: Builder(
            builder:
                (c) => MediaQuery(
                  data: MediaQuery.of(c).copyWith(disableAnimations: true),
                  child: ListView(
                    padding: const EdgeInsets.all(16),
                    children: [
                      WeekActivityCard(
                        date: monday,
                        todayOverride: today,
                        entries: entries,
                        streak: datedPlanStreak(entries, today),
                        onDateChanged: (d) => selected = d,
                      ),
                    ],
                  ),
                ),
          ),
        ),
        dark: dark,
      );
      final badges =
          tester
              .widgetList<ActivityDayBadge>(find.byType(ActivityDayBadge))
              .toList();
      expect(badges[0].selected, false);
      expect(badges[0].state.done, true);
      expect(badges[2].selected, true);
      expect(badges[2].state.kind, 'strength');
      expect(badges[2].state.fraction, .5);
      expect(find.text('2 Trainingstage in Folge'), findsOneWidget);
      await expectLater(
        find.byKey(const ValueKey('plan-golden')),
        matchesGoldenFile('goldens/week_streak_${dark ? 'dark' : 'light'}.png'),
      );
      await tester.tap(find.text('Heute'));
      expect(selected, today);
      expect(tester.takeException(), isNull);
    });

    testWidgets('calendar stacks workouts and compact rest days $dark', (
      tester,
    ) async {
      final monday = DateTime(2030, 1, 7);
      final running = CardioTraining.template(
        'easy5k',
        confirmedRunner(),
        (s) => s,
      );
      final entries = [
        ProgramEntry(
          id: 's',
          planId: 'p',
          date: monday,
          name: 'pushCore',
          kind: 'strength',
          completed: true,
        ),
        ProgramEntry(
          id: 'r',
          planId: 'p',
          date: monday,
          name: 'Lockerer Lauf',
          kind: 'running',
          cardio: ScheduledCardioWorkout(
            id: 'r',
            planId: 'p',
            date: monday,
            workout: running,
          ),
        ),
      ];
      await mount(
        tester,
        Scaffold(
          body: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              for (var week = 0; week < 2; week++)
                Padding(
                  padding: const EdgeInsets.only(bottom: 16),
                  child: PlanWeekBlock(
                    monday: monday.add(Duration(days: week * 7)),
                    planStart: monday,
                    entries: week == 0 ? entries : [],
                    onAdd: (_) {},
                    entryBuilder:
                        (e) => PlanWorkoutTile(
                          entry: e,
                          units: DistanceSystem.metric,
                          onTap: () {},
                          onActions: () {},
                        ),
                  ),
                ),
            ],
          ),
        ),
        dark: dark,
      );
      expect(find.textContaining('9:30'), findsOneWidget);
      expect(find.byIcon(Icons.check_circle), findsOneWidget);
      expect(tester.takeException(), isNull);
      await expectLater(
        find.byKey(const ValueKey('plan-golden')),
        matchesGoldenFile(
          'goldens/plan_calendar_${dark ? 'dark' : 'light'}.png',
        ),
      );
    });
  }
  testWidgets('a two-digit day stays on one line at 200 percent', (
    tester,
  ) async {
    await mount(
      tester,
      Scaffold(
        body: SingleChildScrollView(
          child: PlanWeekBlock(
            monday: DateTime(2026, 12, 21),
            entries: const [],
            entryBuilder: (_) => const SizedBox.shrink(),
          ),
        ),
      ),
      width: 320,
      scale: 2,
    );
    final date = tester.renderObject<RenderParagraph>(find.text('27'));
    final boxes = date.getBoxesForSelection(
      const TextSelection(baseOffset: 0, extentOffset: 2),
    );
    expect(boxes, hasLength(1));
    expect(tester.takeException(), isNull);
  });
  testWidgets(
    'a Sunday plan starts with one rest day and keeps prior activity',
    (tester) async {
      final monday = DateTime(2026, 12, 21);
      await mount(
        tester,
        Scaffold(
          body: PlanWeekBlock(
            monday: monday,
            planStart: DateTime(2026, 12, 27),
            entries: [
              ProgramEntry(
                id: 'free',
                planId: '',
                date: monday,
                name: 'Extra',
                kind: 'strength',
                isFree: true,
              ),
            ],
            entryBuilder: (entry) => Text(entry.name),
          ),
        ),
      );
      expect(find.text('Ruhetag'), findsOneWidget);
      expect(find.text('Extra'), findsOneWidget);
      expect(find.text('27'), findsOneWidget);
      expect(find.text('25'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'strength setup requires each decision; Home Gym is a suggestion and drafts resume',
    (tester) async {
      await mount(tester, const TrainingPlanSetupScreen());
      await tester.tap(find.text('Weiter'));
      await tester.pumpAndSettle();
      expect(find.byType(StrengthProfileScreen), findsNothing);
      await tester.tap(find.text('Kraft'));
      await tester.tap(find.text('Weiter'));
      await tester.pumpAndSettle();
      expect(find.byType(StrengthProfileScreen), findsOneWidget);
      await tester.tap(find.text('Weiter'));
      await tester.pumpAndSettle();
      expect(programs.user.strengthSetupVersion, 0);
      expect(find.text('Bitte wähle eine Antwort.'), findsOneWidget);
      await tester.tap(find.text('Anfänger'));
      await tester.tap(find.text('Weiter'));
      await tester.pumpAndSettle();
      expect(find.text('Home Gym'), findsOneWidget);
      expect(
        find.text('Was möchtest du mit Krafttraining erreichen?'),
        findsNothing,
      );
      expect(programs.user.strengthSetupVersion, 0);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(programs.user.strengthSetupVersion, 0);
      expect(programs.drafts['strength-profile'], isNull);
      expect(
        programs
            .drafts['plan:new']!['profiles']['answers']['strength-profile']['level'],
        'beginner',
      );
      expect(find.byType(StrengthProfileScreen), findsNothing);
      expect(find.byType(PlanDayPicker), findsOneWidget);
      await tester.tap(find.text('Weiter'));
      await tester.pumpAndSettle();
      expect(find.byType(StrengthProfileScreen), findsOneWidget);
      await tester.tap(find.text('Weiter'));
      await tester.pumpAndSettle();
      expect(find.text('Home Gym'), findsOneWidget);
      await tester.tap(find.text('Weiter'));
      await tester.pumpAndSettle();
      expect(
        find.text('Welche Geräte stehen dir zur Verfügung?'),
        findsOneWidget,
      );
      expect(programs.user.strengthSetupVersion, 0);
      await expectLater(
        find.byType(StrengthProfileScreen),
        matchesGoldenFile('goldens/strength_equipment_dark.png'),
      );
      await tester.tap(find.text('Weiter'));
      await tester.pumpAndSettle();
      expect(programs.user.strengthSetupVersion, 0);
      final staged = programs.drafts['plan:new']!['profiles']['values']['user'];
      expect(staged['strengthSetupVersion'], 2);
      expect(staged['strengthProfileId'], 'home');
      expect(find.text('Mein Ziel'), findsOneWidget);
      expect(programs.drafts['strength-profile'], isNull);
      expect(find.byType(CardioProfileScreen), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  test(
    'chosen accent is exact; foregrounds and field outlines meet contrast',
    () {
      for (final color in [
        const Color(0xFF0EC7FF),
        const Color(0xFF5285FA),
        Colors.white,
        Colors.black,
        Colors.yellow,
      ]) {
        for (final theme in [AppTheme.light(color), AppTheme.dark(color)]) {
          final s = theme.colorScheme;
          expect(s.primary, color);
          expect(
            AppTheme.contrast(s.onPrimary, s.primary),
            greaterThanOrEqualTo(4.5),
          );
          expect(
            AppTheme.contrast(s.onSurface, s.surfaceContainerLow),
            greaterThanOrEqualTo(4.5),
          );
          expect(
            AppTheme.contrast(s.onSurfaceVariant, s.surfaceContainerLowest),
            greaterThanOrEqualTo(4.5),
          );
          expect(
            AppTheme.contrast(
              AppTheme.accessibleAccent(s),
              s.surfaceContainerLow,
            ),
            greaterThanOrEqualTo(4.5),
          );
          if (s.brightness == Brightness.light) {
            expect(
              AppTheme.contrast(s.outline, s.surfaceContainerHighest),
              greaterThanOrEqualTo(3),
            );
          }
        }
      }
    },
  );
  for (final dark in [false, true]) {
    testWidgets('plan-first empty home ${dark ? 'dark' : 'light'}', (
      tester,
    ) async {
      await mount(
        tester,
        PlanHomeScreen(todayOverride: DateTime(2030, 1, 9)),
        dark: dark,
      );
      expect(find.text('Trainingsplan erstellen'), findsOneWidget);
      expect(find.text('Ohne Plan trainieren'), findsNothing);
      expect(find.text('Frei trainieren'), findsOneWidget);
      expect(find.text('Ausdauer'), findsNothing);
      expect(find.byType(FloatingActionButton), findsNothing);
      expect(tester.takeException(), isNull);
      await expectLater(
        find.byKey(const ValueKey('plan-golden')),
        matchesGoldenFile('goldens/plan_home_${dark ? 'dark' : 'light'}.png'),
      );
    });
  }
  testWidgets(
    'sport selection precedes frequency and seven available strength days',
    (tester) async {
      programs.user = const UserTrainingProfile(
        strengthLevel: 'beginner',
        strengthProfileId: 'home',
        strengthProfileIds: ['home'],
        strengthSetupVersion: 2,
        strengthGoal: 'generalFitness',
        strengthPreference: 'guided',
        strengthAnswers: {'level', 'goal', 'places', 'equipment', 'preference'},
      );
      await mount(tester, const TrainingPlanSetupScreen());
      expect(find.byType(PlanDayPicker), findsNothing);
      await tester.tap(find.text('Kraft'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<PlanDayPicker>(find.byType(PlanDayPicker)).selected,
        {1, 2, 3, 4, 5, 6, 7},
      );
      await tester.tap(find.text('Weiter'));
      await tester.pumpAndSettle();
      final draft = programs.drafts['plan:new']!['strengthDraft'] as Map;
      expect(
        programs.drafts.keys.where((key) => key.startsWith('strength-plan:')),
        isEmpty,
      );
      expect((draft['slots'] as List).length, 3);
      expect(draft['proposal'], isNotNull);
      expect(find.text('Push + Abs / Pull + Legs'), findsWidgets);
      final pending = find.textContaining('Workout prüfen ·').hitTestable();
      expect(pending, findsOneWidget);
      await tester.tap(pending);
      await tester.pumpAndSettle();
      final opened = tester.widget<StrengthProposalScreen>(
        find.byType(StrengthProposalScreen),
      );
      expect(opened.workout.ready, isFalse);
      await tester.tap(find.byType(BackButton).first);
      await tester.pumpAndSettle();
      expect(pending, findsOneWidget);
      expect(find.text('Vorschau'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
  for (final large in [false, true]) {
    testWidgets(
      'generated workout variants remain readable and editable, large $large',
      (tester) async {
        final now = DateTime(2030);
        final places = [
          for (final id in ['Home Gym', 'Gym'])
            TrainingProfileRecord(
              id: id,
              name: id,
              equipmentCodes: StrengthEquipment.gym,
              createdAtUtc: now,
              updatedAtUtc: now,
            ),
        ];
        const user = UserTrainingProfile(
          strengthProfileId: 'Home Gym',
          strengthProfileIds: ['Home Gym', 'Gym'],
          strengthLevel: 'beginner',
          strengthSetupVersion: 2,
          strengthGoal: 'buildMuscle',
          strengthPreference: 'guided',
          strengthAnswers: {
            'level',
            'goal',
            'places',
            'equipment',
            'preference',
          },
        );
        final proposal = StrengthPlanning.generate(
          planId: 'p',
          user: user,
          places: places,
          slots: [ProgramSlot(weekday: 1, label: 'pushCore')],
          goal: 'buildMuscle',
          minutes: 45,
          label: (_) => 'Push + Abs',
        );
        await mount(
          tester,
          StrengthProposalScreen(
            workout: proposal.workouts.single,
            places: places,
          ),
          dark: !large,
          width: large ? 320 : 390,
          scale: large ? 1.8 : 1,
          locale: large ? 'en' : 'de',
        );
        expect(find.text('Home Gym'), findsOneWidget);
        expect(find.text('Gym'), findsOneWidget);
        await tester.tap(find.text('Gym'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        if (!large) {
          await expectLater(
            find.byKey(const ValueKey('plan-golden')),
            matchesGoldenFile('goldens/strength_proposal_dark.png'),
          );
        }
        await tester.tap(find.textContaining('2 ×').first);
        await tester.pumpAndSettle();
        expect(find.byType(TextFormField), findsNWidgets(4));
        expect(tester.takeException(), isNull);
      },
    );
  }
  Widget cloudScope(_PendingCloud cloud, Widget child) => MultiProvider(
    providers: [
      ChangeNotifierProvider<CloudSyncProvider>(create: (_) => cloud),
      ChangeNotifierProvider(create: (_) => DataLifecycleProvider()),
    ],
    child: child,
  );

  testWidgets('appearance fits small display and large German text', (
    tester,
  ) async {
    await mount(
      tester,
      cloudScope(_PendingCloud(), const SettingsScreen()),
      width: 320,
      scale: 1.8,
    );
    await tester.scrollUntilVisible(
      find.text('Dunkel').hitTestable(),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    final mode = find.byType(SegmentedButton<ThemeMode>);
    expect(
      tester.widget<SegmentedButton<ThemeMode>>(mode).direction,
      Axis.vertical,
    );
    await tester.tap(find.text('Dunkel'));
    await tester.pumpAndSettle();
    expect(appearance.themeMode, ThemeMode.dark);
    expect(tester.takeException(), isNull);
  });

  testWidgets('welcome keeps local training available during cloud lookup', (
    tester,
  ) async {
    final cloud = _PendingCloud();
    await mount(
      tester,
      cloudScope(cloud, const WelcomeSetupScreen()),
      width: 320,
      scale: 1.5,
    );
    final restore = find.text('Sicherung wiederherstellen');
    await tester.ensureVisible(restore);
    await tester.tap(restore);
    await tester.pump();
    expect(find.textContaining('Google-Anmeldung läuft'), findsOneWidget);
    await tester.tap(restore);
    expect(cloud.signIns, 1);
    cloud.login.complete(true);
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('Sicherung wird gesucht'), findsOneWidget);
    expect(
      tester.widget<OutlinedButton>(find.byType(OutlinedButton)).enabled,
      isTrue,
    );
    cloud.lookup.completeError(
      const DataOperationFailure('backup-check', 'unauthorized'),
    );
    await tester.pumpAndSettle();
    expect(
      find.textContaining('Zugriff auf den Cloud-Speicher'),
      findsOneWidget,
    );
    expect(find.textContaining('backup-check/unauthorized'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('leaving welcome for a plan suppresses late sign-in results', (
    tester,
  ) async {
    final cloud = _PendingCloud();
    await mount(tester, cloudScope(cloud, const WelcomeSetupScreen()));
    await tester.tap(find.text('Sicherung wiederherstellen'));
    await tester.pump();
    await tester.tap(find.text('Trainingsplan erstellen'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    cloud.login.complete(true);
    await tester.pumpAndSettle();
    expect(find.byType(TrainingPlanSetupScreen), findsOneWidget);
    expect(cloud.lookups, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'new plan from privacy preserves the current plan and offers the draft',
    (tester) async {
      final p = TrainingProgram(
        name: 'Current',
        start: DateTime(2030, 1, 7),
        slots: ProgramSplits.slots([1, 3, 5], 'fullBody'),
      );
      programs.saved.add(p);
      programs.selected = p.id;
      programs.drafts['plan:new'] = {'step': 1};
      await plans.load();
      await mount(tester, cloudScope(_PendingCloud(), const SettingsScreen()));
      final create = find.text('Nur einen neuen Trainingsplan erstellen');
      await tester.scrollUntilVisible(
        create,
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(create);
      await tester.pumpAndSettle();
      expect(find.text('Entwurf verwerfen'), findsOneWidget);
      expect(plans.active?.id, p.id);
      expect(programs.drafts['plan:new'], isNotNull);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('welcome starts a plan without connecting optional services', (
    tester,
  ) async {
    await mount(tester, const WelcomeSetupScreen());
    expect(find.byType(LanguagePreferencePicker), findsNothing);
    expect(find.text('Frei trainieren'), findsOneWidget);
    await tester.tap(find.text('Trainingsplan erstellen'));
    await tester.pumpAndSettle();
    expect(find.byType(TrainingPlanSetupScreen), findsOneWidget);
    expect(cardioRepo.value.healthEnabled, false);
    expect(tester.takeException(), isNull);
  });
  testWidgets('language can be changed directly from the welcome screen', (
    tester,
  ) async {
    await mount(tester, const WelcomeSetupScreen(), width: 320, scale: 1.8);
    await tester.tap(find.byIcon(Icons.language));
    await tester.pumpAndSettle();
    expect(find.byType(LanguagePreferencePicker), findsOneWidget);
    await tester.tap(find.text('English'));
    await tester.pumpAndSettle();
    expect(find.text('Train freely'), findsOneWidget);
    final reloaded = LocaleProvider();
    await reloaded.init();
    expect(reloaded.preference, AppLanguagePreference.english);
    reloaded.dispose();
    expect(tester.takeException(), isNull);
  });
  testWidgets(
    'old welcome stages do not restart optional setup or remove the plan draft',
    (tester) async {
      programs.drafts['onboarding'] = {'stage': 'look'};
      programs.drafts['plan:new'] = {'step': 1};
      await plans.load();
      await mount(tester, const WelcomeSetupScreen());
      expect(find.byType(SegmentedButton<ThemeMode>), findsNothing);
      expect(find.text('Entwurf verwerfen'), findsOneWidget);
      expect(programs.drafts['plan:new'], isNotNull);
      expect(find.byIcon(Icons.cloud_outlined), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'onboarding failed completion is retryable and never silently finishes',
    (tester) async {
      await mount(
        tester,
        WelcomeSetupScreen(
          completeSetup: () async {
            throw StateError('storage failure');
          },
        ),
      );
      await tester.tap(find.text('Frei trainieren'));
      await tester.pumpAndSettle();
      expect(find.byType(WelcomeSetupScreen), findsOneWidget);
      expect(
        find.text('Nicht gespeichert. Bitte erneut versuchen.'),
        findsWidgets,
      );
      expect(tester.takeException(), isNull);
    },
  );
  for (final dark in [false, true]) {
    testWidgets(
      'shared week shows unassigned split slots ${dark ? 'dark' : 'light'}',
      (tester) async {
        final p = TrainingProgram(
          name: 'Meine Woche',
          start: DateTime(2030, 1, 7),
          strengthGoal: 'getStronger',
          slots: ProgramSplits.slots([1, 3, 5], 'fullBody'),
        );
        programs.saved.add(p);
        programs.selected = p.id;
        await plans.load();
        await mount(
          tester,
          Scaffold(
            appBar: AppBar(title: const Text('Trainy')),
            body: ListView(
              padding: const EdgeInsets.all(20),
              children: [
                PlanWeekView(
                  program: p,
                  date: p.start,
                  todayOverride: DateTime(2030, 1, 9),
                  onDateChanged: (_) {},
                  todayFirst: true,
                ),
                const SizedBox(height: 20),
                const TrainingPlanCard(),
              ],
            ),
          ),
          dark: dark,
        );
        expect(find.text('Workout zuordnen'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await expectLater(
          find.byKey(const ValueKey('plan-golden')),
          matchesGoldenFile('goldens/plan_week_${dark ? 'dark' : 'light'}.png'),
        );
      },
    );
  }
  testWidgets(
    'performance question is readable at large text without a clipped label',
    (tester) async {
      programs.drafts['running-profile'] = {
        'version': 2,
        'fields': {'distance': '5', 'time': '32:30'},
        'stepKey': 'reference',
      };
      await mount(
        tester,
        CardioProfileScreen(provider: cardio, setupRepository: programs),
        width: 390,
        scale: 1.3,
      );
      expect(find.byKey(const ValueKey('running-time')), findsOneWidget);
      expect(tester.takeException(), isNull);
      await expectLater(
        find.byKey(const ValueKey('plan-golden')),
        matchesGoldenFile('goldens/running_profile_light.png'),
      );
    },
  );
  testWidgets(
    'running profile gives field errors, saves one pulse, preserves 5k ability',
    (tester) async {
      await mount(
        tester,
        CardioProfileScreen(provider: cardio, setupRepository: programs),
        width: 320,
        scale: 1.6,
      );
      Future<void> next() async {
        await tester.tap(find.text('Weiter'));
        await tester.pumpAndSettle();
      }

      Future<void> choose(String text) async {
        await tester.scrollUntilVisible(
          find.text(text),
          180,
          scrollable: find.byType(Scrollable).first,
        );
        await Scrollable.ensureVisible(
          tester.element(find.text(text).first),
          alignment: .5,
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text(text).first);
      }

      await next();
      expect(find.text('Bitte wähle eine Antwort.'), findsOneWidget);
      await choose('Keine');
      await next();
      await choose('Anfänger');
      await next();
      expect(find.textContaining('Ohne Gehpausen'), findsOneWidget);
      expect(find.text('Minuten'), findsOneWidget);
      await tester.enterText(
        find.byKey(const ValueKey('running-continuous')),
        '45',
      );
      await next();
      await choose('3');
      await next();
      await tester.enterText(find.byKey(const ValueKey('running-time')), '0');
      await tester.pumpAndSettle();
      await next();
      expect(
        tester
            .state<FormFieldState<String>>(
              find.byKey(const ValueKey('running-time')),
            )
            .errorText,
        contains('Prüfe Strecke'),
      );
      await tester.enterText(
        find.byKey(const ValueKey('running-time')),
        '32:30',
      );
      await tester.pumpAndSettle();
      final date = find.byKey(const ValueKey('running-date'));
      await tester.ensureVisible(date);
      await tester.pumpAndSettle();
      await tester.tap(date);
      await tester.pumpAndSettle();
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      await next();
      await choose('3×');
      await tester.enterText(
        find.byKey(const ValueKey('minutesPerSession')),
        '45',
      );
      await next();
      await choose('Längster jüngster Lauf');
      await tester.pumpAndSettle();
      expect(find.text('Minuten'), findsOneWidget);
      expect(find.text('Weiß ich nicht'), findsOneWidget);
      await tester.tap(find.byType(ExpansionTile).first);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('running-longest')),
        '7,5',
      );
      await next();
      await tester.tap(find.byIcon(Icons.calendar_today_outlined));
      await tester.pumpAndSettle();
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      await next();
      await tester.enterText(find.byKey(const ValueKey('longestEffort')), '4');
      await next();
      await choose('Weitere Angaben (optional)');
      await tester.pumpAndSettle();
      await choose('Ruhepuls');
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('running-restPulse')),
        '60',
      );
      await next();
      await tester.tap(find.text('Profil bestätigen'));
      await tester.pumpAndSettle();
      expect(cardioRepo.value.canRunFiveKm, true);
      expect(cardioRepo.value.referenceSeconds, 1950);
      expect(cardioRepo.value.longestMeters, 7500);
      expect(cardioRepo.value.restingHeartRate, 60);
      expect(cardioRepo.value.maximumHeartRate, isNull);
      expect(programs.drafts.containsKey('running-profile'), isFalse);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'a mixed draft checks actual dates beyond the visible weeks and moves only by consent',
    (tester) async {
      final start = DateTime(2030, 1, 7);
      final day = DateTime(2030, 3, 4);
      final p = TrainingProgram(
        name: 'Mix',
        start: start,
        runningDays: [1],
        availableDays: [1, 3],
        strengthSettings: {'dailyLimit': 60, 'minutes': 45},
        slots: [
          ProgramSlot(
            id: 'one',
            label: 'Oberkörper A',
            weekday: 1,
            workoutId: 's',
          ),
        ],
      );
      final run = ScheduledCardioWorkout(
        id: 'r',
        planId: p.id,
        date: day,
        locked: true,
        workout: CardioWorkout(
          name: 'Run A',
          steps: [CardioStep(amount: 1800)],
        ),
      );
      programs.drafts['plan:new'] = {
        'program': p.toJson(),
        'sports': ['strength', 'running'],
        'available': p.availableDays,
        'section': 'preview',
        'manualRunning': true,
        'manualStrength': true,
        'runningChanged': true,
        'running':
            RunningPlanProposal(
              id: p.id,
              request: RunningPlanRequest(targetMeters: 5000, startDate: start),
              occurrences: [run],
              baseWeeks: 0,
              warnings: [],
            ).toJson(),
      };
      await mount(
        tester,
        const TrainingPlanSetupScreen(),
        width: 320,
        scale: 1.3,
      );
      await tester.tap(find.text('Termine prüfen'));
      await tester.pumpAndSettle();
      expect(find.textContaining('75 / 60 min'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(programs.drafts['plan:new']!['strengthMoves'], isNull);
      await tester.tap(find.text('Termine prüfen'));
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('Oberkörper A →'));
      await tester.pumpAndSettle();
      expect(programs.drafts['plan:new']!['strengthMoves'], {
        'one:2030-03-04': '2030-03-06',
      });
      expect(find.text('Plan aktivieren'), findsOneWidget);
      await tester.tap(find.byType(SnackBarAction));
      await tester.pumpAndSettle();
      expect(find.text('Termine prüfen'), findsOneWidget);
      expect(programs.drafts['plan:new']!['strengthMoves'], isEmpty);
      expect(programs.saved, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('legacy plan draft cannot bypass the strength profile', (
    tester,
  ) async {
    final p = TrainingProgram(
      name: 'My week',
      start: DateTime(2030, 1, 7),
      slots: ProgramSplits.slots([1, 3, 5], 'fullBody'),
    );
    programs.drafts['plan:new'] = {
      'program': p.toJson(),
      'sports': ['strength'],
      'available': [1, 3, 5],
      'step': 2,
      'runningChanged': false,
    };
    await mount(
      tester,
      const TrainingPlanSetupScreen(),
      width: 320,
      scale: 1.5,
      locale: 'en',
    );
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    expect(find.byType(StrengthProfileScreen), findsOneWidget);
    expect(find.text('Activate plan'), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(programs.user.strengthSetupVersion, 0);
    expect(programs.saved, isEmpty);
    expect(programs.drafts['plan:new'], isNotNull);
    expect(tester.takeException(), isNull);
  });
  testWidgets(
    'shared plan week skips duplicate questions and saves no assumed pace',
    (tester) async {
      await mount(
        tester,
        CardioProfileScreen(
          provider: cardio,
          setupRepository: programs,
          planDays: const [2, 4, 6],
          planCount: 2,
          planMinutes: 30,
          dailyLimit: 60,
        ),
      );
      Future<void> next() async {
        await tester.tap(find.text('Weiter'));
        await tester.pumpAndSettle();
      }

      for (final answer in ['Keine', 'Anfänger']) {
        await tester.tap(find.text(answer));
        await next();
      }
      await tester.enterText(
        find.byKey(const ValueKey('running-continuous')),
        '40',
      );
      await next();
      await tester.tap(find.text('2'));
      await next();
      final unknown = find.text('Weiß ich nicht');
      await tester.ensureVisible(unknown);
      await tester.pumpAndSettle();
      await tester.tap(unknown);
      await next();
      expect(find.text('Dein Laufprofil'), findsOneWidget);
      expect(find.text('Empfohlenes Startniveau'), findsOneWidget);
      expect(find.text('Deine Selbsteinschätzung'), findsOneWidget);
      expect(find.byKey(const ValueKey('minutesPerSession')), findsNothing);
      await next();
      final saved = cardioRepo.value;
      expect(saved.setupVersion, 4);
      expect(saved.weekdays, [2, 4, 6]);
      expect(saved.planning.desiredDays, 2);
      expect(saved.planning.minutesPerSession, 30);
      expect(saved.planning.hardTrainingDays, isEmpty);
      expect(saved.confirmedAnswers, isNot(contains('hardTrainingDays')));
      expect(saved.referenceKind, 'none');
      expect(saved.referenceSeconds, isNull);
      expect(saved.restingHeartRate, isNull);
      expect(saved.maximumHeartRate, isNull);
      final plan = RunningPlanGenerator().generate(
        saved,
        RunningPlanRequest(targetMeters: 5000, startDate: DateTime(2030, 1, 7)),
        (s) => s,
      );
      expect(plan.occurrences, hasLength(16));
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'a missing answer opens directly and leaves confirmed data intact',
    (tester) async {
      cardioRepo.value = confirmedRunner({
        'confirmedAnswers':
            confirmedAnswers.difference({'complaints'}).toList(),
      });
      await cardio.load();
      await mount(
        tester,
        CardioProfileScreen(provider: cardio, setupRepository: programs),
      );
      expect(find.text('Keine'), findsOneWidget);
      await tester.tap(find.text('Weiter'));
      await tester.pumpAndSettle();
      expect(find.text('Bitte wähle eine Antwort.'), findsOneWidget);
      await tester.tap(find.text('Keine'));
      await tester.tap(find.text('Weiter'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Profil bestätigen'));
      await tester.pumpAndSettle();
      expect(cardioRepo.value.referenceSeconds, 2700);
      expect(cardioRepo.value.weekdays, [1, 3, 5]);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'metric draft survives an imperial switch without rounding canonical distances',
    (tester) async {
      cardioRepo.value = const AthleteRunningProfile(
        units: DistanceSystem.imperial,
      );
      await cardio.load();
      programs.drafts['running-profile'] = {
        'fields': {
          'distance': '5',
          'time': '32:30',
          'longest': '7,5',
          'continuous': '45',
        },
        'canonicalMeters': {'distance': 5000.0, 'longest': 7500.0},
        'units': 'metric',
        'version': 2,
        'stepKey': 'review',
        'planning': {
          ...confirmedPlanning.toJson(),
          'longestDate': DateTime.now().toIso8601String(),
          'longestEffort': 4,
        },
        'level': 'beginner',
        'months': 2,
        'frequency': 3,
        'volume': null,
        'kind': 'normal',
        'confirmed': confirmedAnswers.toList(),
      };
      await mount(
        tester,
        CardioProfileScreen(provider: cardio, setupRepository: programs),
      );
      await tester.tap(find.text('Profil bestätigen'));
      await tester.pumpAndSettle();
      expect(cardioRepo.value.referenceMeters, 5000);
      expect(cardioRepo.value.longestMeters, 7500);
      expect(cardioRepo.value.referenceSeconds, 1950);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'optional pulse zones remain visible as estimates in the review',
    (tester) async {
      programs.drafts['running-profile'] = {
        'version': 2,
        'stepKey': 'review',
        'planning': confirmedPlanning.toJson(),
        'level': 'beginner',
        'months': 2,
        'frequency': 3,
        'volume': null,
        'kind': 'normal',
        'confirmed': confirmedAnswers.toList(),
        'units': 'metric',
        'fields': {
          'distance': '5',
          'time': '45',
          'continuous': '45',
          'restPulse': '60',
          'maxPulse': '190',
        },
      };
      await mount(
        tester,
        CardioProfileScreen(provider: cardio, setupRepository: programs),
      );
      expect(find.byType(ExpansionTile), findsNothing);
      await tester.scrollUntilVisible(find.text('138–151 bpm'), 200);
      expect(find.text('138–151 bpm'), findsOneWidget);
      expect(find.textContaining('keine Leistungsdiagnostik'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('revisiting wizard preserves strength edits in week preview', (
    tester,
  ) async {
    programs.user = const UserTrainingProfile(
      strengthLevel: 'beginner',
      strengthProfileId: 'home',
      strengthProfileIds: ['home'],
      strengthSetupVersion: 2,
      strengthGoal: 'generalFitness',
      strengthPreference: 'guided',
      strengthAnswers: {'level', 'goal', 'places', 'equipment', 'preference'},
    );
    final store = EmptyEquipment();
    store.items[0] = store.items[0].copyWith(
      equipmentCodes: StrengthEquipment.gym,
    );
    await mount(tester, const TrainingPlanSetupScreen(), profileStore: store);
    Future<void> tap(Finder f) async {
      await tester.ensureVisible(f.first);
      await tester.pumpAndSettle();
      await tester.tap(f.first);
      await tester.pumpAndSettle();
    }

    await tap(find.text('Kraft'));
    await tap(find.text('Weiter'));
    await tap(find.text('Vorschau'));
    expect(find.text('Plan aktivieren'), findsOneWidget);
    for (
      var i = 0;
      i < 5 && find.byType(PlanWorkoutTile).evaluate().isEmpty;
      i++
    ) {
      await tester.drag(find.byType(ListView).first, const Offset(0, -450));
      await tester.pumpAndSettle();
    }
    await tap(find.byType(PlanWorkoutTile));
    expect(find.byType(StrengthProposalScreen), findsOneWidget);
    final workout =
        tester
            .widget<StrengthProposalScreen>(find.byType(StrengthProposalScreen))
            .workout;
    int count() {
      final current = (programs.drafts['plan:new']!['strength']['workouts']
              as List)
          .singleWhere((w) => w['id'] == workout.id);
      return (current['variants'][0]['exercises'] as List).length;
    }

    final before = count();
    await tap(find.text('Entfernen'));
    await tap(find.text('Workout bestätigen'));
    expect(count(), before - 1, reason: 'updated in parent draft');
    await tap(find.byType(BackButton));
    await tap(find.text('Vorschau'));
    expect(count(), before - 1, reason: 'back next discarded the change');
  });
  testWidgets('free training from welcome and home keeps one tab bar', (
    tester,
  ) async {
    bool? choice;
    bool complete = false;
    await mount(
      tester,
      Builder(
        builder:
            (context) => TextButton(
              onPressed: () async {
                choice = await Navigator.push<bool>(
                  context,
                  MaterialPageRoute(
                    builder:
                        (_) => WelcomeSetupScreen(
                          completeSetup: () async {
                            complete = true;
                          },
                        ),
                  ),
                );
              },
              child: const Text('Open'),
            ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Frei trainieren'));
    await tester.pumpAndSettle();
    expect(complete, isTrue);
    expect(choice, isTrue);
    expect(find.text('Open'), findsOneWidget);
    await mount(tester, MainNavigation(startInTraining: choice!));
    int selectedTab() =>
        tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex;
    expect(selectedTab(), 2);
    await tester.tap(find.byType(NavigationDestination).first);
    await tester.pumpAndSettle();
    expect(selectedTab(), 0);
    await tester.tap(find.text('Frei trainieren'));
    await tester.pumpAndSettle();
    expect(selectedTab(), 2);
  });
  for (final dark in [true, false]) {
    testWidgets(
      'navigation stays label-free without a selected background (dark=$dark)',
      (tester) async {
        await mount(tester, const MainNavigation(), dark: dark);
        final nav = tester.widget<NavigationBar>(find.byType(NavigationBar));
        expect(nav.indicatorColor, Colors.transparent);
        expect(
          nav.labelBehavior,
          NavigationDestinationLabelBehavior.alwaysHide,
        );
        expect(nav.destinations.length, 4);
        for (final destination
            in nav.destinations.cast<NavigationDestination>()) {
          expect(destination.label, isNotEmpty);
          expect(destination.selectedIcon, isNotNull);
        }
      },
    );
  }

  testWidgets('closing an untouched new plan creates no draft', (tester) async {
    await mount(tester, const WelcomeSetupScreen());
    await tester.tap(find.text('Trainingsplan erstellen'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(CloseButton));
    await tester.pumpAndSettle();
    expect(programs.drafts['plan:new'], isNull);
    expect(find.text('Trainingsplan erstellen'), findsOneWidget);
  });

  testWidgets(
    'closing the nested profile retains only a plan draft and resumes it',
    (tester) async {
      await mount(tester, const WelcomeSetupScreen());
      await tester.tap(find.text('Trainingsplan erstellen'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Kraft'));
      await tester.tap(find.text('Weiter'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Anfänger'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(CloseButton));
      await tester.pumpAndSettle();
      expect(find.byType(WelcomeSetupScreen), findsOneWidget);
      expect(programs.user.strengthSetupVersion, 0);
      expect(
        programs
            .drafts['plan:new']!['profiles']['answers']['strength-profile']['level'],
        'beginner',
      );
      await tester.tap(find.text('Entwurf fortsetzen'));
      await tester.pumpAndSettle();
      expect(find.byType(StrengthProfileScreen), findsOneWidget);
      await tester.tap(find.text('Weiter'));
      await tester.pumpAndSettle();
      expect(find.text('Home Gym'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('a failed profile draft can be retried or explicitly discarded', (
    tester,
  ) async {
    await mount(tester, const TrainingPlanSetupScreen());
    await tester.tap(find.text('Kraft'));
    await tester.tap(find.text('Weiter'));
    await tester.pumpAndSettle();
    programs.failProfileDrafts = true;
    await tester.tap(find.text('Anfänger'));
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(programs.drafts['strength-profile'], isNull);
    await tester.tap(find.text('Abbrechen'));
    await tester.pumpAndSettle();
    expect(find.byType(StrengthProfileScreen), findsOneWidget);
    programs.failProfileDrafts = false;
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(
      programs
          .drafts['plan:new']!['profiles']['answers']['strength-profile']['level'],
      'beginner',
    );
    await tester.tap(find.text('Weiter'));
    await tester.pumpAndSettle();
    programs.failProfileDrafts = true;
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Verwerfen & fortfahren'));
    await tester.pumpAndSettle();
    expect(find.byType(StrengthProfileScreen), findsNothing);
    expect(
      programs
          .drafts['plan:new']!['profiles']['answers']['strength-profile']['level'],
      'beginner',
    );
  });

  testWidgets('strength profile retries both locations without duplicates', (
    tester,
  ) async {
    final places = _RetryEquipment()..items.clear();
    await mount(tester, const Scaffold(), profileStore: places);
    final result = Navigator.of(
      tester.element(find.byType(Scaffold)),
    ).push<bool>(
      MaterialPageRoute(builder: (_) => const StrengthProfileScreen()),
    );
    await tester.pumpAndSettle();
    Future<void> choose(String label) async {
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }

    await choose('Anfänger');
    await choose('Weiter');
    await choose('Home Gym und Gym');
    await choose('Weiter');
    expect(find.text('Home Gym'), findsOneWidget);
    await choose('Weiter');
    expect(find.text('Gym'), findsOneWidget);
    await choose('Profil bestätigen');
    expect(places.attempts, hasLength(1));
    expect(programs.drafts['strength-profile'], isNotNull);
    expect(programs.user.strengthSetupVersion, 0);
    await choose('Profil bestätigen');
    expect(find.byType(StrengthProfileScreen), findsNothing);
    expect(await result, isTrue);
    expect(places.attempts, hasLength(2));
    expect(places.attempts.last, places.attempts.first);
    expect(places.items, hasLength(2));
    expect(programs.user.strengthPlaces, orderedEquals(places.attempts.first));
    expect(programs.drafts['strength-profile'], isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('revisiting a gym profile keeps one gym choice preselected', (
    tester,
  ) async {
    programs.user = const UserTrainingProfile(
      strengthLevel: 'intermediate',
      strengthProfileId: 'existing',
      strengthProfileIds: ['existing'],
      strengthSetupVersion: 2,
      strengthGoal: 'generalFitness',
    );
    final store = EmptyEquipment();
    store.items.add(
      TrainingProfileRecord(
        id: 'existing',
        name: 'Gym',
        equipmentCodes: StrengthEquipment.gym,
        createdAtUtc: DateTime.utc(2026),
        updatedAtUtc: DateTime.utc(2026),
      ),
    );
    await mount(tester, const StrengthProfileScreen(), profileStore: store);
    await tester.tap(find.text('Weiter'));
    await tester.pumpAndSettle();
    expect(find.text('Home Gym'), findsOneWidget);
    final gym = tester.widget<RadioListTile<String>>(
      find.widgetWithText(RadioListTile<String>, 'Gym'),
    );
    expect(gym.groupValue, gym.value);
    await tester.tap(find.text('Weiter'));
    await tester.pumpAndSettle();
    expect(find.text('Gym'), findsOneWidget);
  });
  for (final stale in [false, true]) {
    testWidgets(
      'empty home requests confirmation only for stale drafts: $stale',
      (tester) async {
        final p = TrainingProgram(
          name: 'My week',
          start: DateTime(2030, 1, 7),
          slots: ProgramSplits.slots([1, 3, 5], 'fullBody'),
        );
        programs.drafts['plan:new'] = {
          'program': p.toJson(),
          'sports': ['strength'],
          'available': [1, 3, 5],
          'step': 0,
          'revision': stale ? 'old' : 'current',
        };
        await plans.load();
        await mount(tester, const PlanHomeScreen());
        expect(find.text('Entwurf verwerfen'), findsOneWidget);
        await tester.tap(find.text('Entwurf fortsetzen'));
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), stale ? findsOneWidget : findsNothing);
        expect(
          find.byType(TrainingPlanSetupScreen),
          stale ? findsNothing : findsOneWidget,
        );
        expect(programs.drafts['plan:new'], isNotNull);
      },
    );
  }

  testWidgets(
    'opening a plan twice during a slow draft read creates one editor',
    (tester) async {
      await mount(tester, const Scaffold(body: TrainingPlanCard()));
      programs.pendingRead = Completer<void>();
      final create = find.text('Trainingsplan erstellen');
      await tester.tap(create);
      await tester.tap(create);
      programs.pendingRead!.complete();
      await tester.pumpAndSettle();
      expect(
        find.byType(TrainingPlanSetupScreen, skipOffstage: false),
        findsOneWidget,
      );
      final reads = programs.loads;
      // A successful save has already validated and refreshed the store.
      Navigator.pop(tester.element(find.byType(TrainingPlanSetupScreen)), true);
      await tester.pumpAndSettle();
      expect(programs.loads, reads);
      expect(create, findsOneWidget);
    },
  );

  testWidgets('failed draft lookup is visible and allows another attempt', (
    tester,
  ) async {
    await mount(tester, const Scaffold(body: TrainingPlanCard()));
    programs.failDraftRead = true;
    await tester.tap(find.text('Trainingsplan erstellen'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byType(SnackBar), findsOneWidget);
    expect(find.byType(TrainingPlanSetupScreen), findsNothing);
    programs.failDraftRead = false;
    await tester.tap(find.text('Trainingsplan erstellen'));
    await tester.pumpAndSettle();
    expect(find.byType(TrainingPlanSetupScreen), findsOneWidget);
  });

  testWidgets(
    'resuming a paused strength plan requires a fresh profile even for assigned templates',
    (tester) async {
      final saved = TrainingProgram(
        name: 'Gespeicherte Kraftwoche',
        status: 'archived',
        start: DateUtils.dateOnly(DateTime.now()),
        slots: [ProgramSlot(weekday: 1, label: 'fullBody', workoutId: 'old')],
      );
      programs.saved.add(saved);
      await plans.load();
      await mount(tester, const TrainingPlanScreen());
      await tester.tap(find.text(saved.name));
      await tester.pumpAndSettle();
      expect(find.byType(StrengthProfileScreen), findsOneWidget);
      expect(programs.selected, isNull);
      expect(programs.saved.single, saved);
    },
  );

  testWidgets('a pushed plan reserves space for the back button at 411dp', (
    tester,
  ) async {
    final plan = TrainingProgram(
      name: 'Trainingsplan',
      start: DateUtils.dateOnly(DateTime.now()),
      slots: [ProgramSlot(weekday: 1, label: 'upper')],
    );
    programs.saved.add(plan);
    programs.selected = plan.id;
    await plans.load();
    await mount(tester, const TrainingPlanScreen(), width: 411);
    expect(find.text('Plan anpassen'), findsOneWidget);
    Navigator.push<void>(
      tester.element(find.byType(TrainingPlanScreen)),
      MaterialPageRoute(builder: (_) => const TrainingPlanScreen()),
    );
    await tester.pumpAndSettle();
    expect(find.byType(BackButton), findsOneWidget);
    expect(find.text('Plan anpassen'), findsNothing);
    expect(find.byTooltip('Plan anpassen'), findsOneWidget);
  });

  testWidgets('a pace update keeps the existing calendar week mounted', (
    tester,
  ) async {
    final date = DateTime(2030, 12, 30);
    final plan = TrainingProgram(
      name: 'Mix',
      start: date,
      runningDays: [1, 3],
      slots: [ProgramSlot(weekday: 1, label: 'upper')],
    );
    programs.saved.add(plan);
    programs.selected = plan.id;
    await plans.load();
    await mount(tester, TrainingPlanScreen(initialDate: date));
    final week = find.byType(PlanWeekView).first;
    final state = tester.state(week);
    final revision = tester.widget<PlanWeekView>(week).revision;
    await cardio.load();
    await tester.pumpAndSettle();
    expect(tester.widget<PlanWeekView>(week).revision, isNot(revision));
    expect(tester.state(week), same(state));
  });

  testWidgets(
    'calendar arrows jump to a future week and back across a year boundary',
    (tester) async {
      final date = DateTime(2030, 12, 30);
      final plan = TrainingProgram(
        name: 'Mix',
        start: date,
        slots: [ProgramSlot(weekday: 1, label: 'upper')],
      );
      programs.saved.add(plan);
      programs.selected = plan.id;
      await plans.load();
      await mount(tester, TrainingPlanScreen(initialDate: date));
      DateTime displayed() =>
          tester.widget<PlanWeekView>(find.byType(PlanWeekView).first).date;
      expect(displayed(), date);
      final nextPosition = tester.getCenter(find.byTooltip('Nächste Woche'));
      await tester.tapAt(nextPosition);
      await tester.pumpAndSettle();
      expect(displayed(), DateTime(2031, 1, 6));
      await tester.tapAt(nextPosition);
      await tester.pumpAndSettle();
      expect(displayed(), DateTime(2031, 1, 13));
      await tester.tap(find.byTooltip('Vorherige Woche'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Vorherige Woche'));
      await tester.pumpAndSettle();
      expect(displayed(), date);
      expect(find.byTooltip('Plan anpassen'), findsOneWidget);
    },
  );

  testWidgets(
    'the expired schedule offers a follow-up before the first calendar week',
    (tester) async {
      final plan = TrainingProgram(
        name: 'Früher',
        start: DateTime(2020),
        endDate: DateTime(2020, 2),
        runningDays: [2],
      );
      programs.saved.add(plan);
      programs.selected = plan.id;
      await plans.load();
      await mount(tester, const TrainingPlanScreen(), width: 320, scale: 1.5);
      expect(find.text('Nächste Wochen planen'), findsOneWidget);
      expect(
        tester
            .widget<IconButton>(
              find.ancestor(
                of: find.byTooltip('Nächste Woche'),
                matching: find.byType(IconButton),
              ),
            )
            .onPressed,
        isNull,
      );
    },
  );

  testWidgets('home opens the calendar tab on the selected date', (
    tester,
  ) async {
    await mount(tester, const MainNavigation());
    final home = tester.widget<PlanHomeScreen>(find.byType(PlanHomeScreen));
    final date = DateTime(2030, 3, 17);
    home.onOpenCalendar!(date);
    await tester.pumpAndSettle();
    expect(
      tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
      1,
    );
    expect(
      tester
          .widget<TrainingPlanScreen>(find.byType(TrainingPlanScreen))
          .initialDate,
      date,
    );
  });
}
