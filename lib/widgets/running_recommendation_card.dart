import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../l10n/cardio_l10n.dart';
import '../models/cardio.dart';
import '../providers/cardio_provider.dart';
import '../screens/cardio_screen.dart';
import '../screens/cardio_session_screen.dart';

class RunningRecommendationCard extends StatelessWidget {
  const RunningRecommendationCard({super.key, this.showFeedback = false});
  final bool showFeedback;
  @override
  Widget build(BuildContext context) {
    context.select<CardioProvider, Object>(
      (p) => (
        p.revision,
        p.automaticAdjustment,
        p.recommendation,
        p.recommendationError,
        p.profile.units,
      ),
    );
    final p = context.read<CardioProvider>();
    final applied = p.automaticAdjustment;
    if (applied != null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _AutomaticAdjustmentCard(change: applied),
          _suggestion(context, p),
        ],
      );
    }
    return _suggestion(context, p);
  }

  Widget _suggestion(BuildContext context, CardioProvider p) {
    final recommendation = p.recommendation;
    Map<String, Object?>? feedbackRun;
    if (showFeedback && recommendation == null) {
      final now = DateTime.now();
      for (final row in p.history) {
        final date = DateTime.fromMillisecondsSinceEpoch(
          row['started_at_utc'] as int,
        );
        // The repository returns sessions newest first. Skip older payloads.
        if (now.difference(date).inDays > 28) break;
        final r = cardioHistoryRuntime(row);
        final s = jsonDecode(row['snapshot_json'] as String) as Map;
        final feedback = s['feedback'] as Map?;
        if (r['sport'] == 'running' &&
            (feedback == null ||
                feedback['recovery'] == null ||
                (s['health'] != null && feedback['continuous'] == null))) {
          feedbackRun = row;
          break;
        }
      }
    }
    if (recommendation == null &&
        feedbackRun == null &&
        p.recommendationError == null) {
      return const SizedBox.shrink();
    }
    final row = feedbackRun;
    final isError = p.recommendationError != null && recommendation == null;
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: Card(
        margin: EdgeInsets.zero,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(Icons.auto_graph_outlined, size: 22),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      context.forecast(
                        recommendation != null
                            ? 'recommendation'
                            : isError
                            ? 'unavailable'
                            : 'feedback',
                      ),
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              if (recommendation != null)
                Text(
                  recommendation.reason == 'structure'
                      ? context.forecast('structure')
                      : context.running(recommendation.reason),
                )
              else if (!isError)
                Text(context.forecast('feedbackHint')),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.tonal(
                    onPressed: () async {
                      if (recommendation != null) {
                        await CardioScreen.showAdaptation(context, p);
                      } else if (isError) {
                        await p.refreshRecommendations();
                      } else if (row != null) {
                        await Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder:
                                (_) => CardioSummaryScreen(
                                  runtime: cardioHistoryRuntime(row),
                                  snapshot:
                                      jsonDecode(row['snapshot_json'] as String)
                                          as Map<String, dynamic>,
                                ),
                          ),
                        );
                      }
                    },
                    child: Text(
                      context.forecast(
                        recommendation != null
                            ? 'review'
                            : isError
                            ? 'retry'
                            : 'feedback',
                      ),
                    ),
                  ),
                  if (recommendation != null)
                    TextButton(
                      onPressed: () async {
                        try {
                          await p.repository.dismissAdaptation(recommendation);
                          await p.load();
                        } catch (_) {
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(content: Text(context.cardio('error'))),
                            );
                          }
                        }
                      },
                      child: Text(context.forecast('later')),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _AutomaticAdjustmentCard extends StatelessWidget {
  const _AutomaticAdjustmentCard({required this.change});
  final Map<String, dynamic> change;

  @override
  Widget build(BuildContext context) {
    final provider = context.read<CardioProvider>();
    final de = Localizations.localeOf(context).languageCode == 'de';
    final updates = change['changes'] as Map;
    final id = updates.keys.first;
    final date = DateTime.parse(change['dates'][id] as String);
    final before = CardioWorkout.fromJson(
      jsonDecode(change['originals'][id] as String) as Map<String, dynamic>,
    );
    final after = CardioWorkout.fromJson(
      Map<String, dynamic>.from(updates[id] as Map),
    );
    final reason = change['reason'] as String;
    String value(CardioWorkout workout) =>
        reason == 'easyPaceEvidence'
            ? CardioUnits.pace(
              workout.steps.single.maxSpeed,
              provider.profile.units,
            )
            : '${CardioUnits.clock(workout.steps.single.amount)} min';
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: Card(
        margin: EdgeInsets.zero,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                de ? 'Automatisch angepasst' : 'Automatically adjusted',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 8),
              Text(
                '${MaterialLocalizations.of(context).formatMediumDate(date)} · '
                '${value(before)} → ${value(after)}',
              ),
              Text(
                reason == 'reduceLoad'
                    ? (de
                        ? 'Kürzer, weil du dich noch nicht erholt hast.'
                        : 'Shorter because you reported poor recovery.')
                    : context.running(reason),
              ),
              TextButton.icon(
                icon: const Icon(Icons.undo),
                label: Text(de ? 'Rückgängig' : 'Undo'),
                onPressed: () async {
                  try {
                    await provider.repository.undoAutomaticAdaptation(
                      change['evidenceKey'] as String,
                    );
                    await provider.load();
                  } catch (_) {
                    if (!context.mounted) return;
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(
                          de
                              ? 'Rücknahme nicht möglich. Prüfe, ob das Training schon geändert oder gestartet wurde.'
                              : 'Cannot undo. Check whether the session was changed or started.',
                        ),
                      ),
                    );
                  }
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}
