import 'dart:convert';
import 'package:flutter/material.dart';
import 'history_card.dart';
import 'session_completion.dart';
import '../l10n/cardio_l10n.dart';
import 'package:provider/provider.dart';
import '../models/cardio.dart';
import '../models/cardio_recording.dart';
import '../services/training_completion.dart';
import '../providers/cardio_provider.dart';
import '../screens/cardio_session_screen.dart';
import 'cardio_route_view.dart';

class CardioHistoryCard extends StatefulWidget {
  const CardioHistoryCard({super.key, required this.row});
  final Map<String, Object?> row;
  @override
  State<CardioHistoryCard> createState() => _CardioHistoryCardState();
}

class _CardioHistoryCardState extends State<CardioHistoryCard> {
  late final _route = context.read<CardioProvider>().repository.route(
    widget.row['id'] as String,
  );
  @override
  Widget build(BuildContext context) {
    final snapshot =
        jsonDecode(widget.row['snapshot_json'] as String? ?? '{}')
            as Map<String, dynamic>;
    final original =
        jsonDecode(widget.row['runtime_json'] as String? ?? '{}')
            as Map<String, dynamic>;
    final runtime =
        CardioRecording.preferred(snapshot, original)?.runtime ?? original;
    final units = context.read<CardioProvider>().profile.units;
    // The chosen watch may supply the measurements, never the plan status.
    final partial =
        snapshot['assignedPartial'] == true ||
        TrainingCompletion.interrupted(original);
    final seconds = (runtime['activeSeconds'] as num? ?? 0).toDouble(),
        meters = (runtime['distanceMeters'] as num? ?? 0).toDouble();
    return HistoryCard(
      title: widget.row['name_snapshot'] as String? ?? context.cardio('cardio'),
      date: DateTime.fromMillisecondsSinceEpoch(
        widget.row['started_at_utc'] as int,
      ),
      icon: Icons.directions_run_rounded,
      onTap:
          () => Navigator.push(
            context,
            MaterialPageRoute(
              builder:
                  (_) =>
                      CardioSummaryScreen(runtime: runtime, snapshot: snapshot),
            ),
          ),
      metrics: [
        if (partial) (Icons.timelapse_rounded, context.completion('partial')),
        (Icons.timer_outlined, CardioUnits.clock(seconds)),
        if (meters > 0)
          (Icons.route_rounded, CardioUnits.distance(meters, units)),
        if (meters > 0 && seconds > 0)
          (Icons.speed_rounded, CardioUnits.pace(meters / seconds, units)),
      ],
      footer: FutureBuilder<List<Map<String, dynamic>>>(
        future: _route,
        builder:
            (c, s) =>
                !s.hasData || s.data!.length < 2
                    ? const SizedBox.shrink()
                    : Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: CardioRouteView(samples: s.data!, thumbnail: true),
                    ),
      ),
    );
  }
}
