import 'package:flutter_test/flutter_test.dart';
import 'package:trainy/l10n/generated/app_localizations_de.dart';
import 'package:trainy/l10n/generated/app_localizations_en.dart';
import 'package:trainy/models/cardio.dart';
import 'package:trainy/services/cardio_training.dart';
import 'package:trainy/services/training_completion.dart';
import 'support/confirmed_profiles.dart';

void main() {
  for (final l in [AppLocalizationsDe(), AppLocalizationsEn()]) {
    final de = l.localeName == 'de';
    String t(String key) => l.cardioText('k_$key');
    List<Map<String, dynamic>> cues(CardioWorkout w) =>
        CardioTraining.recordingSteps(
          w,
          DistanceSystem.metric,
          t,
          l.localeName,
        );
    test(
      '${l.localeName} interval payload keeps phase labels, recovery and work distinct',
      () {
        final w = CardioTraining.template(
          'fourByFour',
          const AthleteRunningProfile(),
          t,
        );
        final saved = CardioWorkout.fromJson(w.toJson());
        final steps = cues(saved);
        expect(steps.map((s) => s['role']), [
          'warmup',
          'work',
          'recovery',
          'work',
          'recovery',
          'work',
          'recovery',
          'work',
          'cooldown',
        ]);
        expect(steps.first['displayName'], startsWith(t('warmup')));
        expect(steps.last['displayName'], startsWith(t('cooldown')));
        for (var i = 1; i <= 4; i++) {
          final label = de ? 'Intervall $i von 4' : 'Interval $i of 4';
          expect(steps[2 * i - 1]['startCue'], contains(label));
          expect(steps[2 * i - 2]['nearCue'], contains(label));
          if (i < 4) {
            expect(
              steps[2 * i]['startCue'],
              contains(de ? 'Pause $i' : 'Recovery $i'),
            );
          }
        }
      },
    );

    test(
      '${l.localeName} explicit easy work is never announced as a warmup',
      () {
        final w = CardioWorkout(
          name: 'Run',
          templateCode: 'custom',
          steps: [
            CardioStep(
              role: CardioStepRole.work,
              goal: StepGoal.distance,
              amount: 400,
            ),
            CardioStep(role: CardioStepRole.cooldown, amount: 60),
          ],
        );
        final steps = cues(w);
        expect(steps.first['displayName'], t('easy'));
        expect(
          steps.first['startCue'],
          contains(de ? '400 Meter' : '400 metres'),
        );
        expect(steps.last['displayName'], startsWith(t('cooldown')));
      },
    );
  }

  test(
    'generated phases survive edits and are independent of template name',
    () {
      final start = DateTime(2030, 1, 7);
      final plan = RunningPlanGenerator().generate(
        confirmedRunner({
          'continuousMinutes': 60,
          'planning': {
            ...confirmedPlanning.toJson(),
            'weeklyMinutes': 180,
            'longestMinutes': 60,
            'longestDate': start.toIso8601String(),
            'longestEffort': 4,
            'minutesPerSession': 90,
          },
        }),
        RunningPlanRequest(targetMeters: 5000, startDate: start),
        (s) => s,
      );
      final quality = plan.occurrences
          .map((e) => e.workout)
          .where((w) => w.steps.any((s) => s.needsPerformanceTest));
      expect(quality, isNotEmpty);
      for (final w in quality) {
        final saved = CardioWorkout.fromJson({
          ...w.toJson(),
          'templateCode': null,
        });
        expect(saved.steps.first.role, CardioStepRole.warmup);
        expect(saved.steps.last.role, CardioStepRole.cooldown);
        expect(TrainingCompletion.workSteps(saved), isNotEmpty);
      }
    },
  );

  test('continuation cannot undo the measured goal on late GPS loss', () {
    final run = CardioWorkout(
      name: '5k',
      steps: [CardioStep(id: 'route', goal: StepGoal.distance, amount: 5000)],
    );
    final runtime = {
      'gps': 'gpsLost',
      'goalReached': true,
      'activeSeconds': 2000,
      'plannedGpsCoveredSeconds': 1600,
      'gpsCoveredSeconds': 1600,
      'results': [
        {'id': 'route:0', 'seconds': 1600, 'meters': 5000},
        {'id': 'extra', 'seconds': 400, 'meters': 0, 'continuation': true},
      ],
    };
    expect(TrainingCompletion.running(run, runtime), 1);
    expect(
      TrainingCompletion.running(run, {
        'gps': 'gpsReady',
        'activeSeconds': 1200,
        'gpsCoveredSeconds': 100,
        'distanceMeters': 600,
      }),
      isNull,
    );
  });
}
