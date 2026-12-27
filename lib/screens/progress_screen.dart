import 'dart:convert';
import 'package:flutter/material.dart';
import '../models/training_program.dart';
import '../models/exercise.dart';
import '../widgets/session_completion.dart';
import 'strength_session_summary_screen.dart';
import '../widgets/pill_tab_bar.dart';
import '../widgets/cardio_history_card.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../providers/progress_provider.dart';
import '../repositories/session_work.dart';
import '../providers/workout_provider.dart';
import '../models/workout_entry.dart';
import '../models/workout.dart';
import '../models/workout_planning.dart';
import '../widgets/weekly_activity_chart.dart';
import 'workout_entry_detail_screen.dart';
import '../widgets/active_workout_banner.dart';
import '../widgets/trainings_calendar.dart';
import '../widgets/filtered_exercise_progress_chart.dart';
import '../widgets/pinned_chart_card.dart';
import '../widgets/history_card.dart';
import '../l10n/planning_l10n.dart';
import '../providers/exercise_provider.dart';
import '../utils/duration_utils.dart';
import '../providers/active_workout_provider.dart';
import '../widgets/page_heading.dart';

import '../providers/cloud_sync_provider.dart';
import '../l10n/l10n.dart';
import '../l10n/cardio_l10n.dart';
import '../providers/cardio_provider.dart';
import 'cardio_session_screen.dart';
import 'training_plan_screen.dart';
import '../providers/training_program_provider.dart';
import '../widgets/plan_controls.dart';
import '../l10n/plan_l10n.dart';
import 'cardio_history_screen.dart';

class ProgressScreen extends StatefulWidget {
  final VoidCallback? onSwipePastStart;
  final VoidCallback? onSwipePastEnd;
  const ProgressScreen({super.key, this.onSwipePastStart, this.onSwipePastEnd});

  @override
  State<ProgressScreen> createState() => _ProgressScreenState();
}

class _ProgressScreenState extends State<ProgressScreen>
    with TickerProviderStateMixin, AutomaticKeepAliveClientMixin {
  bool _loadedOnce = false;
  ExerciseChartChoice? _mainChart;
  late final TabController _tabController;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_loadedOnce) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        context.read<ProgressProvider>().loadData();
      });
      _loadedOnce = true;
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final loading = context.select<ProgressProvider, bool>((p) => p.isLoading);
    context.select<ProgressProvider, int>((p) => p.revision);
    final provider = context.read<ProgressProvider>();
    final entries = provider.entries;
    final isActive = context.select<ActiveWorkoutProvider, bool>(
      (v) => v.isActive,
    );

    return Scaffold(
      appBar: AppBar(
        title: PageHeading(
          context.l10n.progress,
          help: context.l10n.progressDescription,
        ),
        actions: [
          if (provider.cardioSessions.isNotEmpty)
            IconButton(
              tooltip: context.cardio('history'),
              icon: const Icon(Icons.directions_run_rounded),
              onPressed:
                  () => Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => const CardioHistoryScreen(),
                    ),
                  ),
            ),
        ],
        bottom: PreferredSize(
          preferredSize: Size.fromHeight(
            PillTabBar.heightFor(context) + (isActive ? 56 : 0),
          ),
          child: Column(
            children: [
              if (isActive) const ActiveWorkoutBanner(),
              PillTabBar(
                controller: _tabController,
                height: PillTabBar.heightFor(context),
                labels: [context.l10n.history, context.l10n.insights],
              ),
            ],
          ),
        ),
      ),
      body:
          loading
              ? const Center(child: CircularProgressIndicator())
              : NotificationListener<OverscrollNotification>(
                onNotification: (notification) {
                  if (notification.depth != 0) return false;
                  if (_tabController.index == 0 &&
                      notification.overscroll < 0) {
                    widget.onSwipePastStart?.call();
                    return true;
                  }
                  if (_tabController.index == _tabController.length - 1 &&
                      notification.overscroll > 0) {
                    widget.onSwipePastEnd?.call();
                    return true;
                  }
                  return false;
                },
                child: TabBarView(
                  controller: _tabController,
                  children: [
                    _buildHistoryTab(entries, provider),
                    _buildInsightsTab(entries),
                  ],
                ),
              ),
    );
  }

  Widget _buildHistoryTab(
    List<WorkoutEntry> entries,
    ProgressProvider provider,
  ) {
    final cardio = provider.cardioSessions;
    if (entries.isEmpty && cardio.isEmpty) {
      return ListView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
        children: const [_EmptyState()],
      );
    }

    // Both database results are newest first. Merge the row references once,
    // creating cards and starting route requests only for visible sessions.
    final history = <Object>[];
    int i = 0, j = 0;
    while (i < entries.length || j < cardio.length) {
      if (j == cardio.length ||
          (i < entries.length &&
              entries[i].date.millisecondsSinceEpoch >=
                  (cardio[j]['started_at_utc'] as int))) {
        history.add(entries[i++]);
      } else {
        history.add(cardio[j++]);
      }
    }
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
      itemCount: history.length + 1,
      itemBuilder: (context, index) {
        if (index == 0) {
          return Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Card(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
                child: WeeklyActivityChart(
                  entries: entries,
                  additionalDurations: provider.cardioDurations,
                  title: context.l10n.activity,
                  subtitle: context.l10n.minutesPerDay,
                ),
              ),
            ),
          );
        }
        final row = history[index - 1];
        return Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: switch (row) {
            WorkoutEntry entry => _EntryCard(entry: entry),
            Map<String, Object?> run => CardioHistoryCard(
              key: ValueKey(run['id']),
              row: run,
            ),
            _ => throw StateError('Unknown history entry'),
          },
        );
      },
    );
  }

  Widget _buildInsightsTab(List<WorkoutEntry> entries) {
    final provider = context.read<ProgressProvider>();
    final occurrences = context.select((CardioProvider? p) => p?.occurrences);
    final allExercises = context.watch<ExerciseProvider>().exercises;
    final workouts = context.watch<WorkoutProvider>().workouts;
    final order = context.select<ProgressProvider, List<String>>(
      (p) => p.effectiveInsightsOrder,
    );
    final rec = _findRecommendation(entries, allExercises);
    _mainChart = exerciseChartChoice(allExercises, entries, _mainChart);
    final choice = _mainChart;

    return ReorderableListView.builder(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
      itemCount: order.length,
      proxyDecorator: (child, index, animation) {
        return AnimatedBuilder(
          animation: animation,
          builder: (context, child) {
            final t = Curves.easeInOut.transform(animation.value);
            return Transform.scale(
              scale: 1.0 + 0.02 * t,
              child: Material(
                elevation: 4.0 * t,
                color: Colors.transparent,
                borderRadius: BorderRadius.circular(20),
                child: child,
              ),
            );
          },
          child: child,
        );
      },
      onReorder: (oldIndex, newIndex) {
        provider.reorderInsights(oldIndex, newIndex);
      },
      itemBuilder: (context, index) {
        final item = order[index];

        if (item == 'calendar') {
          return Padding(
            key: const ValueKey('calendar'),
            padding: const EdgeInsets.only(bottom: 10),
            child: Card(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 12, 12, 16),
                child: TrainingsCalendar(
                  entries: entries,
                  revision: provider.revision,
                  cardioSessions: provider.cardioSessions,
                  cardioOccurrences: occurrences ?? const [],
                  plannedWorkouts: workouts,
                  onDayTap:
                      (summary) => _showCalendarDay(summary, workouts, entries),
                ),
              ),
            ),
          );
        }

        if (item == 'recommendation') {
          if (rec == null ||
              provider.isPinned(rec.$1, rec.$2) ||
              (choice?.exerciseId == rec.$1 && choice?.metric == rec.$2)) {
            return SizedBox.shrink(key: const ValueKey('recommendation'));
          }
          return Padding(
            key: const ValueKey('recommendation'),
            padding: const EdgeInsets.only(bottom: 10),
            child: PinnedChartCard(
              isRecommendation: true,
              recommendedExerciseId: rec.$1,
              recommendedMetric: rec.$2,
            ),
          );
        }

        if (item == 'main_chart') {
          return Padding(
            key: const ValueKey('main_chart'),
            padding: const EdgeInsets.only(bottom: 10),
            child: FilteredExerciseProgressChart(
              initial: choice,
              onChanged: (value) => setState(() => _mainChart = value),
            ),
          );
        }

        // pinned:{id}
        if (item.startsWith('pinned:')) {
          final id = item.substring(7);
          final pc = provider.pinnedCharts.where((p) => p.id == id).firstOrNull;
          if (pc == null ||
              (choice?.exerciseId == pc.exerciseId &&
                  choice?.metric == pc.metric &&
                  choice?.range == '6M')) {
            return SizedBox.shrink(key: ValueKey(item));
          }
          return Padding(
            key: ValueKey(item),
            padding: const EdgeInsets.only(bottom: 10),
            child: PinnedChartCard(pinnedChart: pc),
          );
        }

        return SizedBox.shrink(key: ValueKey(item));
      },
    );
  }

  Future<void> _showCalendarDay(
    CalendarDaySummary summary,
    List<Workout> workouts,
    List<WorkoutEntry> entries,
  ) async {
    final store = context.read<TrainingProgramProvider?>();
    final cardio = context.read<CardioProvider?>();
    final provider = context.read<ProgressProvider>();
    final date = summary.date;
    final sessions =
        await store?.repository.weekEntries(
          store.active,
          date,
          DateTime(date.year, date.month, date.day + 1),
        ) ??
        const <ProgramEntry>[];
    if (!mounted) return;
    final pending =
        sessions.where((e) => !e.isFree && !e.completed && !e.partial).toList();
    final planned =
        store == null
            ? workouts
                .where((w) => summary.plannedWorkoutIds.contains(w.id))
                .toList()
            : const <Workout>[];
    final runs =
        provider.cardioSessions
            .where(
              (r) => DateUtils.isSameDay(
                date,
                DateTime.fromMillisecondsSinceEpoch(r['started_at_utc'] as int),
              ),
            )
            .toList();
    final strength =
        entries.where((e) => DateUtils.isSameDay(date, e.date)).toList();
    final completed = sessions.where((e) => e.completed || e.partial).toList();
    final unmatched = {...completed};

    // Never infer identity from workout name/date. The legacy runner uses an
    // integer session id, the plan uses the activity's UUID.
    final activity =
        <
          ({
            String name,
            DateTime time,
            ProgramEntry? plan,
            bool partial,
            WidgetBuilder detail,
            bool run,
          })
        >[];
    for (final r in runs) {
      final match = completed.where((e) => e.sessionId == r['id']).firstOrNull;
      unmatched.remove(match);
      activity.add((
        partial: match?.partial ?? SessionWork.recordedRun(r).partial,
        name: r['name_snapshot'] as String? ?? context.cardio('cardio'),
        time: DateTime.fromMillisecondsSinceEpoch(r['started_at_utc'] as int),
        plan: match,
        run: true,
        detail:
            (_) => CardioSummaryScreen(
              runtime: cardioHistoryRuntime(r),
              snapshot:
                  jsonDecode(r['snapshot_json'] as String? ?? '{}')
                      as Map<String, dynamic>,
            ),
      ));
    }
    final linkedIds =
        strength.map((e) => e.sessionId).whereType<String>().toSet();
    for (final e in strength) {
      final matches = unmatched.where(
        (v) =>
            e.sessionId != null
                ? v.sessionId == e.sessionId
                : !linkedIds.contains(v.sessionId) &&
                    v.workoutId == e.workoutId &&
                    v.strengthTimestamp == e.date.millisecondsSinceEpoch,
      );
      final match = matches.singleOrNull;
      unmatched.remove(match);
      activity.add((
        name:
            match?.name ??
            e.nameSnapshot ??
            workouts.where((w) => w.id == e.workoutId).firstOrNull?.name ??
            context.l10n.workout,
        time: e.date,
        partial: match?.partial ?? e.partial,
        plan: match,
        run: false,
        detail: (_) => WorkoutEntryDetailScreen(entry: e),
      ));
    }
    // A snapshot can outlive its template. Older data without either key
    // must not be duplicated alongside an already visible editable entry.
    for (final e in unmatched) {
      if (e.kind == 'running' ||
          e.sessionId == null ||
          (strength.any((entry) => entry.sessionId == null) &&
              e.strengthTimestamp == null)) {
        continue;
      }
      activity.add((
        name: e.name,
        time: e.date,
        partial: e.partial,
        plan: e,
        run: false,
        detail: (_) => StrengthSessionSummaryScreen(sessionId: e.sessionId!),
      ));
    }
    activity.sort((a, b) => b.time.compareTo(a.time));

    var confirming = false;
    Future<void> confirm(BuildContext sheet, ProgramEntry entry) async {
      if (confirming || store == null) return;
      confirming = true;
      Navigator.pop(sheet);
      try {
        await store.repository.confirmPartial(entry);
        await store.load();
        if (entry.kind == 'running') await cardio?.load();
      } catch (_) {
        if (mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text(context.plan('error'))));
        }
      }
    }

    void open(BuildContext sheet, WidgetBuilder next) {
      Navigator.pop(sheet);
      Navigator.push(context, MaterialPageRoute(builder: next));
    }

    final theme = Theme.of(context);
    final locale = Localizations.localeOf(context).toLanguageTag();
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder:
          (sheet) => SafeArea(
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(sheet).height * .78,
              ),
              child: ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 28),
                children: [
                  Text(
                    DateFormat.yMMMMd(locale).format(date),
                    style: theme.textTheme.titleLarge,
                  ),
                  const SizedBox(height: 16),
                  if (pending.isNotEmpty || planned.isNotEmpty) ...[
                    Text(
                      context.l10n.plannedWorkouts,
                      style: theme.textTheme.titleMedium,
                    ),
                    const SizedBox(height: 8),
                    for (final e in pending)
                      ListTile(
                        leading: Icon(
                          e.kind == 'running'
                              ? Icons.directions_run_rounded
                              : Icons.fitness_center_rounded,
                        ),
                        title: Text(planLabel(context, e.name)),
                        subtitle:
                            e.needsWorkout
                                ? Text(context.plan('assignWorkout'))
                                : null,
                        trailing: const Icon(Icons.chevron_right_rounded),
                        onTap:
                            () => open(
                              sheet,
                              (_) => TrainingPlanScreen(initialDate: date),
                            ),
                      ),
                    for (final w in planned) ListTile(title: Text(w.name)),
                    const SizedBox(height: 12),
                  ] else if (activity.isEmpty)
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Text(context.l10n.noWorkoutPlanned),
                      ),
                    ),
                  if (activity.isNotEmpty) ...[
                    Text(
                      context.l10n.history,
                      style: theme.textTheme.titleMedium,
                    ),
                    const SizedBox(height: 8),
                    for (final row in activity)
                      Card(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            ListTile(
                              leading: Icon(
                                row.run
                                    ? Icons.directions_run_rounded
                                    : Icons.fitness_center_rounded,
                              ),
                              title: Text(row.name),
                              subtitle: Text(
                                [
                                  if (row.time.hour != 0 ||
                                      row.time.minute != 0)
                                    DateFormat.Hm(locale).format(row.time),
                                  if (row.plan?.isFree == true)
                                    context.completion('free'),
                                  if (row.partial)
                                    context.completion('partial'),
                                  if (row.plan?.partial == true &&
                                      row.plan?.progress != null)
                                    NumberFormat.percentPattern(
                                      locale,
                                    ).format(row.plan!.progress),
                                ].join(' · '),
                              ),
                              trailing: const Icon(Icons.chevron_right_rounded),
                              onTap: () => open(sheet, row.detail),
                            ),
                            if (row.plan case final entry?
                                when !entry.completed &&
                                    entry.partial &&
                                    !entry.isFree)
                              Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  16,
                                  0,
                                  16,
                                  12,
                                ),
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    Text(
                                      context.completion('confirmHint'),
                                      style: theme.textTheme.bodySmall,
                                    ),
                                    const SizedBox(height: 8),
                                    OutlinedButton(
                                      onPressed: () => confirm(sheet, entry),
                                      child: Text(
                                        context.completion('confirm'),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                          ],
                        ),
                      ),
                  ],
                ],
              ),
            ),
          ),
    );
  }

  /// Findet die meisttrainierte Übung + passende Kombimetrik.
  (String, String)? _findRecommendation(
    List<WorkoutEntry> entries,
    List<Exercise> exercises,
  ) {
    if (entries.isEmpty || exercises.isEmpty) return null;

    // Zähle Einträge pro Übung
    final counts = <String, int>{};
    for (final entry in entries) {
      for (final exId in entry.results.keys) {
        counts[exId] = (counts[exId] ?? 0) + 1;
      }
    }
    if (counts.isEmpty) return null;

    // Sortiere nach Häufigkeit
    final sorted =
        counts.entries.toList()..sort((a, b) => b.value.compareTo(a.value));

    final topExId = sorted.first.key;
    final exercise = exercises.where((ex) => ex.id == topExId).firstOrNull;
    if (exercise == null) return null;
    final metric = chartMetrics(exercise).firstOrNull;
    if (metric == null) return null;
    return (topExId, metric);
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 24, 16, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 72,
              height: 72,
              decoration: BoxDecoration(
                color: scheme.primaryContainer,
                borderRadius: BorderRadius.circular(20),
              ),
              child: Icon(
                Icons.show_chart,
                size: 32,
                color: scheme.onPrimaryContainer,
              ),
            ),
            const SizedBox(height: 12),
            Text(
              context.l10n.noEntries,
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 8),
            Text(
              context.planning('emptyProgressHint'),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }
}

class _EntryCard extends StatelessWidget {
  final WorkoutEntry entry;
  const _EntryCard({required this.entry});

  @override
  Widget build(BuildContext context) {
    final workoutName =
        entry.nameSnapshot ??
        context.select<WorkoutProvider, String?>(
          (provider) =>
              provider.workouts
                  .where((w) => w.id == entry.workoutId)
                  .firstOrNull
                  ?.name,
        ) ??
        context.l10n.workout;
    // Gesamtsätze (aggregiert über Exercises)
    int totalSets = 0;
    entry.results.forEach((_, v) {
      final sets = v['sets'];
      if (sets is int) totalSets += sets;
      if (sets is String) {
        final s = int.tryParse(sets);
        if (s != null) totalSets += s;
      }
    });
    final sessionDuration = entry.durationSeconds;

    return HistoryCard(
      icon: Icons.fitness_center_rounded,
      title: workoutName,
      date: entry.date,
      onTap:
          () => Navigator.of(context).push(
            MaterialPageRoute(
              builder: (_) => WorkoutEntryDetailScreen(entry: entry),
            ),
          ),
      onLongPress: () => _confirmDelete(context),
      metrics: [
        if (entry.partial)
          (Icons.timelapse_rounded, context.completion('partial')),
        if (totalSets > 0)
          (Icons.layers_rounded, context.l10n.setsCount(totalSets)),
        if (sessionDuration != null && sessionDuration > 0)
          (Icons.timer_outlined, localizedDuration(context, sessionDuration)),
      ],
    );
  }

  void _confirmDelete(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder:
          (ctx) => AlertDialog(
            title: Text(context.l10n.deleteEntry),
            content: Text(context.l10n.deleteEntryDescription),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(false),
                child: Text(context.l10n.cancel),
              ),
              FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: const Color(0xFFD32F2F),
                  foregroundColor: Colors.white,
                ),
                onPressed: () => Navigator.of(ctx).pop(true),
                child: Text(context.l10n.delete),
              ),
            ],
          ),
    );

    if (confirmed != true || !context.mounted) return;
    await context.read<ProgressProvider>().deleteEntry(entry);
    if (!context.mounted) return;
    try {
      context.read<CloudSyncProvider>().scheduleBackupSoon();
    } catch (_) {}
  }
}
