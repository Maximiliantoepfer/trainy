import 'package:flutter/material.dart';
import '../models/workout_entry.dart';
import '../l10n/l10n.dart';

/// Wochen-Aktivitätschart (Mo–So) für die **aktuelle Woche**.
/// - Woche ist horizontal **zentriert** (nutzt die komplette Breite gleichmäßig).
/// - Keine Overflows: Slotbreiten werden dynamisch aus der verfügbaren Breite berechnet.
/// - Beschriftungen größer & fett, Balken dicker.
/// API bleibt kompatibel.
class WeeklyActivityChart extends StatelessWidget {
  final List<WorkoutEntry> entries;
  final List<(DateTime, double)> additionalDurations;
  final String? title;
  final String? subtitle;
  final double height;

  const WeeklyActivityChart({
    super.key,
    required this.entries,
    this.additionalDurations = const [],
    this.title,
    this.subtitle,
    this.height = 180,
  });

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final startOfWeek = _mondayOfWeek(now);

    // Tage der Woche (Mo–So)
    final days = List<DateTime>.generate(
      7,
      (i) => DateTime(startOfWeek.year, startOfWeek.month, startOfWeek.day + i),
    );

    // Trainingsminuten pro Tag bestimmen
    final durations = List<double>.filled(7, 0.0);
    for (final item in additionalDurations) {
      final d = DateTime(item.$1.year, item.$1.month, item.$1.day);
      if (!d.isBefore(startOfWeek) && !d.isAfter(days.last)) {
        durations[d.weekday - 1] += item.$2 / 60;
      }
    }
    for (final e in entries) {
      final d = DateTime(e.date.year, e.date.month, e.date.day);
      if (d.isBefore(startOfWeek) || d.isAfter(days.last)) continue;
      final idx = d.weekday - 1;
      if (idx >= 0 && idx < 7) durations[idx] += _effectiveDurationMinutes(e);
    }
    final maxValue =
        durations.isNotEmpty ? durations.reduce((a, b) => a > b ? a : b) : 0.0;

    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final textTheme = theme.textTheme;

    final bg = Colors.transparent;

    // Layout-Konstanten (vertikal)
    const double topValueHeight = 28;
    const double bottomLabelHeight = 22;
    const double innerGap = 10;

    // Schriftgrößen/-gewichte (größer & fett)
    final valueStyle = textTheme.labelMedium?.copyWith(
      fontWeight: FontWeight.w700,
      fontSize: (textTheme.labelMedium?.fontSize ?? 12) + 2,
    );
    final dayStyle = textTheme.labelMedium?.copyWith(
      fontWeight: FontWeight.w700,
      fontSize: (textTheme.labelMedium?.fontSize ?? 12) + 1,
      color: textTheme.labelMedium?.color?.withValues(alpha: 0.85),
    );

    return Container(
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(16),
      ),
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (title != null || subtitle != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 10,
                children: [
                  if (title != null)
                    Text(
                      title!,
                      style: textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  if (subtitle != null)
                    Text(
                      subtitle!,
                      style: textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                ],
              ),
            ),
          // Let the header wrap without taking height from the plot.
          SizedBox(
            height: (height - 56).clamp(96.0, double.infinity),
            child: LayoutBuilder(
              builder: (context, constraints) {
                // Verfügbare Breite gleichmäßig auf 7 Slots verteilen.
                // => Kein Overflow, Reihe zentriert (nimmt die volle Breite symmetrisch ein).
                final slotWidth = constraints.maxWidth / 7.0;

                // Balkenbreite dynamisch & dicker, aber mit sinnvollen Grenzen
                final computedBarWidth = (slotWidth * 0.36).clamp(12.0, 22.0);

                return Row(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: List.generate(7, (i) {
                    return SizedBox(
                      width: slotWidth,
                      child: _DayColumn(
                        value: durations[i],
                        maxValue: maxValue,
                        label: _weekdayLabel(context, i),
                        barColor: scheme.primary,
                        valueStyle: valueStyle,
                        dayStyle: dayStyle,
                        barWidth: computedBarWidth,
                        topValueHeight: topValueHeight,
                        bottomLabelHeight: bottomLabelHeight,
                        innerGap: innerGap,
                      ),
                    );
                  }),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  static DateTime _mondayOfWeek(DateTime d) {
    // Monday = 1
    final int weekday = d.weekday;
    return DateTime(d.year, d.month, d.day - (weekday - 1));
  }

  static String _weekdayLabel(BuildContext context, int index) {
    final labels = [
      context.l10n.monday,
      context.l10n.tuesday,
      context.l10n.wednesday,
      context.l10n.thursday,
      context.l10n.friday,
      context.l10n.saturday,
      context.l10n.sunday,
    ];
    return labels[index.clamp(0, 6)];
  }

  /// Effektive Trainingsdauer in Minuten:
  /// max(Session-Timer, Summe aller Übungsdauern).
  static double _effectiveDurationMinutes(WorkoutEntry e) {
    final sessionSec = e.durationSeconds ?? 0;
    int exerciseSumSec = 0;
    for (final vals in e.results.values) {
      final dur = vals['duration'];
      if (dur is int) {
        exerciseSumSec += dur;
      } else if (dur is String) {
        exerciseSumSec += int.tryParse(dur) ?? 0;
      }
    }
    final effectiveSec =
        sessionSec > exerciseSumSec ? sessionSec : exerciseSumSec;
    return effectiveSec / 60.0;
  }
}

class _DayColumn extends StatelessWidget {
  const _DayColumn({
    required this.value,
    required this.maxValue,
    required this.label,
    required this.barColor,
    required this.valueStyle,
    required this.dayStyle,
    required this.barWidth,
    required this.topValueHeight,
    required this.bottomLabelHeight,
    required this.innerGap,
  });

  final double value;
  final double maxValue;
  final String label;
  final Color barColor;
  final TextStyle? valueStyle;
  final TextStyle? dayStyle;
  final double barWidth;
  final double topValueHeight;
  final double bottomLabelHeight;
  final double innerGap;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final availableForBar =
            constraints.maxHeight -
            topValueHeight -
            bottomLabelHeight -
            innerGap * 2;

        final normalized =
            maxValue == 0 ? 0.0 : (value / maxValue).clamp(0.0, 1.0);
        final barHeight = availableForBar * normalized;

        return Column(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            SizedBox(
              height: topValueHeight,
              child:
                  value.round() > 0
                      ? Center(
                        child: FittedBox(
                          child: Text('${value.round()}', style: valueStyle),
                        ),
                      )
                      : const SizedBox.shrink(),
            ),
            SizedBox(height: innerGap),
            Container(
              width: barWidth,
              height: barHeight,
              decoration: BoxDecoration(
                color: barColor,
                borderRadius: BorderRadius.circular(barWidth / 2),
              ),
            ),
            SizedBox(height: innerGap),
            SizedBox(
              height: bottomLabelHeight,
              child: Center(
                child: FittedBox(child: Text(label, style: dayStyle)),
              ),
            ),
          ],
        );
      },
    );
  }
}
