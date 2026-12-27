import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:trainy/l10n/generated/app_localizations.dart';
import 'package:trainy/l10n/generated/app_localizations_de.dart';
import 'package:trainy/l10n/generated/app_localizations_en.dart';
import 'package:trainy/models/cardio.dart';
import 'package:trainy/models/training_program.dart';
import 'package:trainy/services/cardio_training.dart';
import 'package:trainy/services/profile_readiness.dart';
import 'package:trainy/widgets/plan_week_block.dart';

import 'support/confirmed_profiles.dart';

void main() {
  final start = DateTime(2030, 1, 7);
  final easy = confirmedRunner({
    'referenceKind': 'easy',
    'referenceSeconds': 2100,
    'referenceDate': start.toIso8601String(),
  });
  final both = AthleteRunningProfile.fromJson({
    ...easy.toJson(),
    'bestSeconds': 1500,
    'bestDate': start.toIso8601String(),
  });
  CardioWorkout template(AthleteRunningProfile p, String code) =>
      CardioTraining.template(code, p, (s) => s, now: start);

  test('a slower projected 5 km test cannot guide hard efforts', () {
    AthleteRunningProfile runner(int seconds) =>
        AthleteRunningProfile.fromJson({
          ...both.toJson(),
          'referenceSeconds': 1800,
          'bestMeters': 10000,
          'bestSeconds': seconds,
        });
    final old = runner(4200);
    for (final intensity in [
      CardioIntensity.steady,
      CardioIntensity.threshold,
      CardioIntensity.interval,
    ]) {
      final step = CardioTraining.prescribe(old, intensity, now: start);
      expect(step.hasPace, isFalse);
      expect(step.primaryTarget, 'effort');
    }
    expect(
      CardioTraining.prescribe(old, CardioIntensity.easy, now: start).maxSpeed,
      closeTo(5000 / 1800, .00001),
    );
    final valid = runner(3000);
    expect(
      CardioTraining.prescribe(
        valid,
        CardioIntensity.interval,
        now: start,
      ).maxSpeed,
      closeTo(5000 / valid.equivalentSeconds(5000), .00001),
    );
  });

  test(
    '35:00 relaxed, 25:00 test gives separate valid targets, even in a progression',
    () {
      final proposal = RunningPlanGenerator().generate(
        both,
        RunningPlanRequest(
          startDate: start,
          targetMeters: 5000,
          targetSeconds: 1000,
        ),
        (s) => s,
      );
      final steps = proposal.occurrences.expand((o) => o.workout.steps);
      final ramp = steps.firstWhere((s) => s.targetVariant == 'progressionMid');
      final first = steps.firstWhere(
        (s) => s.intensity == CardioIntensity.easy,
      );
      expect(first.maxSpeed, closeTo(5000 / 2100, .00001));
      expect(first.targetSource, 'easyReported');
      expect(ramp.minSpeed, first.maxSpeed);
      expect(ramp.maxSpeed, greaterThan(ramp.minSpeed!));
      expect(ramp.targetSource, 'benchmark');
      final refreshed = CardioTraining.refreshTarget(ramp, both, now: start);
      expect(refreshed.toJson(), ramp.toJson());
      for (final s in steps) {
        s.validate();
        CardioStep.fromJson(s.toJson()).validate();
      }
      final interval = CardioTraining.prescribe(
        both,
        CardioIntensity.interval,
        now: start,
      );
      expect(interval.maxSpeed, closeTo(5000 / 1500, .00001));
      expect(interval.minSpeed, closeTo(5000 / 1500 * .95, .00001));
    },
  );

  test(
    'only current trusted sources can guide pace, with recency per purpose',
    () {
      CardioStep cap(AthleteRunningProfile p, int days) =>
          CardioTraining.prescribe(
            p,
            CardioIntensity.easy,
            now: start.add(Duration(days: days)),
          );
      expect(cap(both, 90).targetSource, 'easyReported');
      expect(cap(both, 91).hasPace, isFalse);
      expect(cap(both, -1).hasPace, isFalse);
      AthleteRunningProfile history(DateTime date) =>
          AthleteRunningProfile.fromJson({
            ...both.toJson(),
            'planning': {
              ...both.planning.toJson(),
              'easySpeed': 2.5,
              'paceUpdatedAt': date.toIso8601String(),
            },
          });
      final updated = history(start.add(const Duration(days: 1)));
      expect(cap(updated, 1).targetSource, 'easyHistory');
      expect(cap(updated, 1).maxSpeed, 2.5);
      expect(cap(updated, 31).targetSource, 'easyReported');
      expect(
        cap(history(start.subtract(const Duration(days: 1))), 0).targetSource,
        'easyReported',
      );
      expect(
        ProfileReadiness.running(
          AthleteRunningProfile.fromJson({...both.toJson(), 'bestDate': null}),
          now: start,
        ),
        contains('testDate'),
      );
      expect(
        ProfileReadiness.running(
          AthleteRunningProfile.fromJson({
            ...both.toJson(),
            'referenceDate': null,
          }),
          now: start,
        ),
        contains('testDate'),
      );
    },
  );

  test('a test needs its own date and a continuous running baseline', () {
    expect(easy.benchmarkDate, isNull);
    final formerRunWalk = AthleteRunningProfile.fromJson({
      ...both.toJson(),
      'referenceKind': 'runWalk',
    });
    final starter = AthleteRunningProfile.fromJson({
      ...formerRunWalk.toJson(),
      'continuousMinutes': 15,
    });
    final workout = template(formerRunWalk, 'fourByFour');
    expect(workout.steps[1].targetSource, 'benchmark');
    expect(
      template(starter, 'fourByFour').steps.any((s) => s.hasPace),
      isFalse,
    );
    expect(
      CardioTraining.effectiveWorkout(
        workout,
        starter,
        now: start,
      ).steps.any((s) => s.hasPace),
      isFalse,
    );
  });

  test(
    'replacement progressions respect assessed level and return from a break',
    () {
      AthleteRunningProfile runner(Map<String, dynamic> overrides) =>
          confirmedRunner({
            'level': 'intermediate',
            'experienceMonths': 36,
            'weeklyMeters': 35000,
            'longestMeters': 12000,
            'recentRunsPerWeek': 4,
            ...overrides,
          });
      CardioIntensity peak(AthleteRunningProfile p) =>
          CardioTraining.replacementTemplate(
            'progression',
            p,
            (s) => s,
          ).steps[2].intensity;
      expect(peak(runner({})), CardioIntensity.threshold);
      for (final p in [
        runner({'experienceMonths': 1}),
        runner({'continuousMinutes': 15}),
        runner({'returningAfterBreak': true}),
        runner({'level': 'beginner'}),
      ]) {
        expect(peak(p), CardioIntensity.steady);
      }
    },
  );

  test(
    'templates and replacements never infer intense targets from conversational runs',
    () {
      for (final code in CardioTraining.templateCodes) {
        for (final w in [
          template(easy, code),
          CardioTraining.replacementTemplate(code, easy, (s) => s),
        ]) {
          for (final s in w.steps.where((s) => s.needsPerformanceTest)) {
            expect(s.primaryTarget, 'effort', reason: code);
            expect(s.minSpeed, isNull);
            expect(s.maxSpeed, isNull);
          }
        }
      }
      final pyramid = template(easy, 'pyramid');
      expect(pyramid.timeReplacement, throwsFormatException);
      expect(pyramid.steps.any((s) => s.goal == StepGoal.distance), isTrue);
    },
  );

  test(
    'old automatic targets cannot leak into live cues, explicit targets survive',
    () {
      final old = template(both, 'fourByFour');
      final clean = CardioTraining.effectiveWorkout(old, easy, now: start);
      expect(clean.id, old.id);
      expect(old.steps[1].hasPace, isTrue);
      expect(clean.steps[1].primaryTarget, 'effort');
      expect(clean.steps[1].minSpeed, isNull);
      expect(clean.steps[1].maxSpeed, isNull);
      final explicit = clean.steps[1].copyWith(
        targetSource: 'manual',
        primaryTarget: 'pace',
        minSpeed: 1000 / 330,
        maxSpeed: 1000 / 330,
      );
      final custom = CardioWorkout(name: 'Manual', steps: [explicit]);
      expect(
        CardioTraining.effectiveWorkout(custom, easy, now: start),
        same(custom),
      );
      expect(
        CardioTraining.refreshTarget(explicit, easy, now: start),
        same(explicit),
      );
      expect(
        CardioTraining.refreshTarget(
          explicit,
          easy,
          now: start,
          force: true,
        ).primaryTarget,
        'effort',
      );
      for (final l in [AppLocalizationsDe(), AppLocalizationsEn()]) {
        List<Map<String, dynamic>> cues(CardioWorkout w) =>
            CardioTraining.recordingSteps(
              w,
              DistanceSystem.metric,
              (k) => l.cardioText('k_$k'),
              l.localeName,
            );
        final german = l.localeName == 'de';
        final speech = cues(clean);
        final unit = german ? 'pro Kilometer' : 'per kilometre';
        for (final i in [1, 3, 5, 7]) {
          expect(
            speech[i]['startCue'],
            contains(german ? 'Nach Gefühl' : 'By effort'),
          );
          expect(speech[i]['startCue'], isNot(contains(unit)));
        }
        expect(speech.first['startCue'], contains(unit));
        expect(speech[2]['startCue'], isNot(contains(unit)));
        final instruction = cues(custom).first['startCue'] as String;
        expect(instruction.split(unit), hasLength(2));
        expect(
          instruction,
          contains(
            german
                ? '5 Minuten 30 Sekunden pro Kilometer'
                : '5 minutes 30 seconds per kilometre',
          ),
        );
        expect(instruction, isNot(contains(german ? ' bis ' : ' to ')));
        expect(
          CardioTraining.targetDescription(
            explicit,
            DistanceSystem.metric,
            (s) => s,
          ),
          '5:30 /km',
        );
      }
    },
  );

  test(
    'only an explicit recovery pace is spoken in the descending workout',
    () {
      final descending = template(both, 'descending');
      final steps = [...descending.steps];
      steps[2] = steps[2].copyWith(
        targetSource: 'manual',
        primaryTarget: 'pace',
        minSpeed: 1000 / 330,
        maxSpeed: 1000 / 330,
      );
      final edited = CardioWorkout(name: descending.name, steps: steps);
      for (final l in [AppLocalizationsDe(), AppLocalizationsEn()]) {
        final speech = CardioTraining.recordingSteps(
          edited,
          DistanceSystem.metric,
          (k) => l.cardioText('k_$k'),
          l.localeName,
        );
        final german = l.localeName == 'de';
        final unit = german ? 'pro Kilometer' : 'per kilometre';
        final recovery = speech[2];
        expect(recovery['intensity'], 'recovery');
        expect(recovery['targetSource'], 'manual');
        expect(recovery['minSpeed'], 1000 / 330);
        expect(recovery['maxSpeed'], 1000 / 330);
        final cue = recovery['startCue'] as String;
        expect(cue.split(unit), hasLength(2));
        expect(
          cue,
          contains(
            german
                ? '5 Minuten 30 Sekunden pro Kilometer'
                : '5 minutes 30 seconds per kilometre',
          ),
        );
        for (final i in [4, 6, 8]) {
          expect(speech[i]['intensity'], 'recovery');
          expect(speech[i]['startCue'], isNot(contains(unit)));
        }
      }
    },
  );

  testWidgets('a warm-up pace is never labelled as the 4x4 work target', (
    tester,
  ) async {
    final workout = template(easy, 'fourByFour');
    final entry = ProgramEntry(
      id: 'run',
      date: start,
      name: workout.name,
      planId: 'plan',
      kind: 'running',
      cardio: ScheduledCardioWorkout(
        id: 'run',
        date: start,
        planId: 'plan',
        workout: workout,
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('de'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: PlanWorkoutTile(
            entry: entry,
            units: DistanceSystem.metric,
            onTap: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('Nach Gefühl'), findsOneWidget);
    expect(find.textContaining('/km'), findsNothing);
    expect(find.textContaining('Pace vorläufig'), findsNothing);
    final own = CardioWorkout.fromJson({
      ...workout.toJson(),
      'steps': [
        for (final s in workout.steps)
          (s.needsPerformanceTest
                  ? s.copyWith(
                    targetSource: 'manual',
                    primaryTarget: 'pace',
                    minSpeed: 1000 / 330,
                    maxSpeed: 1000 / 330,
                  )
                  : s)
              .toJson(),
      ],
    });
    final changed = ProgramEntry(
      id: 'run',
      date: start,
      name: own.name,
      planId: 'plan',
      kind: 'running',
      cardio: ScheduledCardioWorkout(
        id: 'run',
        date: start,
        planId: 'plan',
        workout: own,
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('de'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: PlanWorkoutTile(
            entry: changed,
            units: DistanceSystem.metric,
            onTap: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('5:30 /km'), findsOneWidget);
    expect(find.textContaining('5:30 /km –'), findsNothing);
    expect(find.textContaining('Pace vorläufig'), findsNothing);
  });
}
