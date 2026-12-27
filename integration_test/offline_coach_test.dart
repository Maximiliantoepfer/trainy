import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:trainy/l10n/generated/app_localizations.dart';
import 'package:trainy/models/cardio.dart';
import 'package:trainy/services/cardio_training.dart';
import 'package:trainy/services/generated/cardio_api.g.dart';

/// Optional emulator acceptance test. Requires installed offline voices.
/// Turn off the display after each COACH_START and check playback separately.
/// The native state proves phase changes, but cannot prove audible output.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'native offline cues follow work and recovery phases',
    (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Center(child: Text('Trainy · Offline audio check')),
          ),
        ),
      );
      final api = CardioHostApi();
      expect(await api.state(), isNull);
      final ready = <String>[];
      for (final language in ['de', 'en']) {
        final result = await api.prepare(false, language);
        debugPrint('COACH_VOICE $language $result');
        if (result == 'ready') ready.add(language);
      }
      for (final language in ready) {
        final id = 'trainy-lock-$language';
        final labels = lookupAppLocalizations(Locale(language));
        String t(String key) => switch (key) {
          'effort' => labels.refinementText('k_$key'),
          'continueEasy' || 'goalReached' => labels.recordingText('k_$key'),
          _ => labels.cardioText('k_$key'),
        };
        final workout = CardioWorkout(
          name: 'Offline',
          indoor: true,
          steps: [
            CardioStep(role: CardioStepRole.warmup, amount: 7),
            CardioStep(
              role: CardioStepRole.work,
              intensity: CardioIntensity.interval,
              amount: 8,
              repeat: 2,
              recoverySeconds: 7,
              primaryTarget: 'effort',
            ),
            CardioStep(role: CardioStepRole.cooldown, amount: 7),
          ],
        );
        final steps = CardioTraining.recordingSteps(
          workout,
          DistanceSystem.metric,
          t,
          language,
        );
        try {
          await api.start(
            jsonEncode({
              'version': 1,
              'sessionId': id,
              'name': workout.name,
              'sport': 'running',
              'indoor': true,
              'autoPause': false,
              'audioEnabled': true,
              'locale': language,
              'unitMeters': 1000,
              'startedAt': DateTime.now().millisecondsSinceEpoch,
              'messages': CardioTraining.recordingMessages(
                workout,
                t,
                language,
              ),
              'steps': steps,
            }),
          );
          debugPrint('COACH_START $language');
          for (var tick = 0; tick < 48; tick++) {
            await Future<void>.delayed(const Duration(seconds: 1));
            final state = jsonDecode((await api.state())!) as Map;
            if (state['goalReached'] == true) break;
          }
          final state = jsonDecode((await api.state())!) as Map;
          expect(state['audioUnavailable'], isNot(true));
          expect(state['goalReached'], isTrue);
          expect(
            (state['results'] as List).map((r) => r['name']),
            orderedEquals(steps.map((s) => s['displayName'])),
          );
          // Allow the goal announcement to finish before ending the recording.
          await Future<void>.delayed(const Duration(seconds: 3));
          debugPrint('COACH_DONE $language');
        } finally {
          final state = await api.state();
          if (state != null && jsonDecode(state)['sessionId'] == id) {
            await api.finish();
            await api.acknowledge(id);
          }
        }
        await Future<void>.delayed(const Duration(seconds: 8));
      }
      expect(ready, containsAll(['de', 'en']));
    },
    timeout: const Timeout(Duration(minutes: 4)),
  );
}
