import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../models/training_program.dart';
import '../providers/cardio_provider.dart';
import '../providers/training_program_provider.dart';
import '../l10n/cardio_l10n.dart';
import '../l10n/planning_l10n.dart';
import '../l10n/plan_l10n.dart';
import '../models/cardio.dart';
import 'package:intl/intl.dart';
import '../services/profile_readiness.dart';
import '../services/running_replan.dart';
import '../widgets/plan_week_block.dart';
import 'training_plan_screen.dart';

class RunningReplanScreen extends StatefulWidget {
  const RunningReplanScreen({super.key, required this.plan});
  final TrainingProgram plan;
  @override
  State<RunningReplanScreen> createState() => _ReplanState();
}

class _ReplanState extends State<RunningReplanScreen> {
  TrainingProgram get _plan => widget.plan;
  RunningReplanPreview? _preview;
  bool _busy = false, _after = true, _saved = false;
  String? _error;
  Future<void> _calculate() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final p = context.read<CardioProvider>();
    try {
      final missing = ProfileReadiness.running(p.profile);
      if (missing.isNotEmpty) {
        await _edit();
        return;
      }
      final preview = await RunningReplan(
        p.repository,
      ).preview(_plan, context.cardio);
      if (mounted) {
        setState(() {
          _preview = preview;
          _after = true;
        });
      }
    } catch (error) {
      if (mounted) {
        setState(
          () =>
              _error = switch (error) {
                StateError(message: 'plan_expired') => 'plan_expired',
                StateError(message: 'no_week') => 'noWeekFits',
                _ => 'planChanged',
              },
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _apply() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final p = context.read<CardioProvider>();
    try {
      if (!_saved) {
        await RunningReplan(p.repository).apply(_preview!);
        _saved = true;
      }
      await p.load();
      if (!mounted) return;
      final programs = context.read<TrainingProgramProvider>();
      await programs.load();
      if (programs.error != null || p.error != null) throw StateError('reload');
      if (mounted) Navigator.pop(context, true);
    } catch (_) {
      if (mounted) {
        setState(() {
          if (!_saved) _preview = null;
          _error = 'planChanged';
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  // All changes go through the same resumable editor as the calendar.
  Future<void> _edit() async {
    final applied = await openPlanSetup(
      context,
      plan: _plan,
      section: 'running',
      refreshRunning: true,
    );
    if (applied && mounted) Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.watch<CardioProvider>();
    final rows =
        _preview == null
            ? <ProgramEntry>[]
            : (_after ? _preview!.after : _preview!.before)
                .map(
                  (o) => ProgramEntry(
                    id: o.id,
                    planId: o.planId,
                    date: o.date,
                    name: o.workout.name,
                    kind: 'running',
                    cardio: o,
                    completed: o.status == 'completed',
                    sessionId: o.sessionId,
                  ),
                )
                .toList();
    final weeks =
        rows
            .map(
              (o) => DateTime(
                o.date.year,
                o.date.month,
                o.date.day - o.date.weekday + 1,
              ),
            )
            .toSet()
            .toList()
          ..sort();
    final locale = Localizations.localeOf(context).toString();
    final dates = _plan.runningDays.map(
      (d) => DateFormat.E(locale).format(DateTime(2024, 1, d)),
    );
    return Scaffold(
      appBar: AppBar(title: Text(context.recording('replan'))),
      bottomNavigationBar: SafeArea(
        minimum: const EdgeInsets.all(16),
        child: FilledButton(
          onPressed:
              _busy
                  ? null
                  : _preview == null
                  ? _calculate
                  : _apply,
          child: Text(
            _saved
                ? context.plan('retry')
                : context.recording(
                  _preview == null ? 'recalculate' : 'applyPlan',
                ),
          ),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(context.recording('futureOnly')),
          const SizedBox(height: 16),
          if (_busy) const LinearProgressIndicator(),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: Text(
                _saved
                    ? context.planning('savedReload')
                    : switch (_error) {
                      'noWeekFits' => context.planning('noWeekFits'),
                      'plan_expired' =>
                        Localizations.localeOf(context).languageCode == 'de'
                            ? 'Dieser Plan ist abgelaufen. Erstelle im Kalender einen Plan mit einem neuen Zeitraum.'
                            : 'This plan has ended. Create a plan with new dates in the calendar.',
                      _ => context.recording(_error!),
                    },
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          if (_preview == null) ...[
            Text(
              context.recording('reviewInputs'),
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 16),
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(context.planning('currentState')),
              subtitle: Text(
                [
                  if (p.profile.level != null)
                    context.planning(p.profile.level!.name),
                  if (p.profile.referenceSeconds != null)
                    '${CardioUnits.distance(p.profile.referenceMeters, p.profile.units)} · ${CardioUnits.clock(p.profile.referenceSeconds!)}',
                  if (p.profile.bestSeconds != null)
                    '${CardioUnits.distance(p.profile.bestMeters, p.profile.units)} · ${CardioUnits.clock(p.profile.bestSeconds!)}',
                  if (p.profile.level == null) context.recording('unknown'),
                ].join('\n'),
              ),
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(context.planning('myGoal')),
              subtitle: Text(
                [
                  if (_plan.runningGoal.isNotEmpty)
                    context.running(_plan.runningGoal),
                  CardioUnits.distance(_plan.targetMeters, p.profile.units),
                  if (_plan.targetSeconds != null)
                    CardioUnits.clock(_plan.targetSeconds!),
                  if (_plan.targetDate != null)
                    DateFormat.yMMMd(locale).format(_plan.targetDate!),
                ].join(' · '),
              ),
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(context.planning('planSchedule')),
              subtitle: Text(dates.join(' · ')),
            ),
            OutlinedButton.icon(
              onPressed: _busy ? null : _edit,
              icon: const Icon(Icons.edit_rounded),
              label: Text(context.plan('edit')),
            ),
          ] else ...[
            for (final warning in _preview!.warnings)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(context.cardio(warning)),
              ),
            SegmentedButton<bool>(
              segments: [
                ButtonSegment(
                  value: false,
                  label: Text(context.recording('before')),
                ),
                ButtonSegment(
                  value: true,
                  label: Text(context.recording('after')),
                ),
              ],
              selected: {_after},
              onSelectionChanged: (s) => setState(() => _after = s.single),
            ),
            const SizedBox(height: 16),
            for (final week in weeks)
              Padding(
                padding: const EdgeInsets.only(bottom: 16),
                child: PlanWeekBlock(
                  monday: week,
                  entries: rows,
                  entryBuilder:
                      (e) => PlanWorkoutTile(
                        entry: e,
                        units: p.profile.units,
                        profile: p.profile,
                        onTap:
                            () => Navigator.push(
                              context,
                              MaterialPageRoute(
                                builder:
                                    (_) => PlannedCardioScreen(
                                      entry: e,
                                      preview: true,
                                      readOnly: true,
                                    ),
                              ),
                            ),
                      ),
                ),
              ),
          ],
        ],
      ),
    );
  }
}
