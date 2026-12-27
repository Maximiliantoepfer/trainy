import 'package:flutter/material.dart';
import 'package:confetti/confetti.dart';

import '../utils/duration_utils.dart';
import '../l10n/l10n.dart';
import '../widgets/session_assignment.dart';
import '../widgets/session_completion.dart';

class WorkoutSuccessScreen extends StatefulWidget {
  final String workoutName;
  final String? activityId;
  final bool partial;
  final int workSets, plannedSets;
  final int durationSeconds;
  final int exerciseCount;
  final int totalSets;
  final Future<void> Function()? finalizeLocally;

  const WorkoutSuccessScreen({
    super.key,
    required this.workoutName,
    required this.durationSeconds,
    required this.exerciseCount,
    required this.totalSets,
    this.finalizeLocally,
    this.activityId,
    this.partial = false,
    this.plannedSets = 0,
    this.workSets = 0,
  });

  @override
  State<WorkoutSuccessScreen> createState() => _WorkoutSuccessScreenState();
}

class _WorkoutSuccessScreenState extends State<WorkoutSuccessScreen> {
  final _confettiController = ConfettiController(
    duration: const Duration(seconds: 3),
  );
  bool _isFinalizing = false;
  bool _saved = false;
  bool _saveFailed = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _finalize());
  }

  Future<void> _finalize() async {
    if (!mounted || _isFinalizing || _saved) return;
    setState(() {
      _isFinalizing = true;
      _saveFailed = false;
    });
    try {
      await widget.finalizeLocally?.call();
      if (!mounted) return;
      setState(() => _saved = true);
      if (!MediaQuery.disableAnimationsOf(context)) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _confettiController.play();
        });
      }
    } catch (_) {
      if (mounted) setState(() => _saveFailed = true);
    } finally {
      _isFinalizing = false;
    }
  }

  @override
  void dispose() {
    _confettiController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return PopScope(
      canPop: _saved || _saveFailed,
      child: Scaffold(
        body: Stack(
          children: [
            SafeArea(
              child: Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (!_saved) ...[
                        Text(
                          widget.workoutName,
                          style: textTheme.titleLarge,
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 16),
                        if (_saveFailed) ...[
                          Text(
                            context.l10n.workoutSaveFailed,
                            key: const ValueKey('workoutSaveError'),
                            style: TextStyle(color: scheme.error),
                            textAlign: TextAlign.center,
                          ),
                          const SizedBox(height: 16),
                          FilledButton.icon(
                            onPressed: _finalize,
                            icon: const Icon(Icons.refresh),
                            label: Text(context.l10n.retry),
                          ),
                        ] else ...[
                          const LinearProgressIndicator(),
                          const SizedBox(height: 16),
                          Text(
                            context.l10n.finishingLocally,
                            textAlign: TextAlign.center,
                          ),
                        ],
                      ] else ...[
                        CircleAvatar(
                          radius: 48,
                          backgroundColor: scheme.tertiary.withValues(
                            alpha: .15,
                          ),
                          child: Icon(
                            Icons.check_rounded,
                            size: 48,
                            color: scheme.tertiary,
                          ),
                        ),
                        const SizedBox(height: 24),
                        Text(
                          widget.partial
                              ? context.completion('partial')
                              : context.l10n.workoutCompleted,
                          style: textTheme.headlineSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 8),
                        Text(
                          widget.workoutName,
                          style: textTheme.bodyLarge?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 24),
                        Wrap(
                          spacing: 12,
                          runSpacing: 12,
                          alignment: WrapAlignment.center,
                          children: [
                            _StatChip(
                              icon: Icon(
                                Icons.timer_outlined,
                                size: 16,
                                color: scheme.onSurfaceVariant,
                              ),
                              label: localizedDuration(
                                context,
                                widget.durationSeconds,
                              ),
                            ),
                            _StatChip(
                              icon: Icon(
                                Icons.fitness_center,
                                size: 16,
                                color: scheme.onSurfaceVariant,
                              ),
                              label: context.l10n.exercisesCount(
                                widget.exerciseCount,
                              ),
                            ),
                            if (widget.totalSets > 0)
                              _StatChip(
                                icon: Icon(
                                  Icons.layers_rounded,
                                  size: 16,
                                  color: scheme.onSurfaceVariant,
                                ),
                                label:
                                    widget.plannedSets > 0
                                        ? '${widget.workSets}/${context.l10n.setsCount(widget.plannedSets)}'
                                        : context.l10n.setsCount(
                                          widget.totalSets,
                                        ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 24),
                        Text(
                          context.l10n.savedLocally,
                          textAlign: TextAlign.center,
                        ),
                        if (widget.activityId != null)
                          SessionAssignment(sessionId: widget.activityId!),
                        const SizedBox(height: 24),
                        SizedBox(
                          width: double.infinity,
                          child: FilledButton(
                            onPressed: () => Navigator.of(context).pop(),
                            child: Text(context.l10n.done),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
            if (_saved && !MediaQuery.disableAnimationsOf(context))
              Align(
                alignment: Alignment.topCenter,
                child: ConfettiWidget(
                  confettiController: _confettiController,
                  blastDirectionality: BlastDirectionality.explosive,
                  numberOfParticles: 30,
                  maxBlastForce: 20,
                  minBlastForce: 8,
                  gravity: .2,
                  colors: [
                    scheme.primary,
                    scheme.tertiary,
                    const Color(0xFFFF6D00),
                    scheme.secondary,
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _StatChip extends StatelessWidget {
  final Widget icon;
  final String label;
  const _StatChip({required this.icon, required this.label});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          icon,
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              label,
              style: Theme.of(context).textTheme.labelMedium?.copyWith(
                color: scheme.onSurfaceVariant,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
