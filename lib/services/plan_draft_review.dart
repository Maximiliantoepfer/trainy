import 'dart:convert';

import '../models/cardio.dart';
import '../models/training_program.dart';
import 'cardio_training.dart';
import 'running_replan.dart';

/// Reopen an older draft against the latest calendar. This only prepares the
/// next preview. The normal transactional revision check remains mandatory.
abstract final class PlanDraftReview {
  static Map<String, dynamic> baseline({
    required TrainingProgram? plan,
    required AthleteRunningProfile runner,
    UserTrainingProfile? user,
    Object? equipment,
  }) => {
    if (plan != null)
      'program': {
        ...plan.toJson(),
        'strengthSettings': {...plan.strengthSettings}..remove('proposal'),
      },
    'running': {
      ...runner.toJson(),
      'planning':
          runner.planning.toJson()
            ..remove('adaptationHistory')
            ..remove('dismissedAdaptations')
            ..remove('audio')
            ..remove('healthRoutes'),
    },
    if (user != null)
      'strength': {
        for (final e in user.toJson().entries)
          if (e.key.startsWith('strength')) e.key: e.value,
        'equipment': equipment,
      },
  };

  static Map<String, dynamic> reconcile({
    required Map<String, dynamic> draft,
    required Map<String, dynamic> latest,
    required String revision,
    required String? section,
    required TrainingProgram? plan,
    required List<ScheduledCardioWorkout> runs,
    required Set<String> carryOptions,
  }) {
    final old = draft['baseline'] as Map?;
    bool changed(String key) =>
        jsonEncode(old?[key]) != jsonEncode(latest[key]);
    final next = {
      ...draft,
      'baseline': latest,
      'revision': revision,
      'section': section ?? 'interests',
      'keepIds': [
        for (final id in draft['keepIds'] as List? ?? [])
          if (carryOptions.contains(id)) id,
      ],
    };
    // Keep independently edited goals and durations. When a field changed
    // outside this editor, prefer the current value over the stale one.
    final previous = old?['program'] as Map?;
    final program = Map<String, dynamic>.from(draft['program']);
    if (plan != null) {
      for (final e in (latest['program'] as Map).entries) {
        if (jsonEncode(previous?[e.key]) == jsonEncode(e.value)) continue;
        program[e.key] = e.value;
        switch (e.key) {
          case 'targetSeconds':
            next.remove('targetText');
          case 'availableDays':
            next['available'] = e.value;
          case 'runningDays':
            next['runningCount'] = plan.runningDays.length;
          case 'strengthSettings':
            program[e.key] = plan.strengthSettings;
            for (final key in [
              'manualRunning',
              'manualStrength',
              'dailyLimit',
              'runMinutes',
              'strengthMinutes',
            ]) {
              next[key] =
                  plan.strengthSettings[key == 'strengthMinutes'
                      ? 'minutes'
                      : key];
            }
          case 'slots':
            next.remove('strengthDraft');
            next.remove('strength');
            next['strengthCount'] =
                plan.strengthSeries.map((s) => s.weekday).toSet().length;
        }
      }
    }
    next['program'] = program;

    final profiles = draft['profiles'] as Map?;
    final values = Map<String, dynamic>.from(profiles?['values'] ?? {});
    final answers = Map<String, dynamic>.from(profiles?['answers'] ?? {});
    if (changed('strength')) {
      values.remove('user');
      values.remove('places');
      answers.remove('strength-profile');
      next.remove('strengthDraft');
      next.remove('strength');
    }
    if (changed('running')) {
      values.remove('running');
      answers.removeWhere((key, _) => key != 'strength-profile');
      next.remove('timeInputs');
      next.remove('referenceReviewed');
      next.remove('runningProfileApplied');
    }
    next['profiles'] = {'values': values, 'answers': answers};

    final proposal = draft['running'];
    if (proposal is Map) {
      final previousRuns = RunningPlanProposal.fromJson(
        Map<String, dynamic>.from(proposal),
        planId: program['id'],
      );
      final added = Set<String>.from(draft['addedRuns'] ?? []);
      final edits = Set<String>.from(draft['runningEdits'] ?? []);
      final current = {
        for (final run in runs)
          if (run.planId == plan?.id) run.id: run,
      };
      final retained = {
        for (final run in previousRuns.occurrences)
          if (added.contains(run.id) ||
              (edits.contains(run.id) &&
                  current.containsKey(run.id) &&
                  !RunningReplan.isProtected(current[run.id]!)))
            run.id: run,
      };
      next['runningEdits'] = retained.keys.toList();
      next['addedRuns'] = retained.keys.where(added.contains).toList();
      next['origins'] = {
        for (final e in (draft['origins'] as Map? ?? {}).entries)
          if (retained.containsKey(e.key)) e.key: e.value,
      };
      next['running'] =
          RunningPlanProposal(
            id: previousRuns.id,
            request: previousRuns.request,
            baseWeeks: previousRuns.baseWeeks,
            warnings: const [],
            occurrences: {...current, ...retained}.values.toList(),
          ).toJson();
    }
    if (next['manualRunning'] != true &&
        (next['runningChanged'] == true || section == 'running')) {
      next['runningChanged'] = true;
      next['dirtyRunning'] = true;
    }
    return next;
  }
}
