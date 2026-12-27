import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:trainy/l10n/generated/app_localizations.dart';
import 'package:trainy/l10n/generated/app_localizations_de.dart';
import 'package:trainy/l10n/generated/app_localizations_en.dart';
import 'package:trainy/models/cardio.dart';
import 'package:trainy/providers/cardio_provider.dart';
import 'package:trainy/screens/cardio_session_screen.dart';
import 'package:trainy/services/cardio_speech.dart';
import 'package:trainy/services/cardio_training.dart';

class _Speaker extends CardioProvider {
  final spoken = <String>[];
  int stops = 0;
  @override
  Future<bool> previewSpeech(String text, String locale) async {
    spoken.add('$locale $text');
    return true;
  }

  @override
  Future<void> stopPreview() async {
    stops++;
  }
}

void main() {
  final de = AppLocalizationsDe(), en = AppLocalizationsEn();
  List<Map<String, dynamic>> cues(
    CardioWorkout workout,
    AppLocalizations strings,
  ) => CardioTraining.recordingSteps(
    workout,
    DistanceSystem.metric,
    (key) => strings.cardioText('k_$key'),
    strings.localeName,
  );

  test(
    'work and recovery are numbered, the last effort leads straight to cool-down',
    () {
      final workout = CardioWorkout(
        name: 'Run',
        steps: [
          CardioStep(amount: 120),
          CardioStep(
            amount: 400,
            goal: StepGoal.distance,
            intensity: CardioIntensity.interval,
            repeat: 2,
            recoverySeconds: 90,
          ),
          CardioStep(amount: 60),
        ],
      );
      final german = cues(workout, de);
      expect(german.map((s) => s['startCue']), [
        'Warm-up. Locker. 2 Minuten.',
        'Intervall 1 von 2. 400 Meter.',
        'Pause 1. Gehen. 1 Minute 30 Sekunden.',
        'Intervall 2 von 2. 400 Meter.',
        'Cool-down. Locker. 1 Minute.',
      ]);
      expect(
        german[1]['nearCue'],
        contains('100 Meter. Als Nächstes Pause 1. Gehen.'),
      );
      expect(german[1]['halfCue'], contains('200 Meter.'));
      final english = cues(workout, en);
      expect(english[1]['startCue'], 'Interval 1 of 2. 400 metres.');
      expect(english[2]['startCue'], 'Recovery 1. Walk. 1 minute 30 seconds.');
      expect(english[3]['nearCue'], contains('Cool-down. Easy.'));
    },
  );

  test('pyramid steps and standing recovery preserve explicit names', () {
    final workout = CardioWorkout(
      name: 'Run',
      steps: [
        for (final m in [400.0, 600.0, 400.0]) ...[
          CardioStep(
            name: 'Hill',
            goal: StepGoal.distance,
            amount: m,
            intensity: CardioIntensity.interval,
          ),
          CardioStep(
            amount: 45,
            movement: 'rest',
            intensity: CardioIntensity.recovery,
          ),
        ],
      ],
    );
    final steps = cues(workout, en);
    expect(steps[2]['startCue'], 'Interval 2 of 3. Hill. 600 metres.');
    expect(steps[3]['startCue'], 'Recovery 2. Stand still. 45 seconds.');
    expect(steps[4]['displayName'], 'Interval 3 of 3 · Hill');
    expect(
      CardioSpeech.distance(1609.344, DistanceSystem.imperial, 'en'),
      '1 mile',
    );
    expect(
      CardioSpeech.distance(2500, DistanceSystem.metric, 'de'),
      '2,5 Kilometer',
    );
  });

  test(
    'run-walk intervals never prescribe running pace to a generated walk',
    () {
      final workout = CardioWorkout(
        name: 'Mix',
        steps: [
          CardioStep(
            amount: 90,
            movement: 'walk',
            targetSource: 'benchmark',
            maxSpeed: 3,
          ),
          CardioStep(amount: 60, repeat: 2, recoverySeconds: 45),
          CardioStep(amount: 90, movement: 'walk'),
        ],
      );
      final steps = cues(workout, de);
      expect(steps.first['primaryTarget'], 'effort');
      expect(steps.first['startCue'], 'Warm-up. Gehen. 1 Minute 30 Sekunden.');
      expect(
        steps[1]['startCue'],
        'Intervall 1 von 2. Locker laufen. 1 Minute.',
      );
      expect(steps.last['startCue'], 'Cool-down. Gehen. 1 Minute 30 Sekunden.');
    },
  );

  test(
    'routine instructions are localised, custom notes do not replay on resume',
    () {
      const step = RoutineStep(
        'custom',
        customName: 'My stretch',
        instructions: 'Do this slowly.',
      );
      String line(bool resume) => CardioSpeech.routine(
        step,
        (s) => en.cardioText('k_$s'),
        'en',
        cooling: true,
        first: true,
        remaining: resume ? 19 : 30,
        resuming: resume,
      );
      expect(line(false), 'Cool-down. My stretch. 30 seconds. Do this slowly.');
      expect(line(true), 'My stretch. 19 seconds.');
    },
  );

  testWidgets(
    'routine waits for play, announces each exercise, respects mute and pause',
    (tester) async {
      final speaker = _Speaker();
      addTearDown(speaker.dispose);
      await tester.pumpWidget(
        ChangeNotifierProvider<CardioProvider>.value(
          value: speaker,
          child: const MaterialApp(
            locale: Locale('de'),
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            home: CardioRoutinePlayer(
              cooling: false,
              steps: [
                RoutineStep('ankleRocks'),
                RoutineStep('calfRaises'),
                RoutineStep('legSwings'),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> tap(Finder finder) async {
        await tester.ensureVisible(finder);
        await tester.tap(finder);
        await tester.pumpAndSettle();
      }

      expect(speaker.spoken, isEmpty);
      await tap(find.text(de.cardioText('k_start')));
      expect(speaker.spoken.single, startsWith('de Warm-up. '));
      expect(
        speaker.spoken.single,
        contains(de.cardioText('k_ankleRocksInstruction')),
      );
      await tap(find.text('Als Nächstes'));
      expect(speaker.spoken.last, contains(de.cardioText('k_calfRaises')));
      await tap(find.byTooltip('Ansagen für die Übungen'));
      expect(speaker.stops, 1);
      await tap(find.text('Als Nächstes'));
      expect(speaker.spoken, hasLength(2));
      await tap(find.byTooltip('Ansagen für die Übungen'));
      expect(speaker.spoken.last, contains(de.cardioText('k_legSwings')));
      await tap(find.text('Pause'));
      expect(speaker.stops, 2);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
