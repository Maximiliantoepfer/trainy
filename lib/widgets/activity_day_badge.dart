import 'package:flutter/material.dart';
import '../models/training_program.dart';
import 'session_completion.dart';

/// Shared completion semantics for the week strip and month calendar.
class ActivityDayState {
  const ActivityDayState({
    this.planned = 0,
    this.completed = 0,
    this.kind,
    this.free = 0,
    this.partial = false,
    this.measured,
    this.unknown = false,
  });
  factory ActivityDayState.fromEntries(Iterable<ProgramEntry> entries) {
    final planned = <ProgramEntry>[];
    final free = <ProgramEntry>[];
    for (final entry in entries) {
      (entry.isFree ? free : planned).add(entry);
    }
    // A free recording can fill its own rest day but never completes a
    // different appointment or enlarges that day's target.
    final values = planned.isEmpty ? free : planned;
    final partial = values.any((e) => e.partial);
    final unknown = values.any((e) => e.partial && e.progress == null);
    final progress = values.fold<double>(
      0,
      (sum, e) =>
          sum +
          (e.completed && !e.partial ? 1.0 : (e.progress ?? 0).clamp(0, 1)),
    );
    return ActivityDayState(
      planned: planned.length,
      completed: planned.where((e) => e.completed).length,
      free: free.length,
      partial: partial,
      unknown: unknown,
      measured: values.isEmpty || unknown ? null : progress / values.length,
      kind:
          values.any((e) => e.kind == 'strength')
              ? 'strength'
              : values.any((e) => e.kind != 'mobility')
              ? 'running'
              : values.isEmpty
              ? null
              : 'mobility',
    );
  }
  final int planned, completed, free;
  final bool partial, unknown;
  final double? measured;
  final String? kind;
  bool get done =>
      planned == 0
          ? completed > 0 || (free > 0 && !partial)
          : completed >= planned;
  double get fraction =>
      unknown
          ? 0
          : measured ??
              (planned == 0
                  ? (completed > 0 ? 1 : 0)
                  : (completed / planned).clamp(0, 1));

  String describe(BuildContext context) => [
    if (planned > 0) '$completed/$planned',
    if (partial) context.completion('partial'),
    if (partial && measured != null) '${(fraction * 100).round()} %',
    if (free > 0) '$free ${context.completion('free')}',
  ].join(', ');
}

class ActivityDayBadge extends StatelessWidget {
  const ActivityDayBadge({
    super.key,
    required this.state,
    this.size = 42,
    this.selected = false,
  });
  final ActivityDayState state;
  final double size;
  final bool selected;
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = state.done ? scheme.onTertiary : scheme.onSurfaceVariant;
    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        alignment: Alignment.center,
        children: [
          Container(
            width: size - 6,
            height: size - 6,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color:
                  state.done
                      ? scheme.tertiary
                      : scheme.surfaceContainerHighest.withValues(alpha: .65),
            ),
            alignment: Alignment.center,
            child:
                state.done
                    ? Icon(Icons.check_rounded, color: color, size: size * .48)
                    : state.kind == 'strength'
                    ? ImageIcon(
                      const AssetImage('assets/icons/muskel.png'),
                      color: color,
                      size: size * .48,
                    )
                    : state.kind == 'running' || state.kind == 'cardio'
                    ? Icon(Icons.directions_run, color: color, size: size * .48)
                    : state.kind == 'mobility'
                    ? Icon(
                      Icons.self_improvement,
                      color: color,
                      size: size * .48,
                    )
                    : ImageIcon(
                      const AssetImage('assets/icons/sofa.png'),
                      color: color,
                      size: size * .48,
                    ),
          ),
          if (state.free > 0 && state.planned > 0)
            Positioned(
              right: 0,
              bottom: 0,
              child: Icon(
                Icons.add_circle_rounded,
                size: size * .35,
                color: scheme.tertiary,
              ),
            ),
          if (selected)
            Positioned.fill(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(color: scheme.primary, width: 2),
                ),
              ),
            ),
          if (state.partial && state.fraction == 0)
            Positioned(
              left: 0,
              top: 0,
              child: Icon(
                Icons.timelapse_rounded,
                size: size * .4,
                color: scheme.tertiary,
              ),
            ),
          if (state.fraction > 0 && (!state.done || state.partial))
            Positioned.fill(
              left: 4,
              right: 4,
              top: 4,
              bottom: 4,
              child: CircularProgressIndicator(
                value: state.fraction,
                strokeWidth: 3,
                color: scheme.tertiary,
                backgroundColor: scheme.surfaceContainerHighest,
              ),
            ),
        ],
      ),
    );
  }
}
