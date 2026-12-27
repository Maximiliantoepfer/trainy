import 'package:flutter/material.dart';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:trainy/l10n/generated/app_localizations.dart';
import 'package:trainy/models/cardio.dart';
import 'package:trainy/providers/cardio_provider.dart';
import 'package:trainy/repositories/cardio_repository.dart';
import 'package:trainy/services/cardio_training.dart';
import 'package:trainy/widgets/hold_to_finish_button.dart';
import 'package:trainy/screens/cardio_screen.dart';
import 'package:trainy/screens/cardio_editor_screen.dart';
import 'package:trainy/screens/cardio_session_screen.dart';
import 'package:trainy/screens/user_training_profile_screen.dart';
import 'package:trainy/themes/app_theme.dart';

Future<void> mount(
  WidgetTester tester,
  Widget child, {
  String locale = 'de',
  double scale = 1,
  Size size = const Size(390, 844),
  CardioProvider? provider,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final p = provider ?? (CardioProvider()..loaded = true);
  addTearDown(p.dispose);
  await tester.pumpWidget(
    ChangeNotifierProvider.value(
      value: p,
      child: MaterialApp(
        locale: Locale(locale),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        theme:
            (() {
              final theme = AppTheme.light(Colors.cyan);
              TextStyle? font(TextStyle? style) =>
                  style?.copyWith(fontFamily: 'Roboto');
              ButtonStyle? button(ButtonStyle? style) => style?.copyWith(
                textStyle: WidgetStateProperty.resolveWith(
                  (states) => font(style.textStyle?.resolve(states)),
                ),
              );
              return theme.copyWith(
                textTheme: theme.textTheme.apply(fontFamily: 'Roboto'),
                appBarTheme: theme.appBarTheme.copyWith(
                  titleTextStyle: font(theme.appBarTheme.titleTextStyle),
                ),
                tabBarTheme: theme.tabBarTheme.copyWith(
                  labelStyle: const TextStyle(fontFamily: 'Roboto'),
                  unselectedLabelStyle: const TextStyle(fontFamily: 'Roboto'),
                ),
                chipTheme: theme.chipTheme.copyWith(
                  labelStyle: font(theme.chipTheme.labelStyle),
                ),
                filledButtonTheme: FilledButtonThemeData(
                  style: button(theme.filledButtonTheme.style),
                ),
                outlinedButtonTheme: OutlinedButtonThemeData(
                  style: button(theme.outlinedButtonTheme.style),
                ),
                textButtonTheme: TextButtonThemeData(
                  style: button(theme.textButtonTheme.style),
                ),
              );
            })(),
        builder:
            (ctx, child) => MediaQuery(
              data: MediaQuery.of(
                ctx,
              ).copyWith(textScaler: TextScaler.linear(scale)),
              child: child!,
            ),
        home: RepaintBoundary(
          key: const ValueKey('cardio-golden'),
          child: child,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

class _Recordings extends CardioRepository {
  final answers = <(String, int?, bool?, String?)>[];
  @override
  Future<List<Map<String, dynamic>>> route(
    String id, {
    String? recordingId,
  }) async => [];
  @override
  Future<void> feedback(
    String id,
    int? effort,
    bool? discomfort, {
    bool? talkComfort,
    String? recovery,
    String environment = 'unknown',
    String? runType,
    bool? continuous,
  }) async {
    answers.add((id, effort, discomfort, recovery));
  }
}

class _SessionProvider extends CardioProvider {
  _SessionProvider() : super(repository: _Recordings()) {
    loaded = true;
  }
  bool failed = false;
  bool? wait, sound;
  int attempts = 0, samples = 0, previewsStopped = 0;
  String permission = 'ready';
  @override
  bool get saveFailed => failed;
  @override
  Future<void> finish() async {
    attempts++;
  }

  @override
  Future<void> load() async {}
  @override
  Future<String> prepare(CardioWorkout workout, String locale) async =>
      permission;
  @override
  Future<void> resume() async {
    if (permission != 'ready') throw PlatformException(code: permission);
    runtime!['status'] = 'active';
  }

  @override
  Future<bool> previewSpeech(String text, String locale) async {
    samples++;
    return true;
  }

  @override
  Future<void> stopPreview() async {
    previewsStopped++;
  }

  @override
  Future<void> start(
    CardioWorkout workout,
    CardioTranslate t,
    String locale, {
    String? occurrenceId,
    bool waitForGps = false,
    bool? audioEnabled,
  }) async {
    wait = waitForGps;
    sound = audioEnabled;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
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
  testWidgets(
    'local library renders templates without requesting permissions or a network',
    (tester) async {
      await mount(tester, const CardioScreen());
      expect(find.text('Ausdauer'), findsOneWidget);
      expect(find.byType(Tab), findsNWidgets(3));
      expect(find.text('k_templates'), findsNothing);
      expect(tester.takeException(), isNull);
      await expectLater(
        find.byKey(const ValueKey('cardio-golden')),
        matchesGoldenFile('goldens/cardio_library.png'),
      );
    },
  );
  testWidgets(
    'step editing fits large English text and supports imperial units',
    (tester) async {
      await mount(
        tester,
        CardioStepScreen(
          step: CardioStep(
            goal: StepGoal.distance,
            amount: 1609.344,
            minSpeed: 1609.344 / 480,
            maxSpeed: 1609.344 / 420,
          ),
          units: DistanceSystem.imperial,
          sport: CardioSport.running,
        ),
        locale: 'en',
        scale: 1.8,
      );
      expect(find.text('mi'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.drag(find.byType(ListView), const Offset(0, -1600));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'revoked precise access leaves the recovered run paused and retryable',
    (tester) async {
      final provider =
          _SessionProvider()
            ..permission = 'approximate'
            ..runtime = {
              'sessionId': 'recovered',
              'status': 'paused',
              'sport': 'running',
              'recovered': true,
              'gps': 'gpsWaiting',
              'activeSeconds': 42.0,
              'steps': [CardioStep(amount: 300).toJson()],
            };
      await mount(
        tester,
        const CardioSessionScreen(),
        provider: provider,
        scale: 1.6,
      );
      await tester.tap(find.text('Fortsetzen'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Genauer Standort'), findsOneWidget);
      expect(find.text('Einstellungen öffnen'), findsOneWidget);
      expect(provider.runtime!['status'], 'paused');
      expect(provider.runtime!['activeSeconds'], 42.0);
      await tester.tap(find.text('Abbrechen'));
      await tester.pumpAndSettle();
      provider.permission = 'ready';
      await tester.tap(find.text('Fortsetzen'));
      await tester.pumpAndSettle();
      expect(provider.runtime!['status'], 'active');
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'waiting for the first fix does not imply a run already started',
    (tester) async {
      final provider =
          _SessionProvider()
            ..runtime = {
              'sessionId': 'waiting',
              'status': 'active',
              'sport': 'running',
              'waitForGps': true,
              'countdown': 3,
              'gps': 'gpsLost',
              'steps': [CardioStep(amount: 300).toJson()],
            };
      await mount(
        tester,
        const CardioSessionScreen(),
        provider: provider,
        scale: 1.8,
      );
      expect(find.text('GPS wird gesucht'), findsOneWidget);
      expect(find.textContaining('Der Countdown beginnt'), findsOneWidget);
      expect(find.textContaining('unterbrochen'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('active session exposes safe finish and large offline metrics', (
    tester,
  ) async {
    final p = CardioProvider()..loaded = true;
    p.runtime = {
      'sessionId': 'test',
      'status': 'active',
      'name': 'Easy run',
      'sport': 'running',
      'indoor': false,
      'gps': 'gpsReady',
      'index': 0,
      'steps': [
        {
          ...CardioStep(
            id: 'one',
            amount: 300,
            minSpeed: 2,
            maxSpeed: 2.5,
          ).toJson(),
          'displayName': 'Easy run',
        },
      ],
      'stepSeconds': 60.0,
      'stepMeters': 120.0,
      'activeSeconds': 60.0,
      'distanceMeters': 120.0,
      'speed': 2.0,
    };
    await mount(tester, const CardioSessionScreen(), locale: 'en', provider: p);
    expect(find.textContaining('4:00'), findsOneWidget);
    expect(find.text('8:20 /km'), findsWidgets);
    await expectLater(
      find.byKey(const ValueKey('cardio-golden')),
      matchesGoldenFile('goldens/cardio_live.png'),
    );
    expect(tester.takeException(), isNull);
  });
  testWidgets(
    'missing clips render local instructions and do not auto-start routine',
    (tester) async {
      await mount(
        tester,
        const CardioRoutinePlayer(
          steps: [RoutineStep('ankleRocks')],
          cooling: false,
        ),
      );
      expect(find.text('0:30'), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
      expect(find.text('0:30'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
  test('route cue describes the full target before the handover', () {
    final workout = CardioWorkout(
      name: 'Test',
      steps: [
        CardioStep(name: 'Warm', amount: 120),
        CardioStep(
          name: 'Locker',
          goal: StepGoal.distance,
          amount: 2000,
          routeTotalMeters: 4000,
        ),
      ],
    );
    final steps = CardioTraining.recordingSteps(
      workout,
      DistanceSystem.metric,
      (s) => s,
      'de-DE',
    );
    expect(steps.last['startCue'], contains('bis 4 km'));
    expect(steps.last['startCue'], isNot(contains('2 km')));
    expect(steps.first['nearCue'], isNot(contains('2 km')));
  });
  testWidgets(
    'outdoor start offers a voice sample and waits for GPS only on request',
    (tester) async {
      final provider = _SessionProvider();
      await mount(
        tester,
        Scaffold(
          body: Builder(
            builder:
                (ctx) => FilledButton(
                  onPressed:
                      () => startCardioWorkout(
                        ctx,
                        CardioWorkout(name: 'Lauf', steps: [CardioStep()]),
                      ),
                  child: const Text('Los'),
                ),
          ),
        ),
        provider: provider,
        scale: 1.6,
      );
      await tester.tap(find.text('Los'));
      await tester.pumpAndSettle();
      expect(find.text('Sofort nach Zeit starten'), findsOneWidget);
      await tester.ensureVisible(find.text('Hörprobe'));
      await tester.tap(find.text('Hörprobe'));
      await tester.pumpAndSettle();
      expect(provider.samples, 1);
      await tester.tap(find.text('Auf GPS warten'));
      await tester.pumpAndSettle();
      expect(provider.previewsStopped, 1);
      expect(provider.wait, true);
      expect(provider.sound, true);
      expect(tester.takeException(), isNull);
    },
  );
  for (final installed in [true, false]) {
    testWidgets(
      'Android checks the offline voice after ${installed ? "installation" : "cancellation"} before starting',
      (tester) async {
        final provider = _SessionProvider()..permission = 'ready_silent';
        final actions = <String>[];
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('trainy/cardio_preview'),
          (call) async {
            actions.add(call.method);
            if (call.method == 'installVoice') return true;
            expect(call.arguments, {'locale': 'de'});
            return installed;
          },
        );
        await mount(
          tester,
          Scaffold(
            body: Builder(
              builder:
                  (ctx) => FilledButton(
                    onPressed:
                        () => startCardioWorkout(
                          ctx,
                          CardioWorkout(name: 'Lauf', steps: [CardioStep()]),
                        ),
                    child: const Text('Los'),
                  ),
            ),
          ),
          provider: provider,
        );
        await tester.tap(find.text('Los'));
        await tester.pumpAndSettle();
        expect(actions, isEmpty);
        expect(find.textContaining('ohne Ansagen starten'), findsOneWidget);
        await tester.ensureVisible(find.text('Stimme installieren'));
        await tester.tap(find.text('Stimme installieren'));
        await tester.pumpAndSettle();
        expect(actions, ['installVoice']);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();
        expect(actions, ['installVoice', 'voiceReady']);
        expect(provider.sound, isNull);
        expect(
          find.text('Hörprobe'),
          installed ? findsOneWidget : findsNothing,
        );
        await tester.tap(find.text('Auf GPS warten'));
        await tester.pumpAndSettle();
        expect(provider.sound, installed);
        expect(provider.wait, isTrue);
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );
  }
  testWidgets(
    'profile checks English on demand and handles a missing Android installer',
    (tester) async {
      final actions = <String>[];
      var installed = false;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('trainy/cardio_preview'),
        (call) async {
          actions.add(call.method);
          if (call.method == 'installVoice') return false;
          expect(call.arguments, {'locale': 'en'});
          return installed;
        },
      );
      await mount(
        tester,
        Scaffold(body: ListView(children: const [TrainingConnectionsCard()])),
        provider: _SessionProvider(),
        locale: 'en',
      );
      expect(actions, isEmpty);
      await tester.tap(find.text('Check offline voice'));
      await tester.pumpAndSettle();
      expect(actions, ['voiceReady']);
      await tester.tap(find.text('Install voice'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Search Android settings'), findsOneWidget);
      installed = true;
      await tester.tap(find.text('Check again'));
      await tester.pumpAndSettle();
      expect(actions, ['voiceReady', 'installVoice', 'voiceReady']);
      expect(find.text('English offline voice available'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );
  testWidgets('muted sessions do not ask for a missing voice', (tester) async {
    final provider =
        _SessionProvider()
          ..permission = 'ready_silent'
          ..profile = AthleteRunningProfile.fromJson({
            ...const AthleteRunningProfile().toJson(),
            'planning': {'audio': false},
          });
    await mount(
      tester,
      Scaffold(
        body: Builder(
          builder:
              (ctx) => FilledButton(
                onPressed:
                    () => startCardioWorkout(
                      ctx,
                      CardioWorkout(name: 'Lauf', steps: [CardioStep()]),
                    ),
                child: const Text('Los'),
              ),
        ),
      ),
      provider: provider,
    );
    await tester.tap(find.text('Los'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Offline-Stimme'), findsNothing);
    expect(find.text('Stimme installieren'), findsNothing);
    expect(find.text('Hörprobe'), findsNothing);
    await tester.tap(find.text('Sofort nach Zeit starten'));
    await tester.pumpAndSettle();
    expect(provider.wait, false);
    expect(provider.sound, false);
    expect(tester.takeException(), isNull);
  });
  testWidgets(
    'resume and accessible finish stay visible at double text scale',
    (tester) async {
      final p =
          _SessionProvider()
            ..runtime = {
              'sessionId': 'one',
              'status': 'paused',
              'autoPaused': true,
              'sport': 'running',
              'steps': [
                CardioStep(goal: StepGoal.distance, amount: 2000).toJson(),
              ],
              'stepTargetAmount': 1400,
              'stepMeters': 0,
              'gps': 'gpsLost',
              'audioEnabled': false,
              'audioUnavailable': true,
            };
      await mount(
        tester,
        const CardioSessionScreen(),
        provider: p,
        scale: 2,
        size: const Size(320, 568),
      );
      expect(find.text('Automatisch pausiert'), findsOneWidget);
      expect(find.textContaining('Offline-Stimme'), findsNothing);
      await tester.scrollUntilVisible(find.textContaining('Verbleibend'), 120);
      await tester.pumpAndSettle();
      expect(
        find.textContaining('1,4 km'),
        findsOneWidget,
        reason: tester
            .widgetList<Text>(find.byType(Text))
            .map((t) => t.data)
            .join(' / '),
      );
      final resume = find.text('Fortsetzen');
      final before = tester.getCenter(resume);
      expect(before.dy, lessThan(568));
      await tester.drag(find.byType(ListView), const Offset(0, -600));
      await tester.pumpAndSettle();
      expect(tester.getCenter(resume), before);
      tester
          .widget<HoldToFinishButton>(find.byType(HoldToFinishButton))
          .onAccessibleFinish();
      await tester.pumpAndSettle();
      expect(find.text('Beenden und speichern'), findsOneWidget);
      expect(find.textContaining('2 Sekunden'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('failed saves show retry instead of a completed summary', (
    tester,
  ) async {
    final p = _SessionProvider()..failed = true;
    await mount(tester, const CardioSessionScreen(), provider: p);
    expect(find.byType(CardioSummaryScreen), findsNothing);
    await tester.tap(find.text('Erneut versuchen'));
    await tester.pumpAndSettle();
    expect(p.attempts, 1);
  });
  testWidgets(
    'retrieving watch data keeps partial phone status and feedback starts empty',
    (tester) async {
      final provider = _SessionProvider();
      final phone = {
        'sessionId': 'local',
        'status': 'completed',
        'sport': 'running',
        'finishedEarly': true,
        'activeSeconds': 100,
        'results': [
          {'name': 'Locker', 'seconds': 100, 'meters': 220},
        ],
      };
      final watch = {
        'sessionId': 'local',
        'name': 'Watch',
        'sport': 'running',
        'activeSeconds': 120,
        'source': 'watch',
      };
      final snapshot = {
        'preferredRecordingId': 'watch',
        'recordings': [
          {'id': 'watch', 'source': 'Uhr', 'runtime': watch},
        ],
      };
      provider.history = [
        {
          'id': 'local',
          'runtime_json': jsonEncode(phone),
          'snapshot_json': jsonEncode(snapshot),
        },
      ];
      await mount(
        tester,
        CardioSummaryScreen(runtime: watch, snapshot: snapshot),
        provider: provider,
      );
      expect(find.text('Teilweise absolviert'), findsOneWidget);
      expect(find.text('Locker'), findsOneWidget);
      expect(find.text('Lokal gespeichert'), findsOneWidget);
      expect(find.byType(Slider), findsNothing);
      await tester.scrollUntilVisible(find.text('Gut erholt'), 240);
      await tester.pumpAndSettle();
      expect(
        tester
            .widgetList<ChoiceChip>(find.byType(ChoiceChip))
            .where((c) => c.selected && c.avatar == null),
        isEmpty,
      );
      await tester.tap(find.text('Gut erholt'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(find.text('Rückmeldung speichern'), 180);
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Rückmeldung speichern'));
      await tester.tap(find.text('Rückmeldung speichern'));
      await tester.pumpAndSettle();
      expect((provider.repository as _Recordings).answers, [
        ('local', null, null, 'ready'),
      ]);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'custom routine validates fields and retains the edited instruction',
    (tester) async {
      await mount(
        tester,
        const CardioRoutineEditor(
          steps: [
            RoutineStep(
              'custom',
              customName: 'My mobility',
              instructions: 'Move gently.',
            ),
          ],
          cooling: false,
        ),
      );
      await tester.tap(find.text('My mobility'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('routineName')), '');
      await tester.enterText(
        find.byKey(const ValueKey('routineDuration')),
        '0',
      );
      await tester.tap(find.widgetWithText(FilledButton, 'Speichern'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.text('Move gently.'), findsOneWidget);
      await tester.enterText(
        find.byKey(const ValueKey('routineName')),
        'Daily mobility',
      );
      await tester.enterText(
        find.byKey(const ValueKey('routineDuration')),
        '45',
      );
      await tester.tap(find.widgetWithText(FilledButton, 'Speichern'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('Daily mobility'), findsOneWidget);
      expect(find.text('0:45'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
