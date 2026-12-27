import 'dart:math' as math;
import 'cardio_speech.dart';
import 'running_assessment.dart';
import 'running_plan_engine.dart';
import 'running_fitness.dart';
import 'running_rules.dart';

import '../models/cardio.dart';
import '../models/training_program.dart' show dateKey;

typedef CardioTranslate = String Function(String key);

abstract final class CardioTraining {
  static Map<String, String> recordingMessages(
    CardioWorkout workout,
    CardioTranslate t,
    String locale,
  ) => {
    for (final key in [
      'half',
      'nearEnd',
      'slower',
      'faster',
      'gpsLost',
      'paused',
      'continueEasy',
    ])
      key: t(key),
    'resume': locale.startsWith('de') ? 'Weiter geht’s.' : 'Resuming.',
    'goalReached': [
      t('goalReached'),
      if (workout.cooldown.isNotEmpty)
        locale.startsWith('de')
            ? 'Beende die Aufzeichnung, wenn du zum Cool-down wechseln möchtest.'
            : 'Finish the recording when you are ready for your cool-down.',
    ].join(' '),
    'completed':
        locale.startsWith('de')
            ? 'Aufzeichnung beendet.'
            : 'Recording stopped.',
  };

  /// Route length is known up front. The final step's actual remaining
  /// distance is computed from the phone's measurements at the transition.
  static List<Map<String, dynamic>> recordingSteps(
    CardioWorkout workout,
    DistanceSystem units,
    CardioTranslate t,
    String locale,
  ) {
    final german = locale.startsWith('de');
    String distance(double meters) =>
        CardioSpeech.distance(meters, units, locale);
    String amount(CardioStep s, double fraction) =>
        s.goal == StepGoal.time
            ? CardioSpeech.duration(s.amount * fraction, locale)
            : distance(s.amount * fraction);
    final expanded = workout.expandedSteps();
    final names = CardioSpeech.phaseNames(workout, expanded, t, locale);
    final steps = List<Map<String, dynamic>>.generate(expanded.length, (index) {
      final s = expanded[index];
      final name = names[index];
      final route = s.routeTotalMeters;
      final duration =
          route == null
              ? amount(s, 1)
              : '${german ? 'bis' : 'until'} ${CardioUnits.distance(route, units, locale: locale)}';
      var target = targetDescription(
        s,
        units,
        t,
        cycling: workout.sport == CardioSport.cycling,
      );
      if (workout.sport == CardioSport.running && s.primaryTarget == 'pace') {
        String pace(double speed) => CardioSpeech.pace(speed, units, locale);
        if (s.minSpeed != null && s.maxSpeed == s.minSpeed) {
          target = pace(s.minSpeed!);
        } else if (s.maxSpeed != null && s.minSpeed == null) {
          target = '${t('notFaster')} ${pace(s.maxSpeed!)}';
        } else if (s.maxSpeed == null && s.minSpeed != null) {
          target = '${t('notSlower')} ${pace(s.minSpeed!)}';
        } else if (s.minSpeed != null && s.maxSpeed != null) {
          target =
              '${pace(s.maxSpeed!)} ${german ? 'bis' : 'to'} ${pace(s.minSpeed!)}';
        }
      }
      if (workout.sport == CardioSport.running &&
          s.primaryTarget == 'effort' &&
          s.needsPerformanceTest) {
        target = german ? 'Nach Gefühl' : 'By effort';
      }
      final manualPace = s.targetSource == 'manual' && s.hasPace;
      final includeTarget =
          !name.contains(target) &&
          s.movement != 'rest' &&
          (manualPace ||
              (s.movement != 'walk' &&
                  s.intensity != CardioIntensity.recovery));
      final instruction = "${name.replaceAll(' · ', '. ')}. $duration.";
      return {
        ...s.toJson(),
        if (workout.sport == CardioSport.running &&
            s.movement == 'walk' &&
            s.targetSource != 'manual')
          'primaryTarget': 'effort',
        'displayName': name,
        'startCue': includeTarget ? '$instruction $target.' : instruction,
        if (route != null && includeTarget) 'routeTargetCue': target,
        'halfCue': '${t('half')}. ${t('remaining')} ${amount(s, .5)}.',
        'nearCue':
            '${t('remaining')} ${s.goal == StepGoal.distance ? distance(100) : '15 ${t('seconds')}'}.',
      };
    });
    for (var i = 0; i + 1 < steps.length; i++) {
      // Preview only the next action. Its full target is announced at the switch.
      steps[i]['nearCue'] =
          "${steps[i]['nearCue']} ${t('next')} ${names[i + 1].replaceAll(' · ', '. ')}.";
    }
    return steps;
  }

  static String targetDescription(
    CardioStep s,
    DistanceSystem units,
    CardioTranslate t, {
    bool cycling = false,
  }) {
    if (s.primaryTarget == 'heart_rate' && s.minHeartRate != null) {
      return '${s.minHeartRate}–${s.maxHeartRate} bpm';
    }
    if (!s.hasPace) {
      return s.primaryTarget == 'effort' && s.needsPerformanceTest
          ? t('effort')
          : t(s.intensity.name);
    }
    String value(double? speed) =>
        cycling
            ? CardioUnits.speed(speed, units)
            : CardioUnits.pace(speed, units);
    if (s.maxSpeed == s.minSpeed) return value(s.minSpeed);
    if (s.minSpeed == null) return '${t('notFaster')} ${value(s.maxSpeed)}';
    if (s.maxSpeed == null) return '${t('notSlower')} ${value(s.minSpeed)}';
    return cycling
        ? '${value(s.minSpeed)} – ${value(s.maxSpeed)}'
        : '${value(s.maxSpeed)} – ${value(s.minSpeed)}';
  }

  static const templateCodes = [
    'easy5k',
    'longRun',
    'runWalk',
    'progression',
    'tempo',
    'threshold',
    'pyramid',
    'descending',
    'fourByFour',
    'fartlek',
    'strides',
  ];

  /// Manual alternatives remain available without silently increasing a new
  /// runner's distance. Automatic plan generation is deliberately unchanged.
  static CardioWorkout replacementTemplate(
    String code,
    AthleteRunningProfile profile,
    CardioTranslate t,
  ) {
    final base = template(code, profile, t);
    final level = RunningAssessment.level(profile);
    final beginner =
        level == RunningLevel.starting ||
        level == RunningLevel.beginner ||
        profile.returningAfterBreak;
    final minutes =
        profile.continuousMinutes > 0
            ? profile.continuousMinutes.clamp(10, 45)
            : 20;
    final steps =
        code == 'easy5k'
            ? [
              prescribe(
                profile,
                CardioIntensity.easy,
                amount: minutes * 60.0,
              ).copyWith(role: CardioStepRole.work),
            ]
            : [
              for (final s in base.steps)
                if (beginner && code == 'progression')
                  refreshTarget(
                    s.copyWith(
                      intensity:
                          s.intensity == CardioIntensity.threshold
                              ? CardioIntensity.steady
                              : s.intensity,
                    ),
                    profile,
                    force: true,
                  )
                else
                  s,
            ];
    return CardioWorkout(
      name: code == 'easy5k' ? t('easySession') : base.name,
      templateCode: base.templateCode,
      steps: steps,
      warmup: base.warmup,
      cooldown: base.cooldown,
    );
  }

  static const warmups = {
    'running': [
      'ankleRocks',
      'calfRaises',
      'legSwings',
      'lateralSwings',
      'reverseLunge',
      'march',
    ],
    'cycling': [
      'ankleRocks',
      'calfRaises',
      'hinge',
      'squat',
      'reverseLunge',
      'rotation',
    ],
    'lower': [
      'ankleRocks',
      'hinge',
      'squat',
      'lateralLunge',
      'gluteBridge',
      'birdDog',
    ],
    'upper': [
      'shoulderCircles',
      'armCircles',
      'rotation',
      'wallSlides',
      'scapularPushup',
      'birdDog',
    ],
    'drills': ['aMarch', 'ankling', 'aSkip', 'buttKicks', 'sideSteps', 'march'],
  };
  static const cooldowns = {
    'running': ['calfStretch', 'hipFlexor', 'hamstring'],
    'cycling': ['quadStretch', 'hipFlexor', 'gluteStretch'],
    'lower': ['quadStretch', 'gluteStretch', 'hamstring'],
    'upper': ['chestStretch', 'latStretch', 'shoulderStretch'],
  };
  static List<RoutineStep> routine(String key, {bool cooling = false}) =>
      (cooling
              ? cooldowns[key] ?? cooldowns['running']!
              : warmups[key] ?? warmups['running']!)
          .map((e) => RoutineStep(e, seconds: cooling ? 60 : 30))
          .toList();

  static bool isRunWalkStarter(AthleteRunningProfile p) =>
      p.confirmedAnswers.contains('continuous') &&
      RunningAssessment.level(p) == RunningLevel.starting;

  static double? _testSpeed(AthleteRunningProfile p, DateTime date) =>
      isRunWalkStarter(p) ||
              (p.referenceKind == 'runWalk' && p.bestSeconds == null)
          ? null
          : p.fiveKmSpeed(
            date,
            maximumAgeDays: RunningRules.bundled.integer('benchmarkDays'),
          );

  static bool _hasCurrentEasyRun(AthleteRunningProfile p, DateTime date) =>
      p.referenceKind == 'easy' &&
      p.easySpeed != null &&
      AthleteRunningProfile.current(
        p.referenceDate,
        date,
        RunningRules.bundled.integer('benchmarkDays'),
      );

  /// Dated conversational results and accepted easy training observations
  /// describe easy running only. Prefer the newer direct observation.
  static ({double? speed, String source}) _easy(
    AthleteRunningProfile p,
    DateTime date,
    double? test,
  ) {
    if (isRunWalkStarter(p)) return (speed: null, source: 'effort');
    final rules = RunningRules.bundled;
    final history = p.planning.paceUpdatedAt;
    final reported = _hasCurrentEasyRun(p, date);
    final accepted =
        p.planning.easySpeed != null &&
        AthleteRunningProfile.current(
          history,
          date,
          rules.integer('historyDays'),
        );
    if (accepted && (!reported || history!.isAfter(p.referenceDate!))) {
      return (speed: p.planning.easySpeed, source: 'easyHistory');
    }
    if (reported) return (speed: p.easySpeed, source: 'easyReported');
    if (test != null) return (speed: test * .8, source: 'benchmark');
    // Keep an old ordinary training run as a clearly labelled estimate.
    if ((p.referenceKind == null || p.referenceKind == 'normal') &&
        p.easySpeed != null &&
        !p.returningAfterBreak &&
        (p.referenceDate == null ||
            AthleteRunningProfile.current(
              p.referenceDate,
              date,
              rules.integer('benchmarkDays'),
            ))) {
      final seconds = 1000 / p.easySpeed! * rules.number('normalPaceFactor');
      return (speed: 1000 / ((seconds / 5).ceil() * 5), source: 'estimated');
    }
    return (speed: null, source: 'effort');
  }

  static CardioStep prescribe(
    AthleteRunningProfile profile,
    CardioIntensity intensity, {
    StepGoal goal = StepGoal.time,
    double amount = 300,
    int repeat = 1,
    double recovery = 0,
    DateTime? now,
    CardioSport sport = CardioSport.running,
  }) {
    final date = now ?? DateTime.now();
    final running = sport == CardioSport.running;
    final test = running ? _testSpeed(profile, date) : null;
    double? low, high;
    var source = 'effort';
    if (running &&
        (intensity == CardioIntensity.easy ||
            intensity == CardioIntensity.recovery)) {
      final easy = _easy(profile, date, test);
      high = easy.speed;
      source = easy.source;
    } else if (test != null && intensity != CardioIntensity.free) {
      source = 'benchmark';
      if (intensity == CardioIntensity.threshold) {
        final distance =
            profile.benchmarkMeters *
            math.pow(3600 / profile.benchmarkSeconds!, 1 / 1.06);
        low = distance / 3600 * .97;
        high = distance / 3600 * 1.03;
      } else if (intensity == CardioIntensity.steady) {
        low = test * .8;
        high = test * .85;
      } else {
        low = test * .95;
        high = test;
      }
    }
    final fraction = switch (intensity) {
      CardioIntensity.easy => (.6, .7),
      CardioIntensity.recovery => (.5, .6),
      CardioIntensity.steady => (.7, .8),
      CardioIntensity.threshold => (.8, .9),
      CardioIntensity.interval => (.8, .95),
      CardioIntensity.free => (.5, 1.0),
    };
    return CardioStep(
      goal: goal,
      amount: amount,
      intensity: intensity,
      minSpeed: low,
      maxSpeed: high,
      minHeartRate:
          profile.planning.zoneMethod == 'manual' && profile.zones.isNotEmpty
              ? profile
                  .zones[switch (intensity) {
                    CardioIntensity.recovery => 0,
                    CardioIntensity.easy => 1,
                    CardioIntensity.steady => 2,
                    _ => 3,
                  }]
                  .$1
              : profile.pulse(fraction.$1),
      maxHeartRate:
          profile.planning.zoneMethod == 'manual' && profile.zones.isNotEmpty
              ? profile
                  .zones[switch (intensity) {
                    CardioIntensity.recovery => 0,
                    CardioIntensity.easy => 1,
                    CardioIntensity.steady => 2,
                    CardioIntensity.interval => 4,
                    _ => 3,
                  }]
                  .$2
              : profile.pulse(fraction.$2),
      primaryTarget: high == null ? 'effort' : 'pace',
      targetSource: source,
      repeat: repeat,
      recoverySeconds: recovery,
      movement:
          sport == CardioSport.walking
              ? 'walk'
              : sport == CardioSport.running
              ? 'run'
              : sport.name,
    );
  }

  static CardioStep refreshTarget(
    CardioStep step,
    AthleteRunningProfile profile, {
    DateTime? now,
    CardioSport sport = CardioSport.running,
    bool force = false,
  }) {
    if (!force && step.targetSource == 'manual') return step;
    var target = prescribe(profile, step.intensity, now: now, sport: sport);
    if (sport == CardioSport.running &&
        step.intensity == CardioIntensity.steady &&
        step.targetVariant == 'progressionMid') {
      target = progressionMid(
        target,
        prescribe(profile, CardioIntensity.easy, now: now).maxSpeed,
      );
    }
    return step.copyWith(
      clearTargets: true,
      minSpeed: target.minSpeed,
      maxSpeed: target.maxSpeed,
      minHeartRate: target.minHeartRate,
      maxHeartRate: target.maxHeartRate,
      primaryTarget: target.primaryTarget,
      targetSource: target.targetSource,
    );
  }

  /// Use both bounds of the ramp. Retaining the steady minimum can invert
  /// the range when a conversational run is slower than the test estimate.
  static CardioStep progressionMid(CardioStep steady, double? easy) {
    final upper = steady.maxSpeed;
    if (easy == null || upper == null || !steady.hasPace) return steady;
    final lower = math.min(easy, upper);
    return steady.copyWith(minSpeed: lower, maxSpeed: (lower + upper) / 2);
  }

  /// A saved workout can contain suggestions issued under older rules.
  /// Suppress invalid automatic paces before both preview and recording.
  /// Do not silently add an unconfirmed target to an effort-based step.
  static CardioWorkout effectiveWorkout(
    CardioWorkout workout,
    AthleteRunningProfile profile, {
    DateTime? now,
  }) {
    if (workout.sport != CardioSport.running) return workout;
    final date = now ?? DateTime.now();
    final test = _testSpeed(profile, date);
    final easy = _easy(profile, date, test);
    bool invalid(CardioStep step) {
      if (step.targetSource == 'manual' || !step.hasPace) return false;
      if (step.needsPerformanceTest) {
        return test == null || step.targetSource != 'benchmark';
      }
      if (step.movement != 'run' || step.intensity == CardioIntensity.free) {
        return true;
      }
      // An automatic update replaces one appointment. Other appointments
      // retain their reported pace as long as that result is still current.
      return easy.speed == null ||
          step.targetSource == 'benchmark' && test == null ||
          step.targetSource == 'easyReported' &&
              !_hasCurrentEasyRun(profile, date) ||
          step.targetSource == 'easyHistory' && easy.source != 'easyHistory';
    }

    if (!workout.steps.any(invalid)) return workout;
    return CardioWorkout.fromJson({
      ...workout.toJson(),
      'steps': [
        for (final s in workout.steps)
          (invalid(s)
                  ? s.copyWith(
                    clearTargets: true,
                    primaryTarget: 'effort',
                    targetSource: 'effort',
                  )
                  : s)
              .toJson(),
      ],
    });
  }

  static CardioWorkout template(
    String code,
    AthleteRunningProfile p,
    CardioTranslate t, {
    CardioSport sport = CardioSport.running,
    bool indoor = false,
    DateTime? now,
  }) {
    CardioStep step(
      double amount, {
      CardioIntensity intensity = CardioIntensity.easy,
      StepGoal goal = StepGoal.time,
      int repeat = 1,
      double recovery = 0,
    }) => prescribe(
      p,
      intensity,
      amount: amount,
      goal: goal,
      repeat: repeat,
      recovery: recovery,
      now: now,
      sport: sport,
    ).copyWith(
      role:
          intensity == CardioIntensity.recovery
              ? CardioStepRole.recovery
              : CardioStepRole.work,
    );
    final easyStart = step(600).copyWith(role: CardioStepRole.warmup),
        easyEnd = step(300).copyWith(role: CardioStepRole.cooldown);
    final List<CardioStep> steps;
    if (sport != CardioSport.running) {
      steps =
          code == 'intervalSession'
              ? [
                easyStart,
                step(
                  180,
                  intensity: CardioIntensity.interval,
                  repeat: 4,
                  recovery: 180,
                ),
                easyEnd,
              ]
              : [step(code == 'longRun' ? 3600 : 1800)];
    } else {
      steps = switch (code) {
        'easy5k' => [step(5000, goal: StepGoal.distance)],
        'longRun' => [
          p.longestMeters > 0
              ? step(p.longestMeters, goal: StepGoal.distance)
              : step(1800),
        ],
        'runWalk' => [
          step(300).copyWith(movement: 'walk', role: CardioStepRole.warmup),
          step(60, repeat: 8, recovery: 90),
          step(300).copyWith(movement: 'walk', role: CardioStepRole.cooldown),
        ],
        'progression' => [
          easyStart,
          step(600, intensity: CardioIntensity.steady),
          step(300, intensity: CardioIntensity.threshold),
          easyEnd,
        ],
        'tempo' => [
          easyStart,
          step(900, intensity: CardioIntensity.steady),
          easyEnd,
        ],
        'threshold' => [
          easyStart,
          step(
            360,
            intensity: CardioIntensity.threshold,
            repeat: 3,
            recovery: 120,
          ),
          easyEnd,
        ],
        'fourByFour' => [
          easyStart,
          step(
            240,
            intensity: CardioIntensity.interval,
            repeat: 4,
            recovery: 180,
          ),
          easyEnd,
        ],
        'pyramid' => [
          easyStart,
          for (final d in [400, 600, 800, 600, 400]) ...[
            step(
              d.toDouble(),
              goal: StepGoal.distance,
              intensity: CardioIntensity.interval,
            ),
            step(
              120,
              intensity: CardioIntensity.recovery,
            ).copyWith(movement: 'walk'),
          ],
          easyEnd,
        ],
        'descending' => [
          easyStart,
          for (final d in [800, 600, 400, 200]) ...[
            step(
              d.toDouble(),
              goal: StepGoal.distance,
              intensity: CardioIntensity.interval,
            ),
            step(120, intensity: CardioIntensity.recovery),
          ],
          easyEnd,
        ],
        'fartlek' => [
          easyStart,
          step(60, intensity: CardioIntensity.steady, repeat: 6, recovery: 120),
          easyEnd,
        ],
        'strides' => [
          easyStart,
          step(
            20,
            intensity: CardioIntensity.interval,
            repeat: 4,
            recovery: 90,
          ),
          easyEnd,
        ],
        _ => [step(1800)],
      };
    }
    return CardioWorkout(
      name: t(code),
      sport: sport,
      indoor: indoor,
      steps: steps,
      templateCode: code,
      warmup: routine(sport == CardioSport.cycling ? 'cycling' : 'running'),
      cooldown: routine(
        sport == CardioSport.cycling ? 'cycling' : 'running',
        cooling: true,
      ),
    );
  }
}

class RunningPlanRequest {
  const RunningPlanRequest({
    required this.targetMeters,
    required this.startDate,
    this.targetSeconds,
    this.targetDate,
    this.goal,
    this.dayMinutes = const {},
    this.hardTrainingDays = const [],
    this.fitness,
  });
  final String? goal;
  final Map<int, int> dayMinutes;
  final List<int> hardTrainingDays;
  final RunningFitnessSnapshot? fitness;
  final double targetMeters;
  final DateTime startDate;
  final double? targetSeconds;
  final DateTime? targetDate;
  factory RunningPlanRequest.fromJson(Map<String, dynamic> j) =>
      RunningPlanRequest(
        targetMeters: (j['targetMeters'] as num).toDouble(),
        startDate: DateTime.parse(j['startDate'] as String),
        targetSeconds: (j['targetSeconds'] as num?)?.toDouble(),
        targetDate: DateTime.tryParse(j['targetDate'] as String? ?? ''),
        goal: j['goal'] as String?,
        dayMinutes: (j['dayMinutes'] as Map? ?? {}).map(
          (k, v) => MapEntry(int.parse('$k'), (v as num).toInt()),
        ),
        hardTrainingDays: List<int>.from(j['hardTrainingDays'] as List? ?? []),
        fitness:
            j['fitness'] is Map
                ? RunningFitnessSnapshot.fromJson(
                  Map<String, dynamic>.from(j['fitness'] as Map),
                )
                : null,
      );
  Map<String, dynamic> toJson() => {
    'targetMeters': targetMeters,
    'startDate': startDate.toIso8601String(),
    'targetSeconds': targetSeconds,
    'targetDate': targetDate?.toIso8601String(),
    'rulesVersion': RunningRules.bundled.version,
    'goal': goal,
    'dayMinutes': {for (final e in dayMinutes.entries) '${e.key}': e.value},
    'hardTrainingDays': hardTrainingDays,
    'fitness': fitness?.toJson(),
  };
}

class RunningPlanProposal {
  const RunningPlanProposal({
    required this.id,
    required this.request,
    required this.occurrences,
    required this.baseWeeks,
    required this.warnings,
  });
  final String id;
  final RunningPlanRequest request;
  final List<ScheduledCardioWorkout> occurrences;
  final int baseWeeks;
  final List<String> warnings;

  // Older drafts stored the plan ID only on the enclosing program.
  factory RunningPlanProposal.fromJson(
    Map<String, dynamic> r, {
    required String planId,
  }) {
    return RunningPlanProposal(
      id: r['id'] as String,
      request: RunningPlanRequest.fromJson(
        Map<String, dynamic>.from(r['request'] as Map),
      ),
      baseWeeks: r['baseWeeks'] as int,
      warnings: List<String>.from(r['warnings'] as List),
      occurrences: [
        for (final e in r['occurrences'] as List)
          ScheduledCardioWorkout(
            id: e['id'] as String,
            planId: e['planId'] as String? ?? planId,
            date: DateTime.parse(e['date'] as String),
            workout: CardioWorkout.fromJson(
              Map<String, dynamic>.from(e['workout'] as Map),
            ),
            locked: e['locked'] == true,
            status: e['status'] as String? ?? 'planned',
            sessionId: e['sessionId'] as String?,
          ),
      ],
    );
  }
  Map<String, dynamic> toJson() => {
    'id': id,
    'request': request.toJson(),
    'baseWeeks': baseWeeks,
    'warnings': warnings,
    'occurrences': [
      for (final o in occurrences)
        {
          'id': o.id,
          'planId': o.planId,
          'date': dateKey(o.date),
          'workout': o.workout.toJson(),
          'locked': o.locked,
          'status': o.status,
          'sessionId': o.sessionId,
        },
    ],
  };
}

class RunningPlanGenerator {
  RunningPlanProposal generate(
    AthleteRunningProfile p,
    RunningPlanRequest request,
    CardioTranslate t,
  ) => AdaptiveRunningPlanEngine().generate(p, request, t);
}
