import '../models/cardio.dart';
import '../models/training_program.dart';
import '../models/training_profile.dart';

class ProfileIncomplete implements Exception {
  const ProfileIncomplete(this.sport, this.missing);
  final String sport;
  final List<String> missing;
}

/// One contract for wizard, resumed drafts, generators and persistence.
abstract final class ProfileReadiness {
  static List<String> strengthForGeneration(
    UserTrainingProfile p,
    Iterable<TrainingProfileRecord> places,
  ) => [
    ...strength(p, places),
    if (p.strengthSetupVersion < 2) 'confirmProfile',
    if (![
      'generalFitness',
      'buildMuscle',
      'getStronger',
    ].contains(p.strengthGoal))
      'goal',
    if (!['guided', 'freeWeights'].contains(p.strengthPreference)) 'preference',
    for (final key in ['level', 'goal', 'places', 'equipment', 'preference'])
      if (!p.strengthAnswers.contains(key)) key,
    if (p.strengthPlaces.isEmpty ||
        p.strengthPlaces.any(
          (id) => !places.any((e) => e.id == id && !e.isArchived),
        ))
      'trainingPlace',
  ];
  static List<String> running(AthleteRunningProfile p, {DateTime? now}) {
    final advanced =
        !p.returningAfterBreak &&
        (p.level == RunningLevel.intermediate ||
            p.level == RunningLevel.experienced);
    final missing = <String>[
      for (final answer in [
        'goal',
        'complaints',
        'level',
        if (p.setupVersion < 4 || advanced) 'experience',
        'continuous',
        'frequency',
        'volume',
        if (p.setupVersion < 4 || p.referenceKind != 'none') 'reference',
        if (p.referenceKind != 'none') 'referenceKind',
        if (p.setupVersion < 3) 'weeklyMinutes',
        'desiredDays',
        'availableDays',
        'minutesPerSession',
        if (p.setupVersion < 4) 'hardTrainingDays',
        if (p.setupVersion < 3) ...['routePreference', 'walkBreaks', 'audio'],
      ])
        if (!p.confirmedAnswers.contains(answer)) answer,
      if (p.level == null) 'level',
      if (p.experienceMonths < 0) 'experience',
      if (p.continuousMinutes < 0) 'continuous',
      if (p.recentRunsPerWeek != null &&
          (p.recentRunsPerWeek! < 0 || p.recentRunsPerWeek! > 7))
        'frequency',
      if (!p.weeklyMeters.isFinite || p.weeklyMeters < 0) 'volume',
      if (!p.longestMeters.isFinite || p.longestMeters < 0) 'longest',
      if (p.restingHeartRate != null &&
          (p.restingHeartRate! < 25 || p.restingHeartRate! > 250))
        'restPulse',
      if (p.maximumHeartRate != null &&
          (p.maximumHeartRate! < 25 ||
              p.maximumHeartRate! > 250 ||
              (p.restingHeartRate != null &&
                  p.maximumHeartRate! <= p.restingHeartRate!)))
        'maxPulse',
      if (p.referenceKind != 'none' &&
          (p.referenceSeconds == null ||
              !p.referenceSeconds!.isFinite ||
              p.referenceSeconds! <= 0 ||
              !p.referenceMeters.isFinite ||
              p.referenceMeters <= 0))
        'reference',
      if (![
        'none',
        'normal',
        'easy',
        'runWalk',
        'maximal',
      ].contains(p.referenceKind))
        'referenceKind',
      if (['easy', 'maximal'].contains(p.referenceKind) &&
          (p.referenceDate == null ||
              p.referenceDate!.isAfter(now ?? DateTime.now())))
        'testDate',
      if (p.bestSeconds != null &&
          (p.bestDate == null || p.bestDate!.isAfter(now ?? DateTime.now())))
        'testDate',
      if (p.setupVersion < 1) 'confirmProfile',
      if (![
        'runFaster',
        'runFurther',
        'firstDistance',
      ].contains(p.planning.goal))
        'goal',
      if (!['none', 'pain', 'medical'].contains(p.planning.complaints))
        'complaints',
      if ((p.planning.minutesPerSession ?? 0) < 10 ||
          p.planning.minutesPerSession! > 300)
        'minutesPerSession',
      if ((p.planning.desiredDays ?? 0) < 1 || p.planning.desiredDays! > 6)
        'desiredDays',
      if (p.planning.desiredDays != null &&
          p.weekdays.toSet().length < p.planning.desiredDays!)
        'availableDays',
      if (p.setupVersion < 3 &&
          !['time', 'distance'].contains(p.planning.routePreference))
        'routePreference',
      if (p.setupVersion < 3 &&
          p.planning.routePreference == 'distance' &&
          p.planning.routeMeters == null)
        'routeMeters',
      if (p.setupVersion < 3 && p.planning.walkBreaks == null) 'walkBreaks',
      if (p.setupVersion < 3 && p.planning.audio == null) 'audio',
      if (p.setupVersion >= 3 &&
          p.returningAfterBreak &&
          (p.planning.breakWeeks == null ||
              !p.confirmedAnswers.contains('breakWeeks')))
        'breakWeeks',
      if (p.setupVersion >= 3 &&
          (p.longestMeters > 0 || p.planning.longestMinutes != null)) ...[
        if (p.planning.longestDate == null) 'longestDate',
        if (p.planning.longestEffort == null) 'longestEffort',
      ],
      if (p.continuousMinutes < 30 && p.planning.walkPreparation == null)
        'walkPreparation',
      if (p.continuousMinutes < 30 && (p.planning.walkMinutes ?? 0) <= 0)
        'walkMinutes',
    ];
    return missing.toSet().toList();
  }

  static List<String> strength(
    UserTrainingProfile p,
    Iterable<TrainingProfileRecord> places,
  ) => strengthStatus(
    p,
    hasPlace: places.any((e) => e.id == p.strengthProfileId && !e.isArchived),
  );

  static List<String> strengthStatus(
    UserTrainingProfile p, {
    required bool hasPlace,
  }) => [
    if (p.strengthSetupVersion < 1) 'confirmProfile',
    if (![
      'starting',
      'beginner',
      'intermediate',
      'experienced',
    ].contains(p.strengthLevel))
      'level',
    if (!hasPlace) 'trainingPlace',
  ];

  static void requireRunning(AthleteRunningProfile p, {DateTime? now}) {
    final missing = running(p, now: now);
    if (missing.isNotEmpty) throw ProfileIncomplete('running', missing);
    p.validate();
  }
}
