import 'package:intl/intl.dart';

import '../models/cardio.dart';

/// Speech uses words and canonical seconds; display clocks are not TTS text.
abstract final class CardioSpeech {
  static String duration(double seconds, String locale) {
    final value = seconds.round();
    final minutes = value ~/ 60, remainder = value % 60;
    final de = locale.startsWith('de');
    return [
      if (minutes > 0)
        '$minutes ${de ? (minutes == 1 ? 'Minute' : 'Minuten') : (minutes == 1 ? 'minute' : 'minutes')}',
      if (remainder > 0 || minutes == 0)
        '$remainder ${de ? (remainder == 1 ? 'Sekunde' : 'Sekunden') : (remainder == 1 ? 'second' : 'seconds')}',
    ].join(' ');
  }

  static String pace(double speed, DistanceSystem units, String locale) =>
      '${duration(CardioUnits.distanceUnit(units) / speed, locale)} '
      '${locale.startsWith('de') ? 'pro' : 'per'} '
      '${units == DistanceSystem.metric ? (locale.startsWith('de') ? 'Kilometer' : 'kilometre') : (locale.startsWith('de') ? 'Meile' : 'mile')}';

  static String distance(double meters, DistanceSystem units, String locale) {
    final de = locale.startsWith('de');
    final imperial = units == DistanceSystem.imperial;
    final short = !imperial && meters < 1000;
    final amount = short ? meters : meters / CardioUnits.distanceUnit(units);
    final value = NumberFormat('0.##', locale).format(amount);
    if (imperial) {
      return '$value ${de ? (value == '1' ? 'Meile' : 'Meilen') : (value == '1' ? 'mile' : 'miles')}';
    }
    final unit =
        short ? (de ? 'Meter' : 'metre') : (de ? 'Kilometer' : 'kilometre');
    return '$value $unit${!de && value != '1' ? 's' : ''}';
  }

  /// One sequence for the native coach and the live view. A pyramid uses
  /// distinct steps, whereas a run/walk block repeats a single easy step.
  static List<String> phaseNames(
    CardioWorkout workout,
    List<CardioStep> steps,
    String Function(String) t,
    String locale,
  ) {
    final de = locale.startsWith('de');
    final repeated = {
      for (final s in workout.steps)
        if (s.repeat > 1)
          for (var i = 0; i < s.repeat; i++) '${s.id}:$i',
    };
    bool interval(CardioStep s) =>
        (s.role == null || s.role == CardioStepRole.work) &&
        (s.intensity == CardioIntensity.interval || repeated.contains(s.id));
    final total = steps.where(interval).length;
    // Keep the familiar spoken bookends on old interval workouts. This
    // compatibility label is never used to infer measured work.
    final legacyIntervals =
        total > 0 && workout.steps.every((s) => s.role == null);
    var number = 0;
    return List.generate(steps.length, (index) {
      final step = steps[index];
      final custom = step.name.trim();
      final walking = step.movement == 'walk';
      final standing = step.movement == 'rest';
      final movement =
          standing
              ? (de ? 'Stehen' : 'Stand still')
              : walking
              ? t('walk')
              : null;
      if (step.role == CardioStepRole.warmup ||
          step.role == CardioStepRole.cooldown) {
        final action =
            custom.isNotEmpty ? custom : movement ?? t(step.intensity.name);
        return '${t(step.role!.name)} · $action';
      }
      if (interval(step)) {
        number++;
        final label =
            total == 1
                ? t('interval')
                : "${t('interval')} $number ${de ? 'von' : 'of'} $total";
        final action =
            custom.isNotEmpty
                ? custom
                : movement ??
                    (step.intensity == CardioIntensity.easy &&
                            workout.sport == CardioSport.running
                        ? (de ? 'Locker laufen' : 'Easy run')
                        : null);
        return action == null ? label : '$label · $action';
      }
      if (index > 0 &&
          interval(steps[index - 1]) &&
          (step.role == CardioStepRole.recovery ||
              step.intensity == CardioIntensity.recovery ||
              standing)) {
        final label = de ? 'Pause $number' : 'Recovery $number';
        final action =
            custom.isNotEmpty
                ? custom
                : movement ??
                    (workout.sport == CardioSport.running
                        ? (de ? 'Locker traben' : 'Easy jog')
                        : t('easy'));
        return '$label · $action';
      }
      if (custom.isNotEmpty) return custom;
      if (step.role == CardioStepRole.recovery) return t('recovery');
      if (step.role == null &&
          steps.length > 1 &&
          (workout.templateCode != null || legacyIntervals) &&
          step.intensity == CardioIntensity.easy &&
          !standing) {
        if (index == 0) return "${t('warmup')} · ${movement ?? t('easy')}";
        if (index == steps.length - 1) {
          return "${t('cooldown')} · ${movement ?? t('easy')}";
        }
      }
      return movement ?? t(step.intensity.name);
    });
  }

  static String routine(
    RoutineStep step,
    String Function(String) t,
    String locale, {
    required bool cooling,
    required bool first,
    required int remaining,
    required bool resuming,
  }) {
    final instruction =
        step.exercise == 'custom'
            ? step.instructions.trim()
            : t('${step.exercise}Instruction');
    final name =
        step.customName.trim().isNotEmpty
            ? step.customName.trim()
            : t(step.exercise);
    return [
      if (first && !resuming) "${t(cooling ? 'cooldown' : 'warmup')}.",
      '$name.',
      '${duration(remaining.toDouble(), locale)}.',
      if (!resuming &&
          remaining >= 15 &&
          instruction.isNotEmpty &&
          instruction.length <= 180 &&
          !instruction.startsWith('k_'))
        instruction,
    ].join(' ');
  }
}
