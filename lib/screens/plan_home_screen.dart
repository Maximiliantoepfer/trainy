import '../widgets/motivational_quote_card.dart';
import 'settings_screen.dart';
import '../l10n/planning_l10n.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../l10n/plan_l10n.dart';
import '../providers/training_program_provider.dart';
import '../providers/active_workout_provider.dart';
import '../providers/cardio_provider.dart';
import '../providers/progress_provider.dart';
import '../widgets/active_workout_banner.dart';
import '../widgets/page_heading.dart';
import '../widgets/trainy_icon.dart';
import 'training_plan_screen.dart';
import 'training_library_screen.dart';
import 'cardio_session_screen.dart';
import '../widgets/running_recommendation_card.dart';

class PlanHomeScreen extends StatefulWidget {
  const PlanHomeScreen({
    super.key,
    this.todayOverride,
    this.onOpenCalendar,
    this.onFreeSession,
  });
  final ValueChanged<DateTime>? onOpenCalendar;
  final VoidCallback? onFreeSession;
  final DateTime? todayOverride;
  @override
  State<PlanHomeScreen> createState() => _PlanHomeScreenState();
}

class _PlanHomeScreenState extends State<PlanHomeScreen>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;
  late DateTime _date = DateUtils.dateOnly(
    widget.todayOverride ?? DateTime.now(),
  );
  void _openCalendar() {
    final open = widget.onOpenCalendar;
    if (open != null) {
      open(_date);
      return;
    }
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => TrainingPlanScreen(initialDate: _date)),
    );
  }

  void _freeSession() {
    final open = widget.onFreeSession;
    if (open != null) {
      open();
      return;
    }
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const TrainingLibraryScreen()),
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final state = context.watch<TrainingProgramProvider>();
    final active = context.select<ActiveWorkoutProvider, bool>(
      (p) => p.isActive,
    );
    context.select<CardioProvider, Object>(
      (p) => (p.revision, p.active, p.runtime?['name'], p.history.isNotEmpty),
    );
    final cardio = context.read<CardioProvider>();
    final progress = context.watch<ProgressProvider>();
    final hasActivity = progress.hasActivity || cardio.history.isNotEmpty;
    final gutter = ((MediaQuery.sizeOf(context).width - 7 * 48) / 2).clamp(
      12.0,
      20.0,
    );
    return Scaffold(
      appBar: AppBar(
        title: PageHeading('Trainy', help: context.planning('homeHelp')),
        actions: [
          IconButton(
            tooltip: context.planning('profile'),
            icon: const Icon(Icons.account_circle_rounded, size: 25),
            onPressed:
                () => Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const SettingsScreen()),
                ),
          ),
          IconButton(
            tooltip: context.plan('calendar'),
            icon: const TrainyIcon(TrainySymbol.plan, size: 23),
            onPressed: _openCalendar,
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () async {
          await state.load();
          await cardio.load();
        },
        child: ListView(
          padding: EdgeInsets.fromLTRB(gutter, 8, gutter, 32),
          children: [
            if (active || cardio.active)
              Column(
                children: [
                  if (active) ...[
                    const ActiveWorkoutBanner(),
                    const SizedBox(height: 16),
                  ],
                  if (cardio.active) ...[
                    Card(
                      child: ListTile(
                        leading: const Icon(Icons.play_circle_outline),
                        title: Text(context.plan('continueWorkout')),
                        subtitle: Text(
                          cardio.runtime?['name'] as String? ?? '',
                        ),
                        onTap:
                            () => Navigator.push(
                              context,
                              MaterialPageRoute(
                                builder: (_) => const CardioSessionScreen(),
                              ),
                            ),
                      ),
                    ),
                    const SizedBox(height: 16),
                  ],
                ],
              ),
            if (state.active == null) ...[
              TrainingPlanCard(onOpenCalendar: _openCalendar),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                icon: const TrainyIcon(TrainySymbol.training, size: 21),
                onPressed: _freeSession,
                label: Text(context.planning('freeSession')),
              ),
              if (hasActivity) const SizedBox(height: 16),
            ],
            if (state.active != null || hasActivity)
              PlanWeekView(
                revision: (
                  progress.revision,
                  Object.hash(cardio.revision, active, cardio.active),
                ),
                program: state.active,
                date: _date,
                todayOverride: widget.todayOverride,
                onDateChanged: (d) => setState(() => _date = d),
                onOpenCalendar: _openCalendar,
                todayFirst: true,
              ),
            if (state.active != null) ...[
              const SizedBox(height: 16),
              TrainingPlanCard(
                onOpenCalendar: _openCalendar,
                onFreeSession: _freeSession,
              ),
            ],
            const RunningRecommendationCard(showFeedback: true),
            if (state.active != null) ...[
              const SizedBox(height: 16),
              MotivationalQuoteCard(date: widget.todayOverride),
            ],
          ],
        ),
      ),
    );
  }
}
