import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:trainy/l10n/generated/app_localizations.dart';
import 'package:trainy/models/cardio.dart';
import 'package:trainy/providers/cardio_provider.dart';
import 'package:trainy/repositories/cardio_repository.dart';
import 'package:trainy/screens/cardio_editor_screen.dart';
import 'package:trainy/screens/running_workout_picker.dart';
import 'package:trainy/services/cardio_training.dart';
import 'package:trainy/services/database_schema_v2.dart';
import 'package:trainy/services/database_service.dart';
import 'package:trainy/services/running_workout_edit.dart';

Future<void> mount(
  WidgetTester t,
  Widget page, {
  CardioProvider? provider,
  String locale = 'de',
}) async {
  final cardio = provider ?? CardioProvider();
  addTearDown(cardio.dispose);
  await t.pumpWidget(
    ChangeNotifierProvider<CardioProvider>.value(
      value: cardio,
      child: MaterialApp(
        locale: Locale(locale),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: page,
      ),
    ),
  );
  await t.pumpAndSettle();
}

class _Speaker extends CardioProvider {
  String? text;
  @override
  Future<bool> previewSpeech(String text, String locale) async {
    this.text = text;
    return true;
  }

  @override
  Future<void> stopPreview() async {}
}

CardioStep _interval() => CardioStep(
  name: 'Track',
  intensity: CardioIntensity.interval,
  goal: StepGoal.distance,
  amount: 400,
  repeat: 6,
  recoverySeconds: 90,
  recoveryMovement: 'run',
  primaryTarget: 'effort',
  targetSource: 'effort',
);

Future<void> _mode(WidgetTester t, String label) async {
  final mode = find.byKey(const ValueKey('guidance-mode'));
  await t.ensureVisible(mode);
  await t.tap(mode);
  await t.pumpAndSettle();
  await t.tap(find.text(label).last);
  await t.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'running editor moves steps without drag and guards a pending save',
    (t) async {
      final attempt = Completer<void>();
      final sent = <CardioWorkout>[];
      final original = CardioWorkout(
        name: 'Fahrtspiel',
        steps: [CardioStep(name: 'A'), CardioStep(name: 'B')],
      );
      await mount(
        t,
        CardioEditorScreen(
          workout: original,
          units: DistanceSystem.metric,
          lockSport: true,
          saveLabel: 'Commit',
          onSave: (value) {
            sent.add(value);
            return attempt.future;
          },
        ),
      );
      final menu = find.byType(PopupMenuButton<String>).first;
      await t.ensureVisible(menu);
      await t.tap(menu);
      await t.pumpAndSettle();
      expect(find.text('Nach oben'), findsNothing);
      await t.tap(find.text('Nach unten'));
      await t.pumpAndSettle();
      await t.tap(find.text('Commit'));
      await t.tap(find.text('Commit'));
      await t.pump();
      expect(sent.single.steps.map((s) => s.name), ['B', 'A']);
      expect(original.steps.map((s) => s.name), ['A', 'B']);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.text('B').hitTestable(), findsNothing);
      expect(await t.binding.handlePopRoute(), isTrue);
      attempt.completeError(StateError('offline'));
      await t.pumpAndSettle();
      expect(find.text('Commit'), findsOneWidget);
      expect(find.text('B').hitTestable(), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );

  test(
    'running pace requires an unambiguous clock and uses the selected units',
    () {
      for (final invalid in ['5,30', '5.30', '0:00', '6:70', '5', '5:3', '']) {
        expect(parseRunningSpeed(invalid, DistanceSystem.metric), isNull);
      }
      expect(parseRunningSpeed('5:30', DistanceSystem.metric), 1000 / 330);
      expect(
        parseRunningSpeed('8:15', DistanceSystem.imperial),
        1609.344 / 495,
      );
    },
  );

  test(
    'a saved block survives reload and each insertion remains independent',
    () async {
      sqfliteFfiInit();
      final db = await databaseFactoryFfi.openDatabase(
        inMemoryDatabasePath,
        options: OpenDatabaseOptions(
          version: DatabaseSchemaV2.schemaVersion,
          onConfigure: (db) => db.execute('PRAGMA foreign_keys = ON'),
          onCreate: (db, _) => DatabaseSchemaV2.create(db),
        ),
      );
      addTearDown(db.close);
      final repo = CardioRepository(database: DatabaseService(database: db));
      final block = RunningBlock.save(_interval());
      await repo.saveWorkout(block);
      final provider = CardioProvider(repository: repo);
      addTearDown(provider.dispose);
      await provider.load();
      expect(provider.workouts, isEmpty);
      final fromDisk = provider.runningBlocks.single;
      final run = CardioWorkout(
        name: 'My run',
        steps: [RunningBlock.copy(fromDisk), RunningBlock.copy(fromDisk)],
      )..validate();
      expect(run.steps.first.id, isNot(run.steps.last.id));
      await repo.saveWorkout(run);
      await repo.saveWorkout(
        RunningBlock.save(_interval().copyWith(name: 'New'), id: block.id),
      );
      await provider.load();
      expect(provider.runningBlocks.single.name, 'New');
      expect(provider.workouts.single.steps.first.name, 'Track');
      await repo.deleteWorkout(block.id);
      await provider.load();
      expect(provider.runningBlocks, isEmpty);
      expect(provider.workouts.single.toJson(), run.toJson());
    },
  );

  testWidgets(
    'manual interval pace reaches the real section cue and keeps the final route target',
    (t) async {
      final athlete = _Speaker();
      final original = CardioWorkout(
        name: 'Run',
        routeName: 'Park',
        routeMeters: 8000,
        steps: [
          CardioStep(amount: 352.75),
          _interval(),
          CardioStep(
            amount: 911.75,
            goal: StepGoal.distance,
            routeTotalMeters: 8000,
          ),
        ],
      );
      CardioWorkout? saved;
      await mount(
        t,
        Scaffold(
          body: Builder(
            builder:
                (ctx) => FilledButton(
                  onPressed: () async {
                    saved = await editRunningPace(ctx, original, 1);
                  },
                  child: const Text('Go'),
                ),
          ),
        ),
        provider: athlete,
      );
      await t.tap(find.text('Go'));
      await t.pumpAndSettle();
      await _mode(t, 'Zielpace');
      final field = find.byKey(const ValueKey('pace-fast'));
      await t.enterText(field, '5,30');
      await t.tap(find.text('Pace übernehmen'));
      await t.pumpAndSettle();
      expect(find.textContaining('Gib Minuten'), findsOneWidget);
      expect(saved, isNull);
      await t.enterText(field, '5:30');
      await t.tap(find.text('Hörprobe'));
      await t.pumpAndSettle();
      expect(athlete.text, contains('Intervall 1 von 6'));
      expect(athlete.text, contains('400 Meter'));
      expect(athlete.text, contains('5 Minuten 30 Sekunden pro Kilometer'));
      await t.tap(find.text('Pace übernehmen'));
      await t.pumpAndSettle();
      final step = saved!.steps[1];
      expect(step.primaryTarget, 'pace');
      expect(step.targetSource, 'manual');
      expect(step.minSpeed, 1000 / 330);
      expect(step.maxSpeed, step.minSpeed);
      expect(step.recoveryMovement, 'run');
      expect(step.recoverySeconds, 90);
      expect(saved!.routeName, 'Park');
      expect(saved!.steps.last.toJson(), original.steps.last.toJson());
      expect(original.steps[1].primaryTarget, 'effort');
      expect(
        saved!.expandedSteps().where(
          (s) => s.intensity == CardioIntensity.recovery,
        ),
        hasLength(5),
      );
    },
  );

  testWidgets('range validation, effort and restoring suggestions in English', (
    t,
  ) async {
    final now = DateTime.now();
    final profile = AthleteRunningProfile(
      bestMeters: 5000,
      bestSeconds: 1500,
      bestDate: now,
    );
    final step = _interval();
    final workout = CardioWorkout(name: 'Run', steps: [step]);
    CardioWorkout? saved;
    await mount(
      t,
      Scaffold(
        body: Builder(
          builder:
              (ctx) => FilledButton(
                onPressed: () async {
                  saved = await editRunningPace(
                    ctx,
                    workout,
                    0,
                    profile: profile,
                  );
                },
                child: const Text('Go'),
              ),
        ),
      ),
      locale: 'en',
    );
    await t.tap(find.text('Go'));
    await t.pumpAndSettle();
    await _mode(t, 'Pace range');
    await t.enterText(find.byKey(const ValueKey('pace-fast')), '5:30');
    await t.enterText(find.byKey(const ValueKey('pace-slow')), '5:00');
    await t.tap(find.text('Apply pace'));
    await t.pumpAndSettle();
    expect(find.textContaining('Enter the faster'), findsOneWidget);
    await t.tap(find.text('Use suggestion'));
    await t.pumpAndSettle();
    expect(find.textContaining('Enter the faster'), findsNothing);
    final expected = CardioTraining.refreshTarget(step, profile, force: true);
    expect(find.text('Estimated from test'), findsOneWidget);
    expect(expected.maxSpeed, isNotNull);
    await _mode(t, 'By effort');
    await t.tap(find.text('Apply pace'));
    await t.pumpAndSettle();
    expect(saved!.steps.single.minSpeed, isNull);
    expect(saved!.steps.single.maxSpeed, isNull);
    expect(saved!.steps.single.primaryTarget, 'effort');
    expect(saved!.steps.single.targetSource, 'manual');
  });

  testWidgets(
    'picker searches section names, failed writes keep the editor and route data',
    (t) async {
      final route = CardioWorkout(
        name: 'Park',
        routeName: 'Loop',
        routeMeters: 4444,
        estimatedSeconds: 2012,
        steps: [
          CardioStep(
            name: 'River',
            goal: StepGoal.distance,
            amount: 4444,
            routeTotalMeters: 4444,
          ),
        ],
      );
      final provider = CardioProvider()..workouts = [route];
      CardioWorkout? stored;
      var fail = true;
      await mount(
        t,
        RunningWorkoutPicker(
          replacing: false,
          saveLabel: 'Commit',
          onSave: (w) async {
            if (fail) throw StateError('write failed');
            stored = w;
          },
        ),
        provider: provider,
      );
      await t.enterText(find.byType(TextField), 'river');
      await t.pumpAndSettle();
      await t.tap(find.text('Park'));
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField).first, 'Edited');
      await t.tap(find.text('Commit'));
      await t.pumpAndSettle();
      expect(find.text('Edited'), findsOneWidget);
      expect(stored, isNull);
      fail = false;
      await t.tap(find.text('Commit'));
      await t.pumpAndSettle();
      expect(stored!.name, 'Edited');
      expect(stored!.routeMeters, 4444);
      expect(stored!.steps.single.routeTotalMeters, 4444);
      expect(stored!.estimatedSeconds, 2012);
      expect(route.name, 'Park');
    },
  );
}
