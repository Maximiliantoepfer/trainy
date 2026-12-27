import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:trainy/l10n/generated/app_localizations.dart';
import 'package:trainy/models/exercise.dart';
import 'package:trainy/models/training_program.dart';
import 'package:trainy/models/workout_entry.dart';
import 'package:trainy/providers/active_workout_provider.dart';
import 'package:trainy/providers/cardio_provider.dart';
import 'package:trainy/providers/exercise_provider.dart';
import 'package:trainy/providers/progress_provider.dart';
import 'package:trainy/providers/training_program_provider.dart';
import 'package:trainy/providers/workout_provider.dart';
import 'package:trainy/repositories/cardio_repository.dart';
import 'package:trainy/repositories/training_program_repository.dart';
import 'package:trainy/screens/cardio_history_screen.dart';
import 'package:trainy/screens/plan_home_screen.dart';
import 'package:trainy/screens/progress_screen.dart';
import 'package:trainy/screens/workout_entry_detail_screen.dart';
import 'package:trainy/services/app_database.dart';
import 'package:trainy/widgets/activity_day_badge.dart';
import 'package:trainy/widgets/filtered_exercise_progress_chart.dart';
import 'package:trainy/widgets/pinned_chart_card.dart';
import 'package:trainy/widgets/running_recommendation_card.dart';
import 'package:trainy/widgets/trainings_calendar.dart';
import 'package:trainy/widgets/week_activity_card.dart';

class _Runs extends CardioRepository {
  final reads = <String?>[];
  @override
  Future<List<Map<String, dynamic>>> route(
    String id, {
    String? recordingId,
  }) async {
    reads.add(recordingId);
    return [];
  }
}

class _Recorder extends CardioProvider {
  _Recorder() : super(repository: _Runs());
  void publish(List<Map<String, Object?>> rows) {
    history = rows;
    revision++;
    notifyListeners();
  }

  int historyReads = 0;
  @override
  List<Map<String, Object?>> get history {
    historyReads++;
    return super.history;
  }

  void tick() => notifyListeners();
}

class _Programs extends TrainingProgramRepository {
  List<ProgramEntry> rows = [];
  int confirmed = 0;
  @override
  Future<List<ProgramEntry>> entries(
    TrainingProgram p,
    DateTime from,
    DateTime to,
  ) async => rows;
  @override
  Future<List<ProgramEntry>> weekEntries(
    TrainingProgram? p,
    DateTime from,
    DateTime to,
  ) async => rows;
  @override
  Future<void> confirmPartial(ProgramEntry entry) async {
    confirmed++;
  }
}

class _Store extends TrainingProgramProvider {
  _Store(_Programs programs) : super(repository: programs);
  @override
  Future<void> load() async {
    notifyListeners();
  }
}

const _squat = Exercise(
  id: 1,
  name: 'Squat',
  description: '',
  trackSets: true,
  trackWeight: true,
  trackReps: true,
  trackDuration: false,
  trackDistance: false,
  defaultValues: {},
  lastValues: {},
  units: {},
  icon: null,
);

class _Exercises extends ExerciseProvider {
  @override
  List<Exercise> get exercises => [
    _squat,
    _squat.copyWith(id: 2, name: 'Press'),
  ];
}

class _Progress extends ProgressProvider {
  _Progress(_Recorder recorder, this.entries) : super(cardio: recorder);
  @override
  final List<WorkoutEntry> entries;
  @override
  Future<void> loadData() async {}
}

final _date = DateTime.now();
final _strength = WorkoutEntry(
  id: 1,
  workoutId: 1,
  date: _date,
  sessionId: 42,
  durationSeconds: 1800,
  results: const {
    1: {
      'weight': 37.5,
      'sets': 1,
      'reps': 8,
      'perSet': [
        {'weight': 37.5, 'reps': 8},
      ],
    },
  },
);

Widget _fixture(
  _Recorder recorder,
  _Programs programs, {
  List<WorkoutEntry> entries = const [],
  Widget child = const ProgressScreen(),
  double scale = 1,
}) => MultiProvider(
  providers: [
    ChangeNotifierProvider<CardioProvider>.value(value: recorder),
    ChangeNotifierProvider<ProgressProvider>(
      create: (_) => _Progress(recorder, entries),
    ),
    ChangeNotifierProvider<TrainingProgramProvider>(
      create: (_) => _Store(programs),
    ),
    ChangeNotifierProvider<ExerciseProvider>(create: (_) => _Exercises()),
    ChangeNotifierProvider(create: (_) => WorkoutProvider()),
    ChangeNotifierProvider(create: (_) => ActiveWorkoutProvider()),
  ],
  child: MaterialApp(
    locale: const Locale('de'),
    supportedLocales: AppLocalizations.supportedLocales,
    localizationsDelegates: AppLocalizations.localizationsDelegates,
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

ProgramEntry _session({
  String id = 's',
  bool free = false,
  bool partial = false,
  bool done = false,
  double? progress,
  bool run = false,
}) => ProgramEntry(
  id: id,
  planId: free ? '' : 'plan',
  date: _date,
  name: run ? 'Runde' : 'Ganzkörper',
  kind: run ? 'running' : 'strength',
  sessionId: done || partial ? id : null,
  strengthSessionId: run ? null : 42,
  isFree: free,
  partial: partial,
  completed: done,
  progress: progress,
);
Map<String, Object?> _run({int seconds = 37}) => {
  'id': 's',
  'name_snapshot': 'Runde',
  'started_at_utc': _date.millisecondsSinceEpoch,
  'snapshot_json': '{}',
  'runtime_json': jsonEncode({
    'activeSeconds': seconds,
    'distanceMeters': 110,
    'finishedEarly': true,
  }),
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'Only scheduled sessions affect plan targets and incomplete work has no invented percentage',
    () {
      final free = _session(id: 'free', free: true, done: true);
      final state = ActivityDayState.fromEntries([_session(), free]);
      expect(state.planned, 1);
      expect(state.completed, 0);
      expect(state.fraction, 0);
      expect(state.free, 1);
      expect(ActivityDayState.fromEntries([free]).done, isTrue);
      expect(
        ActivityDayState.fromEntries([
          _session(partial: true, progress: .625),
          free,
        ]).fraction,
        .625,
      );
      expect(
        ActivityDayState.fromEntries([
          _session(partial: true, done: true, progress: .625),
        ]).fraction,
        .625,
      );
      final unknown = ActivityDayState.fromEntries([
        _session(partial: true),
        free,
      ]);
      expect(unknown.unknown, isTrue);
      expect(unknown.measured, isNull);
      expect(
        ActivityDayState.fromEntries([
          _session(partial: true, done: true, progress: .625),
        ]).done,
        isTrue,
      );
    },
  );

  test(
    'Compatible chart metric and range persist, unsupported metrics fall back',
    () {
      const choice = (exerciseId: 1, metric: 'weight', range: '1M');
      final pressed = choiceForExercise(_squat.copyWith(id: 2), choice);
      expect(pressed, (exerciseId: 2, metric: 'weight', range: '1M'));
      expect(choiceForExercise(_squat.copyWith(trackWeight: false), pressed), (
        exerciseId: 1,
        metric: 'reps',
        range: '1M',
      ));
    },
  );

  testWidgets(
    'Open progress immediately reflects save, equal-length watch update and deletion',
    (tester) async {
      final recorder = _Recorder();
      addTearDown(recorder.dispose);
      final programs = _Programs();
      await tester.pumpWidget(_fixture(recorder, programs));
      await tester.pumpAndSettle();
      expect(find.text('Noch keine Einträge'), findsOneWidget);
      final progress =
          tester.element(find.byType(ProgressScreen)).read<ProgressProvider>();
      recorder.publish([_run()]);
      await tester.pumpAndSettle();
      expect(find.text('Runde'), findsOneWidget);
      expect(find.text('Teilweise absolviert'), findsOneWidget);
      expect(progress.cardioDurations.single.$2, 37);
      final revision = progress.revision;
      recorder.tick();
      expect(progress.revision, revision);
      recorder.publish([_run(seconds: 80)]);
      await tester.pumpAndSettle();
      expect(progress.cardioDurations.single.$2, 80);
      expect(find.text('Runde'), findsOneWidget);
      final routes = (recorder.repository as _Runs).reads;
      expect(routes, hasLength(1));
      // The watch supplies the distance, not the plan status.
      recorder.publish([
        {
          ..._run(),
          'snapshot_json': jsonEncode({
            'preferredRecordingId': 'watch',
            'recordings': [
              {
                'id': 'watch',
                'source': 'watch',
                'runtime': {
                  'activeSeconds': 110,
                  'distanceMeters': 1250,
                  'finishedEarly': false,
                },
              },
            ],
          }),
        },
      ]);
      await tester.pumpAndSettle();
      expect(progress.cardioDurations.single.$2, 110);
      expect(routes, ['phone', 'watch']);
      expect(find.text('Teilweise absolviert'), findsOneWidget);
      recorder.publish([
        {
          ..._run(),
          'snapshot_json': jsonEncode({'assignedPartial': true}),
          'runtime_json': jsonEncode({
            'activeSeconds': 300,
            'goalReached': true,
          }),
        },
      ]);
      await tester.pumpAndSettle();
      expect(find.text('Teilweise absolviert'), findsOneWidget);
      recorder.publish([]);
      await tester.pumpAndSettle();
      expect(find.text('Noch keine Einträge'), findsOneWidget);
    },
  );

  testWidgets('Feedback skips expired payloads and ignores GPS ticks', (
    tester,
  ) async {
    final recorder = _Recorder();
    addTearDown(recorder.dispose);
    recorder.publish([
      {
        ..._run(),
        'started_at_utc':
            _date.subtract(const Duration(days: 30)).millisecondsSinceEpoch,
        'snapshot_json': 'unreadable',
      },
    ]);
    await tester.pumpWidget(
      _fixture(
        recorder,
        _Programs(),
        child: const Scaffold(
          body: RunningRecommendationCard(showFeedback: true),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final reads = recorder.historyReads;
    recorder.tick();
    await tester.pumpAndSettle();
    expect(recorder.historyReads, reads);
    recorder.publish([_run()]);
    await tester.pumpAndSettle();
    expect(recorder.historyReads, greaterThan(reads));
  });

  testWidgets(
    'The dedicated run history builds visible rows only without route queries',
    (tester) async {
      final recorder = _Recorder();
      addTearDown(recorder.dispose);
      recorder.publish(
        List.generate(
          2000,
          (i) => {..._run(), 'id': 'r$i', 'name_snapshot': 'Runde $i'},
        ),
      );
      await tester.pumpWidget(
        _fixture(
          recorder,
          _Programs(),
          child: const CardioHistoryScreen(),
          scale: 2,
        ),
      );
      await tester.pumpAndSettle();
      final list = tester.widget<ListView>(find.byType(ListView));
      expect(list.childrenDelegate, isA<SliverChildBuilderDelegate>());
      expect(find.text('Runde 0'), findsOneWidget);
      expect(find.text('Runde 1999'), findsNothing);
      expect((recorder.repository as _Runs).reads, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('a run started on a different day keeps its partial status', (
    tester,
  ) async {
    final recorder = _Recorder()..publish([_run()]);
    addTearDown(recorder.dispose);
    await tester.pumpWidget(_fixture(recorder, _Programs()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Insights'));
    await tester.pumpAndSettle();
    final badge = find.byWidgetPredicate(
      (w) => w is ActivityDayBadge && w.state.partial,
    );
    expect(badge, findsOneWidget);
    final state = tester.widget<ActivityDayBadge>(badge).state;
    expect(state.done, isFalse);
    expect(state.kind, 'running');
    expect(state.planned, 0);
    await tester.ensureVisible(badge);
    await tester.tap(badge);
    await tester.pumpAndSettle();
    expect(find.textContaining('Teilweise absolviert'), findsOneWidget);
    expect(find.text('Als absolviert markieren'), findsNothing);
  });

  testWidgets(
    'Free run without plan is visible in week and month and not counted as scheduled',
    (tester) async {
      final recorder = _Recorder();
      addTearDown(recorder.dispose);
      final programs =
          _Programs()
            ..rows = [
              _session(run: true, partial: true, progress: .6, free: true),
            ];
      await tester.pumpWidget(
        _fixture(recorder, programs, child: const PlanHomeScreen()),
      );
      await tester.pumpAndSettle();
      expect(find.byType(WeekActivityCard), findsNothing);
      recorder.publish([_run()]);
      await tester.pumpAndSettle();
      expect(find.byType(WeekActivityCard), findsOneWidget);
      expect(find.textContaining('Workout zuordnen'), findsNothing);
      expect(programs.rows.single.needsWorkout, isFalse);
      expect(_session().needsWorkout, isTrue);
      expect(
        tester
            .widgetList<ActivityDayBadge>(find.byType(ActivityDayBadge))
            .any((b) => b.state.fraction == .6 && b.state.planned == 0),
        isTrue,
      );
      await tester.pumpWidget(_fixture(recorder, programs));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Insights'));
      await tester.pumpAndSettle();
      final badge =
          find
              .byWidgetPredicate(
                (w) => w is ActivityDayBadge && w.state.fraction == .6,
              )
              .first;
      await tester.ensureVisible(badge);
      await tester.tap(badge);
      await tester.pumpAndSettle();
      expect(find.text('Runde'), findsOneWidget);
      expect(find.text('Als absolviert markieren'), findsNothing);
    },
  );

  testWidgets(
    'Calendar shows a single editable strength row, separate from a scheduled session',
    (tester) async {
      final recorder = _Recorder();
      addTearDown(recorder.dispose);
      final programs =
          _Programs()..rows = [_session(partial: true, progress: .625)];
      await tester.pumpWidget(
        _fixture(recorder, programs, entries: [_strength]),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Insights'));
      await tester.pumpAndSettle();
      expect(find.byType(PinnedChartCard), findsNothing);
      final badge =
          find
              .byWidgetPredicate(
                (w) => w is ActivityDayBadge && w.state.fraction == .625,
              )
              .first;
      await tester.ensureVisible(badge);
      await tester.tap(badge);
      await tester.pumpAndSettle();
      expect(find.text('Ganzkörper'), findsOneWidget);
      await tester.tap(find.text('Ganzkörper'));
      await tester.pumpAndSettle();
      expect(find.byType(WorkoutEntryDetailScreen), findsOneWidget);
      expect(find.text('37,5 kg'), findsOneWidget);
      Navigator.pop(tester.element(find.byType(WorkoutEntryDetailScreen)));
      await tester.pumpAndSettle();
      await tester.tap(badge);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Als absolviert markieren'));
      await tester.pumpAndSettle();
      expect(programs.confirmed, 1);
    },
  );

  testWidgets('History, calendar and chart fit narrow 200% text', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final recorder = _Recorder();
    addTearDown(recorder.dispose);
    await tester.pumpWidget(
      _fixture(recorder, _Programs(), entries: [_strength], scale: 2),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Insights'));
    await tester.pumpAndSettle();
    expect(find.byType(TrainingsCalendar), findsOneWidget);
    await tester.drag(find.byType(ReorderableListView), const Offset(0, -620));
    await tester.pumpAndSettle();
    expect(find.byType(FilteredExerciseProgressChart), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  group('Isolated progress storage', () {
    setUpAll(() {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
    });

    test('Pausing a plan restores the personal goal and days', () async {
      final dir = await Directory.systemTemp.createTemp('trainy-pause-');
      await databaseFactory.setDatabasesPath(dir.path);
      final plans = _Store(_Programs()..rows = [_session()])
        ..active = TrainingProgram(id: 'p', name: 'Test', start: _date);
      final progress = ProgressProvider(programs: plans);
      try {
        await progress.setTrainingDays({1, 3, 5});
        await progress.refreshEntries();
        expect(progress.weeklyGoal, 1);
        expect(progress.trainingDays, {_date.weekday});
        plans.active = null;
        await plans.load();
        expect(progress.weeklyGoal, 3);
        expect(progress.effectiveTrainingDays, {1, 3, 5});
      } finally {
        progress.dispose();
        plans.dispose();
        await AppDatabase.instance.close();
        await dir.delete(recursive: true);
      }
    });

    test(
      'Delete releases only the exact activity, title survives hidden template and pinned chart IDs stay unique',
      () async {
        final dir = await Directory.systemTemp.createTemp('trainy-progress-');
        await databaseFactory.setDatabasesPath(dir.path);
        final progress = ProgressProvider();
        try {
          final db = await AppDatabase.instance.database;
          await db.insert('workout_templates', {
            'id': 'hidden-template',
            'legacy_local_id': 1,
            'name': 'Template',
            'is_archived': 1,
            'created_at_utc': 1,
            'updated_at_utc': 1,
          });
          await db.insert('exercises', {
            'id': 1,
            'name': 'Squat',
            'trackedFields': '{}',
            'lastValues': '{}',
            'defaultValues': '{}',
            'units': '{}',
          });
          for (final stamp in [3, 4]) {
            await db.insert('activity_sessions', {
              'id': 'activity-$stamp',
              'workout_id': 'hidden-template',
              'source_local_id': '1',
              'name_snapshot': 'Copy $stamp',
              'started_at_utc': stamp,
              'created_at_utc': stamp,
              'timezone_offset_minutes': 0,
              'activity_type': 'strength',
              'status': 'completed',
              'selection_snapshot': jsonEncode({
                'partial': true,
                'entryTimestamp': stamp,
              }),
            });
          }
          await progress.saveWorkoutEntries(
            workoutId: 1,
            entryTimestamp: 3,
            durationSeconds: 60,
            setsByExercise: {
              1: [
                {'weight': '37.5', 'reps': '8'},
              ],
            },
          );
          expect(progress.entries.single.partial, isTrue);
          expect(progress.entries.single.nameSnapshot, 'Copy 3');
          await Future.wait([
            progress.pinChart(1, 'weight'),
            progress.pinChart(1, 'weight'),
          ]);
          expect(
            progress.effectiveInsightsOrder.where(
              (k) => k.startsWith('pinned:'),
            ),
            hasLength(1),
          );
          await progress.deleteEntry(progress.entries.single);
          expect(progress.entries, isEmpty);
          final active = await db.query(
            'activity_sessions',
            where: "status='completed'",
          );
          expect(active.single['id'], 'activity-4');
          expect(await db.rawQuery('PRAGMA foreign_key_check'), isEmpty);
        } finally {
          progress.dispose();
          await AppDatabase.instance.close();
          await dir.delete(recursive: true);
        }
      },
    );
  });
}
