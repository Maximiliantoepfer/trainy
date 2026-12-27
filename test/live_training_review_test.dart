import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:trainy/l10n/generated/app_localizations.dart';
import 'package:trainy/models/cardio.dart';
import 'package:trainy/models/training_program.dart';
import 'package:trainy/models/workout.dart';
import 'package:trainy/providers/active_workout_provider.dart';
import 'package:trainy/providers/cardio_provider.dart';
import 'package:trainy/repositories/activity_repository.dart';
import 'package:trainy/repositories/cardio_repository.dart';
import 'package:trainy/screens/cardio_session_screen.dart';
import 'package:trainy/screens/workout_success_screen.dart';
import 'package:trainy/services/automatic_run_adjustment.dart';
import 'package:trainy/services/generated/cardio_api.g.dart';
import 'package:trainy/services/running_fitness.dart';
import 'package:trainy/widgets/hold_to_finish_button.dart';
import 'support/confirmed_profiles.dart';

class _BlockingWrites extends ActivityRepository {
  final first = Completer<void>();
  final sessions = <String>[];
  final completed = <String>[];
  @override
  Future<void> completeSession(String sessionId, {DateTime? endedAt}) async =>
      completed.add(sessionId);
  @override
  Future<void> putEffort({
    required String effortId,
    required String sessionId,
    required String activityItemId,
    String effortType = 'set',
    int sortOrder = 0,
    required List<ActivityMetricInput> metrics,
  }) async {
    sessions.add(sessionId);
    if (sessions.length == 1) await first.future;
  }

  @override
  Future<void> discardSession(String sessionId) async {}
}

class _Recorder extends CardioHostApi {
  final stateData = {
    'sessionId': 'live',
    'countdown': 2.0,
    'status': 'active',
    'gps': 'gpsReady',
    'steps': [CardioStep(amount: 120).toJson()],
  };
  bool discarded = false;
  @override
  Future<String?> state() async => discarded ? null : jsonEncode(stateData);
  @override
  Future<String> samples(int afterSequence) async => '[]';
  @override
  Future<void> discard() async => discarded = true;
}

class _Runs extends CardioRepository {
  String? cancelled;
  @override
  Future<void> saveRuntime(Map<String, dynamic> runtime) async {}
  @override
  Future<void> cancelStart(String id) async => cancelled = id;
  @override
  Future<AthleteRunningProfile> profile() async =>
      const AthleteRunningProfile();
  @override
  Future<List<CardioWorkout>> workouts() async => [];
  @override
  Future<List<ScheduledCardioWorkout>> occurrences() async => [];
  @override
  Future<List<Map<String, Object?>>> history() async => [];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('automatic increases respect edited run limits and weekly routines', () {
    final date = DateTime(2026, 12, 8);
    final run = CardioWorkout(
      name: 'Easy',
      ruleVersion: 6,
      trainingPhase: 'base',
      templateCode: 'easySession',
      warmup: const [RoutineStep('walk', seconds: 60)],
      cooldown: const [RoutineStep('walk', seconds: 60)],
      steps: [CardioStep(amount: 1200, targetSource: 'estimated')],
    );
    RunningAdaptationProposal? increase(int minutes, double weeklySeconds) {
      final program = TrainingProgram(
        name: 'Running',
        start: date,
        runningDays: [date.weekday],
        strengthSettings: {'runMinutes': minutes, 'dailyLimit': 60},
      );
      final entry = ProgramEntry(
        id: 'next',
        planId: program.id,
        date: date,
        name: run.name,
        kind: 'running',
        cardio: ScheduledCardioWorkout(
          id: 'next',
          planId: program.id,
          date: date,
          workout: run,
        ),
      );
      return AutomaticRunAdjustment.select(
        profile: confirmedRunner(),
        calendar: [entry],
        program: program,
        sessionId: 'live',
        feedback: const RunFeedback(
          effort: 4,
          discomfort: false,
          recovery: 'ready',
        ),
        proposal: RunningAdaptationProposal(
          createdAt: DateTime(2026, 12, 7),
          ruleVersion: 6,
          reason: 'buildLoad',
          originals: {entry.id: jsonEncode(run.toJson())},
          expectedDates: {entry.id: '2026-12-08'},
          fitness: RunningFitnessSnapshot(
            asOf: date,
            sourceIds: const ['live'],
            toleratedSourceIds: const ['live'],
            toleratedRuns: 3,
            weeklySeconds: weeklySeconds,
          ),
          changes: {
            entry.id: CardioWorkout(
              name: run.name,
              steps: [CardioStep(amount: 1260)],
            ),
          },
        ),
      );
    }

    expect(increase(23, 3600)?.changes['next']?.steps.single.amount, 1260);
    expect(increase(22, 3600), isNull);
    expect(increase(23, 1260), isNull);
  });

  test(
    'retrying completion actually writes the failed set before completing',
    () async {
      final repository = _BlockingWrites();
      final provider = ActiveWorkoutProvider(activityRepository: repository);
      addTearDown(provider.dispose);
      provider.start(
        workout: Workout(id: '1', name: 'Gym'),
        exercises: const [],
        activitySessionId: 'current',
        activityItemIds: {'1': 'current-1'},
      );
      provider.addSet('1', {'reps': '10'});
      final first = provider.completePersistedSession();
      repository.first.completeError(StateError('temporary failure'));
      await expectLater(first, throwsStateError);
      expect(repository.completed, isEmpty);
      expect(provider.persistenceError, isNotNull);
      await provider.completePersistedSession();
      expect(repository.sessions, ['current', 'current']);
      expect(repository.completed, ['current']);
      expect(provider.persistenceError, isNull);
    },
  );

  testWidgets(
    'small-screen strength summary only reports success after a durable save',
    (tester) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final first = Completer<void>();
      var attempts = 0;
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('de'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: MediaQuery(
            data: const MediaQueryData(
              disableAnimations: true,
              textScaler: TextScaler.linear(2),
            ),
            child: WorkoutSuccessScreen(
              workoutName: 'Oberkörpertraining',
              durationSeconds: 4560,
              exerciseCount: 5,
              totalSets: 15,
              finalizeLocally: () async {
                if (++attempts == 1) await first.future;
              },
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('Workout abgeschlossen!'), findsNothing);
      first.completeError(StateError('temporary failure'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('workoutSaveError')), findsOneWidget);
      expect(find.text('Workout abgeschlossen!'), findsNothing);
      final retry = find.byIcon(Icons.refresh);
      await tester.ensureVisible(retry);
      await tester.tap(retry);
      await tester.pumpAndSettle();
      expect(find.text('Workout abgeschlossen!'), findsOneWidget);
      expect(find.text('Lokal gespeichert'), findsOneWidget);
      expect(attempts, 2);
      expect(tester.takeException(), isNull);
    },
  );
  for (final failOld in [false, true]) {
    test(
      'late strength write cannot consume the next session (error $failOld)',
      () async {
        final repository = _BlockingWrites();
        final provider = ActiveWorkoutProvider(activityRepository: repository);
        addTearDown(provider.dispose);
        void start(String id) {
          provider.start(
            workout: Workout(id: '1', name: 'Gym'),
            exercises: const [],
            activitySessionId: id,
            activityItemIds: {'1': '$id-1'},
          );
          provider.addSet('1', {'reps': '10'});
        }

        start('discarded');
        provider.clear();
        start('new');
        if (failOld) {
          repository.first.completeError(StateError('stale'));
        } else {
          repository.first.complete();
        }
        await provider.flushPendingWrites();
        expect(repository.sessions, ['discarded', 'new']);
        expect(provider.hasPendingWrites, isFalse);
        expect(provider.persistenceError, isNull);
      },
    );
  }

  testWidgets(
    'a ready GPS countdown offers cancellation, never early completion',
    (tester) async {
      final api = _Recorder();
      final repository = _Runs();
      final provider = CardioProvider(repository: repository, api: api);
      addTearDown(provider.dispose);
      await provider.poll();
      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: provider,
          child: MaterialApp(
            locale: const Locale('de'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: const CardioSessionScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(HoldToFinishButton), findsNothing);
      await tester.tap(find.text('Start abbrechen'));
      await tester.pumpAndSettle();
      expect(repository.cancelled, 'live');
      expect(api.discarded, isTrue);
      expect(provider.runtime, isNull);
    },
  );

  test('a stale cancellation cannot discard an already started run', () async {
    final api = _Recorder();
    final repository = _Runs();
    final provider = CardioProvider(repository: repository, api: api);
    addTearDown(provider.dispose);
    await provider.poll();
    api.stateData['countdown'] = 0;
    expect(await provider.cancelCountdown(), isFalse);
    expect(repository.cancelled, isNull);
    expect(api.discarded, isFalse);
    expect(provider.runtime?['countdown'], 0);
  });
}
