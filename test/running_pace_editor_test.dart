import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:trainy/l10n/generated/app_localizations.dart';
import 'package:trainy/models/cardio.dart';
import 'package:trainy/models/plan_profile_changes.dart';
import 'package:trainy/models/strength_plan.dart';
import 'package:trainy/models/training_program.dart';
import 'package:trainy/providers/cardio_provider.dart';
import 'package:trainy/providers/training_profile_provider.dart';
import 'package:trainy/providers/training_program_provider.dart';
import 'package:trainy/providers/workout_provider.dart';
import 'package:trainy/repositories/cardio_repository.dart';
import 'package:trainy/repositories/training_program_repository.dart';
import 'package:trainy/screens/training_plan_setup_screen.dart';
import 'package:trainy/services/cardio_training.dart';
import 'package:trainy/services/database_service.dart';
import 'package:trainy/services/running_fitness.dart';
import 'package:trainy/widgets/running_pace_card.dart';
import 'package:trainy/widgets/running_reference_fields.dart';

import 'support/confirmed_profiles.dart';

class _NoMoves extends DatabaseService {
  @override
  Future<List<Map<String, Object?>>> rawQuery(
    String sql, [
    List<Object?>? arguments,
  ]) async => [];
}

class _Cardio extends CardioRepository {
  _Cardio(this.value) : super(database: _NoMoves());
  AthleteRunningProfile value;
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
  @override
  Future<RunningFitnessSnapshot> fitness({DateTime? now}) async =>
      RunningFitnessSnapshot(asOf: now ?? DateTime.now());
}

class _Plans extends TrainingProgramRepository {
  TrainingProgram? current;
  String version = 'current';
  int attempts = 0;
  @override
  Future<void> initialize() async {}
  @override
  Future<List<TrainingProgram>> plans() async => [
    if (current != null) current!,
  ];
  @override
  Future<String?> activeId() async => current?.id;
  @override
  Future<void> save(
    TrainingProgram program, {
    PlanProfileChanges? profiles,
    RunningPlanProposal? running,
    StrengthPlanProposal? strength,
    String locale = 'en',
    Map<String, String> strengthMoves = const {},
    Map<String, String> strengthReplacements = const {},
    Set<String> runningEdits = const {},
    Map<String, DateTime> runningOrigins = const {},
    DateTime? effectiveFrom,
    String? expectedRevision,
    List<ProgramEntry> carryOver = const [],
    String? draftId,
    bool manualRunning = false,
    bool activate = true,
  }) async {
    attempts++;
    if (expectedRevision != version) throw StateError('stale_proposal');
    current = program;
  }

  final drafts = <String, Map<String, dynamic>>{};
  @override
  Future<Map<String, dynamic>?> draft(String id) async => drafts[id];
  @override
  Future<void> saveDraft(String id, Map<String, dynamic> data) async =>
      drafts[id] = data;
  @override
  Future<void> clearDraft(String id) async => drafts.remove(id);
  @override
  Future<String> revision(String planId) async => version;
  @override
  Future<List<ProgramEntry>> entries(
    TrainingProgram p,
    DateTime from,
    DateTime to,
  ) async => [];
}

void main() {
  late _Cardio runs;
  late _Plans plans;
  final start = DateTime(2020, 1, 1);
  final old = TrainingProgram(
    id: 'old',
    name: 'Previous plan',
    start: start,
    runningGoal: 'runFurther',
    runningDays: [1, 3, 5],
    targetMeters: 10000,
    targetDate: DateTime(2020, 2, 1),
    targetSeconds: 2400,
  );
  setUp(() {
    runs = _Cardio(
      confirmedRunner({
        'setupVersion': 4,
        'referenceKind': 'none',
        'referenceSeconds': null,
      }),
    );
    plans = _Plans();
  });
  Widget app(Widget body, {String language = 'de'}) => MaterialApp(
    locale: Locale(language),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(body: body),
  );
  Future<void> edit(WidgetTester tester, TrainingProgram? plan) async {
    final provider = CardioProvider(repository: runs);
    await provider.load();
    addTearDown(provider.dispose);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: provider),
          ChangeNotifierProvider(
            create: (_) => TrainingProgramProvider(repository: plans),
          ),
          ChangeNotifierProvider(create: (_) => TrainingProfileProvider()),
          ChangeNotifierProvider(create: (_) => WorkoutProvider()),
        ],
        child: app(
          TrainingPlanSetupScreen(
            existing: plan,
            initialSection: plan == null ? null : 'running',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, String text) async {
    final finder = find.text(text);
    await tester.ensureVisible(finder.first);
    await tester.pumpAndSettle();
    await tester.tap(finder.first);
    await tester.pumpAndSettle();
  }

  final easy = find.byKey(const ValueKey('running-time'));
  final best = find.byKey(const ValueKey('running-best-time'));
  Future<void> date(WidgetTester tester, {bool test = false}) async {
    await tester.pumpAndSettle();
    final finder = find.byKey(
      ValueKey(test ? 'running-best-date' : 'running-date'),
    );
    await Scrollable.ensureVisible(tester.element(finder), alignment: .5);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
    await tap(tester, 'OK');
  }

  test('pasted clock values cannot overflow', () {
    expect(CardioUnits.parseDuration('123456789012345678901234:33'), isNull);
    expect(CardioUnits.parseDuration('30:61'), isNull);
    expect(CardioUnits.parseDuration('30:15'), 1815);
  });
  testWidgets(
    'a missing imperial reference defaults to 5 km even after a different distance',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 640);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      runs.value = confirmedRunner({
        'units': 'imperial',
        'referenceMeters': 10000,
        'referenceSeconds': null,
        'referenceKind': 'none',
      });
      await edit(tester, old.copyWith(clearTargetDate: true));
      expect(find.byKey(const ValueKey('running-distance')), findsNothing);
      await tester.enterText(easy, '30:00');
      await date(tester);
      expect(runs.value.referenceSeconds, isNull);
      expect(runs.value.units, DistanceSystem.imperial);
      expect(find.textContaining('9:39 /mi'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('compare a 10 km test with a 5 km conversational run', (
    tester,
  ) async {
    final form = GlobalKey<FormState>();
    final now = DateTime.now();
    final profile = AthleteRunningProfile.fromJson({
      ...runs.value.toJson(),
      'referenceKind': 'easy',
      'referenceSeconds': 1800,
      'referenceDate': now.toIso8601String(),
      'bestMeters': 10000,
      'bestSeconds': 4200,
      'bestDate': now.toIso8601String(),
    });
    await tester.pumpWidget(
      app(
        Form(
          key: form,
          child: SingleChildScrollView(
            child: RunningReferenceFields(
              profile: profile,
              start: now,
              onChanged: (_) {},
            ),
          ),
        ),
      ),
    );
    expect(form.currentState!.validate(), isFalse);
    await tester.pumpAndSettle();
    expect(find.textContaining('Prüfe die Zeiten'), findsOneWidget);
    await tester.enterText(best, '50:00');
    expect(form.currentState!.validate(), isTrue);
  });

  testWidgets(
    'references are independent, invalid entries block the form and drafts survive',
    (tester) async {
      final form = GlobalKey<FormState>();
      var profile = runs.value;
      Map<String, dynamic>? draft;
      Widget fields() => app(
        Form(
          key: form,
          child: SingleChildScrollView(
            child: RunningReferenceFields(
              profile: profile,
              start: DateTime.now(),
              initialDraft: draft,
              onDraft: (value) => draft = value,
              onChanged: (value) => profile = value,
            ),
          ),
        ),
      );
      await tester.pumpWidget(fields());
      expect(form.currentState!.validate(), isTrue);
      await tester.enterText(easy, '3:22');
      await tester.pumpAndSettle();
      expect(form.currentState!.validate(), isFalse);
      await tester.pumpAndSettle();
      expect(find.textContaining('Prüfe Strecke'), findsOneWidget);
      await tester.enterText(easy, '35:00');
      await date(tester);
      expect(profile.referenceSeconds, 2100);
      expect(profile.referenceKind, 'easy');
      await tester.enterText(best, '25:');
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(fields());
      expect(tester.widget<TextFormField>(best).controller!.text, '25:');
      await tester.enterText(best, '36:00');
      await date(tester, test: true);
      expect(form.currentState!.validate(), isFalse);
      await tester.enterText(best, '25:00');
      expect(form.currentState!.validate(), isTrue);
      expect(profile.bestSeconds, 1500);
      expect(profile.referenceSeconds, 2100);
      await tester.enterText(easy, '');
      expect(profile.referenceSeconds, isNull);
      expect(profile.bestSeconds, 1500);
      await tester.enterText(best, '');
      expect(profile.bestSeconds, isNull);
      expect(form.currentState!.validate(), isTrue);
    },
  );
  testWidgets(
    'a fully elapsed preview cannot silently reactivate the old week',
    (tester) async {
      final oldPlan = old.copyWith(clearTargetDate: true);
      final proposal = RunningPlanProposal(
        id: oldPlan.id,
        request: RunningPlanRequest(startDate: start, targetMeters: 5000),
        baseWeeks: 0,
        warnings: [],
        occurrences: [
          ScheduledCardioWorkout(
            id: 'expired',
            planId: oldPlan.id,
            date: start,
            workout: CardioWorkout(name: 'Expired', steps: [CardioStep()]),
          ),
        ],
      );
      plans.drafts['plan:old:running'] = {
        'program': oldPlan.toJson(),
        'sports': ['running'],
        'available': oldPlan.availableDays,
        'section': 'preview',
        'runningChanged': true,
        'running': proposal.toJson(),
      };
      await edit(tester, oldPlan);
      expect(find.text('Änderungen übernehmen'), findsNothing);
      await tap(tester, 'Vorschau');
      final updated = RunningPlanProposal.fromJson(
        plans.drafts['plan:old:running']!['running'],
        planId: oldPlan.id,
      );
      expect(updated.request.startDate.isAfter(start), isTrue);
      expect(updated.occurrences.first.id, isNot('expired'));
    },
  );
  testWidgets('a concurrent change refreshes the draft without committing it', (
    tester,
  ) async {
    final existing = old.copyWith(clearTargetDate: true);
    plans.current = existing;
    await edit(tester, existing);
    await tester.enterText(best, '25:00');
    await date(tester, test: true);
    await tap(tester, 'Vorschau');
    plans.current = existing.copyWith(name: 'Renamed');
    plans.version = 'after move';
    await tap(tester, 'Änderungen übernehmen');
    expect(find.text('Entwurf abgleichen'), findsOneWidget);
    expect(plans.attempts, 1);
    await tap(tester, 'Entwurf abgleichen');
    expect(find.text('Änderungen übernehmen'), findsNothing);
    expect(tester.widget<TextFormField>(best).controller!.text, '25:00');
    await tap(tester, 'Vorschau');
    final draft = plans.drafts['plan:old:running']!;
    expect(draft['revision'], 'after move');
    expect(draft['section'], 'preview');
    expect(draft['program']['name'], 'Renamed');
    expect(draft['program']['targetSeconds'], 2400);
    expect(draft['profiles']['values']['running']['bestSeconds'], 1500);
    expect(plans.attempts, 1);
    expect(runs.value.bestSeconds, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('an expired block is renewed even without changing a field', (
    tester,
  ) async {
    await edit(tester, old.copyWith(clearTargetDate: true));
    await tester.scrollUntilVisible(
      find.textContaining('Laufblock ist beendet'),
      120,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.textContaining('Laufblock ist beendet'), findsOneWidget);
    await tap(tester, 'Vorschau');
    final draft = plans.drafts['plan:old:running']!;
    expect(draft['section'], 'preview');
    expect(draft['running']['occurrences'], isNotEmpty);
    final proposal = RunningPlanProposal.fromJson(
      draft['running'],
      planId: old.id,
    );
    expect(proposal.occurrences.first.workout.steps.first.maxSpeed, isNull);
    expect(proposal.request.targetSeconds, 2400);
  });
  testWidgets(
    'editing performance keeps the time goal and regenerates after a past target date',
    (tester) async {
      await edit(tester, old);
      await tester.scrollUntilVisible(
        find.textContaining('bisherige Ziel'),
        120,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.textContaining('bisherige Ziel'), findsOneWidget);
      await tester.enterText(best, '25:00');
      await date(tester, test: true);
      expect(
        runs.value.bestSeconds,
        isNull,
      ); // A plan draft never commits the profile.
      expect(find.textContaining('6:15 /km'), findsOneWidget);
      await tap(tester, 'Vorschau');
      final draft = plans.drafts['plan:old:running']!;
      expect(draft['section'], 'preview');
      final proposal = RunningPlanProposal.fromJson(
        draft['running'],
        planId: old.id,
      );
      expect(proposal.request.goal, 'runFurther');
      expect(proposal.request.targetDate, isNull);
      expect(proposal.request.targetSeconds, 2400);
      expect(proposal.occurrences.length, greaterThan(3));
      expect(
        proposal.occurrences.first.workout.steps.first.maxSpeed,
        closeTo(1000 / 375, .0001),
      );
      expect(old.targetDate, isNotNull);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'walk breaks, old tests and accepted easy pace are distinguished',
    (tester) async {
      Future<void> card(Map<String, dynamic> values) => tester.pumpWidget(
        app(
          RunningPaceCard(
            profile: confirmedRunner(values),
            start: start,
            onEdit: () {},
          ),
          language: 'en',
        ),
      );
      await card({'referenceKind': 'runWalk'});
      expect(find.textContaining('without a pace target'), findsOneWidget);
      await card({
        'referenceKind': 'maximal',
        'isMaximal': true,
        'referenceDate': DateTime(2019, 1).toIso8601String(),
      });
      expect(find.textContaining('too old'), findsOneWidget);
      await card({
        'planning': {
          ...confirmedPlanning.toJson(),
          'easySpeed': 2.5,
          'paceUpdatedAt': start.toIso8601String(),
        },
      });
      expect(
        find.textContaining('Easy · from training history · 6:40 /km'),
        findsOneWidget,
      );
    },
  );
}
