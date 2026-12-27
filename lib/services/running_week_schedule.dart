import 'dart:math' as math;
import '../models/cardio.dart';
import '../models/training_program.dart';
import 'cardio_training.dart';
import 'strength_planning.dart';

/// One candidate for the week preview. Nothing is written until the user
/// chooses it. Minutes include all routines and any pre-existing appointments.
class WeekOption {
  const WeekOption(
    this.strengthDays,
    this.runningDays,
    this.minutesByDay,
    this.hasQuality,
  );
  final List<int> strengthDays, runningDays;
  final Map<int, int> minutesByDay;
  final bool hasQuality;

  Set<int> get combinedDays =>
      runningDays.toSet().intersection(strengthDays.toSet());
}

/// Assign roles together. A conversational long run is not a second quality
/// session: proximity to leg training is a preference for it, a gate for speed.
class RunningWeekSchedule {
  const RunningWeekSchedule(this.qualityIndex, this.longIndex);
  final int qualityIndex, longIndex;

  static int gap(int a, int b) => math.min((a - b).abs(), 7 - (a - b).abs());

  /// Always compare local calendar components (also across DST and imports).
  static DateTime startDate(
    DateTime planStart, {
    DateTime? now,
    DateTime? effectiveFrom,
  }) {
    final today = now ?? DateTime.now();
    var start = DateTime(today.year, today.month, today.day);
    for (final d in [planStart, if (effectiveFrom != null) effectiveFrom]) {
      if (calendarDays(d, start) > 0) start = DateTime(d.year, d.month, d.day);
    }
    return start;
  }

  static Iterable<List<int>> _subsets(List<int> days, int count) sync* {
    for (var mask = 0; mask < 1 << days.length; mask++) {
      final selection = [
        for (var i = 0; i < days.length; i++)
          if (mask & (1 << i) != 0) days[i],
      ];
      if (selection.length == count) yield selection;
    }
  }

  /// Strength days belong to the strength plan. Keep them unless showing
  /// an explicit reduced-frequency alternative. Never move a fixed workout.
  static List<WeekOption> options({
    required Set<int> available,
    Set<int>? allowedRunDays,
    required List<int> strengthDays,
    required int runningCount,
    Set<int> heavyDays = const {},
    List<int> preferredRuns = const [],
    Map<int, int> dayMinutes = const {},
    int strengthMinutes = 45,
    int runningMinutes = 30,
    Map<int, int> occupiedMinutes = const {},
    Set<int> fixedRuns = const {},
    Set<int> fixedStrength = const {},
    List<Set<String>>? Function(int count)? generatedFocus,
  }) {
    if (available.isEmpty ||
        available.any((d) => d < 1 || d > 7) ||
        strengthDays.length > 7 ||
        runningCount < 0 ||
        runningCount > 6 ||
        strengthMinutes <= 0 ||
        runningMinutes <= 0) {
      return const [];
    }
    final days = available.toList()..sort();
    final running =
        allowedRunDays == null
            ? days
            : days.where(allowedRunDays.contains).toList();
    final lifts = strengthDays.toSet().toList()..sort();
    if (lifts.length != strengthDays.length) return const [];
    WeekOption? choose(int strength, int runs) {
      WeekOption? best;
      var bestScore = double.negativeInfinity;
      // A three-day split can turn into two full-body sessions.
      // Score those sessions using the new focus, not the old leg days.
      final focus = strength == 0 ? null : generatedFocus?.call(strength);
      for (final s in _subsets(focus == null ? lifts : days, strength)) {
        if (focus != null && StrengthPlanning.recoveryConflicts(s, focus) > 0) {
          continue;
        }
        if (!available.containsAll(s) ||
            !s.toSet().containsAll(fixedStrength)) {
          continue;
        }
        // A removed strength session frees its leg constraint; external
        // loads (heavy days outside the strength plan) remain in force.
        final hard = {
          for (final d in heavyDays)
            if (!lifts.contains(d) || focus == null && s.contains(d)) d,
          if (focus != null)
            for (var i = 0; i < s.length; i++)
              if (focus[i].any(
                const {
                  'legs',
                  'quads',
                  'glutes',
                  'hamstrings',
                  'fullBody',
                }.contains,
              ))
                s[i],
        };
        for (final r in _subsets(running, runs)) {
          if (!r.toSet().containsAll(fixedRuns)) continue;
          final combined = s.where(r.contains).toList();
          if (combined.any(hard.contains)) continue;
          final used = <int, int>{
            for (final d in days)
              d:
                  (occupiedMinutes[d] ?? 0) +
                  (s.contains(d) ? strengthMinutes : 0) +
                  (r.contains(d) ? runningMinutes : 0),
          };
          if (used.entries.any(
            (e) =>
                e.value >
                (dayMinutes[e.key] ??
                    math.max(runningMinutes, strengthMinutes)),
          )) {
            continue;
          }
          final quality =
              r.isNotEmpty &&
              assign(
                    r,
                    hard,
                    budget: (d) => runningMinutes * 60.0,
                  ).qualityIndex >=
                  0;
          var score = (quality ? 1000.0 : 0) - combined.length * 10000.0;
          if (focus != null) {
            for (var i = 0; i < s.length; i++) {
              final gap = (s[(i + 1) % s.length] - s[i] + 7) % 7;
              score -= gap * gap;
              if (lifts.contains(s[i])) score += 0.1;
            }
          }
          for (final d in r) {
            if (hard.contains(d)) score -= 2000;
            if (r.any((other) => other != d && gap(other, d) == 1)) score -= 10;
            if (preferredRuns.contains(d)) score += 1;
          }
          if (score > bestScore) {
            bestScore = score;
            best = WeekOption(s, r, used, quality);
          }
        }
      }
      return best;
    }

    final full = choose(lifts.length, runningCount);
    if (full != null && full.combinedDays.isEmpty) return [full];
    final result = <WeekOption>[if (full != null) full];
    // Keep at least one session of each selected sport. Do not silently drop it.
    for (var fewer = runningCount - 1; fewer > 0; fewer--) {
      final alt = choose(lifts.length, fewer);
      if (alt != null) {
        result.add(alt);
        break;
      }
    }
    for (var fewer = lifts.length - 1; fewer > 0; fewer--) {
      final alt = choose(fewer, runningCount);
      if (alt != null) {
        result.add(alt);
        break;
      }
    }
    if (result.isEmpty && runningCount > 1 && lifts.length > 1) {
      // Neither sport fits at full frequency. Offer the best balanced week
      // before asking the user to reopen the availability controls.
      for (var total = lifts.length + runningCount - 2; total >= 2; total--) {
        for (var strength = 1; strength < lifts.length; strength++) {
          final runs = total - strength;
          if (runs < 1 || runs >= runningCount) continue;
          final candidate = choose(strength, runs);
          if (candidate != null) result.add(candidate);
        }
        if (result.isNotEmpty) {
          result.sort(
            (a, b) =>
                (a.strengthDays.length - a.runningDays.length).abs().compareTo(
                  (b.strengthDays.length - b.runningDays.length).abs(),
                ),
          );
          break;
        }
      }
    }
    return result;
  }

  /// Switching to manual keeps saved appointments and explicit edits only.
  /// A newly generated slot becomes a manual appointment only if edited.
  static RunningPlanProposal? manualProposal(
    RunningPlanProposal? draft,
    Iterable<ScheduledCardioWorkout> saved,
    Set<String> edits,
  ) {
    if (draft == null || edits.isEmpty) return null;
    final items = {for (final run in saved) run.id: run};
    for (final run in draft.occurrences.where((o) => edits.contains(o.id))) {
      items[run.id] =
          items.containsKey(run.id)
              ? run
              : ScheduledCardioWorkout(
                id: run.id,
                planId: run.planId,
                date: run.date,
                workout: run.workout,
                status: run.status,
                sessionId: run.sessionId,
                locked: true,
              );
    }
    return RunningPlanProposal(
      id: draft.id,
      request: draft.request,
      baseWeeks: 0,
      warnings: const [],
      occurrences:
          items.values.toList()..sort((a, b) => a.date.compareTo(b.date)),
    );
  }

  /// Preserve the user's occurrence IDs across repeated previews. Resolve
  /// moves against their original date, never against a new list index.
  static RunningPlanProposal reconcileEdits(
    RunningPlanProposal previous,
    RunningPlanProposal proposal,
    Set<String> edits, {
    Map<String, DateTime> origins = const {},
  }) {
    final before = previous.occurrences;
    final next = proposal.occurrences;
    final replacements = <String, ScheduledCardioWorkout>{};
    for (final id in edits) {
      final old = before.where((o) => o.id == id).singleOrNull;
      if (old == null) throw StateError('stale_proposal');
      final sameId = next.where((o) => o.id == id).singleOrNull;
      final source = origins[id] ?? old.date;
      var candidate =
          sameId ??
          next.where((o) => calendarDays(o.date, source) == 0).singleOrNull;
      // Old drafts did not store origins. A single missing slot in an
      // otherwise identical week is the only safe fallback for a move.
      if (candidate == null &&
          origins[id] == null &&
          before.length == next.length) {
        candidate =
            next
                .where(
                  (o) =>
                      calendarDays(o.date, old.date) ==
                          o.date.weekday - old.date.weekday &&
                      !before.any((b) => calendarDays(o.date, b.date) == 0),
                )
                .singleOrNull;
      }
      if (candidate == null ||
          replacements.containsKey(candidate.id) ||
          candidate.workout.sport != old.workout.sport ||
          calendarDays(old.date, proposal.request.startDate) < 0) {
        throw StateError('stale_proposal');
      }
      replacements[candidate.id] = old;
    }
    final items = <ScheduledCardioWorkout>[];
    for (final o in next) {
      final edited = replacements[o.id];
      if (edited != null) {
        items.add(edited);
        continue;
      }
      final prior =
          before
              .where(
                (b) =>
                    !edits.contains(b.id) && calendarDays(b.date, o.date) == 0,
              )
              .singleOrNull;
      if (prior == null) {
        items.add(o);
        continue;
      }
      items.add(
        ScheduledCardioWorkout(
          id: prior.id,
          planId: prior.planId,
          date: o.date,
          workout: CardioWorkout.fromJson({
            ...o.workout.toJson(),
            'id': prior.workout.id,
          }),
        ),
      );
    }
    items.sort((a, b) => a.date.compareTo(b.date));
    if (items.map((o) => o.id).toSet().length != items.length) {
      throw StateError('stale_proposal');
    }
    return RunningPlanProposal(
      id: previous.id,
      request: proposal.request,
      occurrences: items,
      baseWeeks: proposal.baseWeeks,
      warnings: proposal.warnings,
    );
  }

  static RunningWeekSchedule assign(
    List<int> days,
    Set<int> hardDays, {
    required double Function(int) budget,
  }) {
    if (days.isEmpty) throw const FormatException('No running days');
    var best = const RunningWeekSchedule(-1, 0);
    var bestScore = double.negativeInfinity;
    // Include a no-quality option only when no compatible placement exists.
    for (var q = -1; q < days.length; q++) {
      if (q >= 0 && hardDays.any((d) => gap(days[q], d) < 2)) continue;
      for (var l = 0; l < days.length; l++) {
        if (q >= 0 && days.length > 2 && gap(days[q], days[l]) < 2) continue;
        // With one/two runs, the second role rotates by week/goal.
        if (q >= 0 && days.length <= 2 && q != l) continue;
        final score =
            (q >= 0 ? 10000 : 0) +
            hardDays.fold<double>(0, (s, d) => s + gap(days[l], d) * 10) +
            math.min(budget(days[l]), 7200) / 7200 +
            days[l] / 100 +
            (q < 0 ? 0 : days[q] / 1000);
        if (score > bestScore) {
          bestScore = score;
          best = RunningWeekSchedule(q, l);
        }
      }
    }
    return best;
  }
}
