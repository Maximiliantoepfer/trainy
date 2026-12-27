import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../models/training_program.dart';
import '../models/cardio.dart';
import '../services/training_completion.dart';
import '../providers/cardio_provider.dart';
import '../providers/training_program_provider.dart';
import 'plan_controls.dart';
import 'session_completion.dart';

/// Shown only after a successful save. Leaving this screen is always safe.
class SessionAssignment extends StatefulWidget {
  const SessionAssignment({super.key, required this.sessionId});
  final String sessionId;

  @override
  State<SessionAssignment> createState() => _SessionAssignmentState();
}

class _SessionAssignmentState extends State<SessionAssignment>
    with AutomaticKeepAliveClientMixin {
  // A dismissed suggestion must stay dismissed when scrolling to feedback.
  @override
  bool get wantKeepAlive => true;

  List<ProgramEntry> _options = const [];
  String? _message;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final store = context.read<TrainingProgramProvider?>();
    if (store == null || store.active == null) return;
    try {
      final entries = await store.repository.matchingAppointments(
        widget.sessionId,
      );
      if (mounted) setState(() => _options = entries);
    } catch (error) {
      debugPrint('Appointment suggestions unavailable: $error');
    }
  }

  Future<void> _link(ProgramEntry entry) async {
    if (_saving) return;
    setState(() => _saving = true);
    final plans = context.read<TrainingProgramProvider>();
    final runs = context.read<CardioProvider?>();
    try {
      await plans.repository.assignSession(widget.sessionId, entry);
    } catch (_) {
      if (mounted) setState(() => _message = 'failed');
      return;
    }
    if (mounted) setState(() => _message = 'assigned');
    await plans.load();
    if (entry.cardio != null) await runs?.load();
  }

  String _description(ProgramEntry entry, int index, DateFormat dates) {
    final workout = entry.cardio?.workout;
    final work = workout == null ? null : TrainingCompletion.workSteps(workout);
    final units =
        context.read<CardioProvider?>()?.profile.units ?? DistanceSystem.metric;
    final total = work?.fold<double>(0, (sum, step) => sum + step.amount);
    return [
      if (_options.length > 1) '${index + 1}/${_options.length}',
      dates.format(entry.date),
      planLabel(context, entry.name),
      if (work != null &&
          total != null &&
          work.every((s) => s.goal == work.first.goal))
        work.first.goal == StepGoal.time
            ? CardioUnits.clock(total)
            : CardioUnits.distance(
              total,
              units,
              locale: Localizations.localeOf(context).toString(),
            ),
    ].join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    if (_message != null) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Text(context.completion(_message!), textAlign: TextAlign.center),
      );
    }
    if (_options.isEmpty) return const SizedBox.shrink();
    final dates = DateFormat.yMMMEd(Localizations.localeOf(context).toString());
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              context.completion('prompt'),
              style: Theme.of(context).textTheme.titleMedium,
            ),
            for (final (index, e) in _options.indexed) ...[
              const SizedBox(height: 12),
              Text(_description(e, index, dates)),
              const SizedBox(height: 6),
              FilledButton.tonal(
                onPressed: _saving ? null : () => _link(e),
                child: Text(context.completion('link')),
              ),
            ],
            TextButton(
              onPressed:
                  _saving ? null : () => setState(() => _options = const []),
              child: Text(context.completion('skip')),
            ),
          ],
        ),
      ),
    );
  }
}
