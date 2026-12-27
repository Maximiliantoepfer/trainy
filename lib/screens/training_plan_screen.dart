import '../widgets/plan_drag_target.dart';
import '../widgets/page_heading.dart';
import '../widgets/plan_move_sheet.dart';
import '../repositories/cardio_repository.dart';
import '../l10n/strength_l10n.dart';
import 'package:flutter/material.dart';
import '../widgets/plan_week_block.dart';
import '../l10n/planning_l10n.dart';
import '../services/profile_readiness.dart';
import '../services/cardio_training.dart';
import '../providers/training_profile_provider.dart';
import 'user_training_profile_screen.dart';
import 'cardio_profile_screen.dart';
import 'strength_profile_screen.dart';
import '../models/plan_profile_draft.dart';
import '../widgets/plan_transfer.dart';
import 'dart:convert';
import '../providers/progress_provider.dart';
import '../widgets/session_completion.dart';
import '../widgets/week_activity_card.dart';
import '../widgets/trainy_icon.dart';
import '../services/plan_horizon.dart';
import 'strength_session_summary_screen.dart';
import 'strength_split_screen.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import '../l10n/plan_l10n.dart';
import '../l10n/cardio_l10n.dart';
import '../models/training_program.dart';
import '../models/cardio.dart';
import '../providers/training_program_provider.dart';
import '../providers/cardio_provider.dart';
import '../providers/workout_provider.dart';
import '../widgets/plan_controls.dart';
import 'training_plan_setup_screen.dart';
import 'training_library_screen.dart';
import 'workout_detail_screen.dart';
import 'cardio_session_screen.dart';
import '../services/running_workout_edit.dart';
import 'cardio_editor_screen.dart';
import 'running_workout_picker.dart';
import '../widgets/running_recommendation_card.dart';
import '../widgets/running_forecast_view.dart';
import 'running_replan_screen.dart';

Future<bool> openPlanSetup(
  BuildContext context, {
  TrainingProgram? plan,
  String? section,
  bool startFresh = false,
  bool resume = false,
  bool refreshRunning = false,
  ValueChanged<DateTime>? onApplied,
}) async {
  final state = context.read<TrainingProgramProvider>();
  final key = 'plan:${plan?.id ?? 'new'}${section == null ? '' : ':$section'}';
  // A second tap can still be waiting on SQLite when the first one pushes
  // the editor or opens a confirmation dialog.
  final origin = ModalRoute.of(context);
  String? reviewedRevision;
  if (!startFresh) {
    final Map<String, dynamic>? draft;
    try {
      draft = await state.repository.draft(key);
      if (!context.mounted || origin?.isCurrent == false) return false;
      if (draft != null) {
        final id = plan?.id ?? (draft['program'] as Map?)?['id'] as String?;
        final baseline = draft['revision'] as String?;
        if (id != null && baseline != null) {
          final current = await state.repository.revision(id);
          if (baseline != current) reviewedRevision = current;
        }
      }
    } catch (_) {
      if (context.mounted && origin?.isCurrent != false) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(context.plan('error'))));
      }
      return false;
    }
    if (!context.mounted || origin?.isCurrent == false) return false;
    if (draft != null) {
      if (reviewedRevision != null &&
          !await TrainingPlanSetupScreen.confirmReview(context)) {
        return false;
      }
      if (!context.mounted) return false;
      // Stale drafts are reconciled inside the editor, including direct entry
      // from onboarding. Never discard them just to refresh the calendar.
      if (!resume && reviewedRevision == null) {
        final sports = draft['sports'] as List? ?? [];
        final fresh = await showDialog<bool>(
          context: context,
          builder:
              (c) => AlertDialog(
                title: Text(c.planning('resumeProgram')),
                scrollable: true,
                content: Text(
                  [
                    for (final sport in sports) c.planning(sport as String),
                  ].join(' · '),
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(c, true),
                    child: Text(c.planning('discardPlanDraft')),
                  ),
                  FilledButton(
                    onPressed: () => Navigator.pop(c, false),
                    child: Text(c.planning('resumeProgram')),
                  ),
                ],
              ),
        );
        if (!context.mounted || fresh == null) return false;
        startFresh = fresh;
      }
    }
  }
  if (startFresh) {
    try {
      await state.repository.clearDraft(key);
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(context.planning('savingError'))),
        );
      }
      return false;
    }
  }
  if (!context.mounted || origin?.isCurrent == false) return false;
  final changed = await Navigator.push<bool>(
    context,
    MaterialPageRoute(
      builder:
          (_) => TrainingPlanSetupScreen(
            existing: plan,
            reviewedRevision: reviewedRevision,
            initialSection: section,
            startFresh: startFresh,
            refreshRunning: refreshRunning,
            onApplied: onApplied,
          ),
    ),
  );
  // Successful saves already refresh and verify the active plan before pop.
  // Closing an unfinished draft still needs to refresh the resume action.
  if (context.mounted && changed != true) await state.load();
  return changed == true;
}

class TrainingPlanCard extends StatelessWidget {
  const TrainingPlanCard({super.key, this.onOpenCalendar, this.onFreeSession});
  final VoidCallback? onOpenCalendar;
  final VoidCallback? onFreeSession;
  @override
  Widget build(BuildContext context) {
    final state = context.watch<TrainingProgramProvider>();
    final p = state.active;
    if (state.error != null) return PlanError('error', onRetry: state.load);
    if (!state.loaded) return const SizedBox.shrink();
    if (p == null && state.plans.isNotEmpty) {
      return Card(
        child: ListTile(
          leading: const TrainyIcon(TrainySymbol.plan),
          title: Text(context.plan('choosePlan')),
          subtitle: Text(context.plan('choosePlanHint')),
          trailing: const Icon(Icons.chevron_right),
          onTap:
              onOpenCalendar ??
              () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const TrainingPlanScreen()),
              ),
        ),
      );
    }
    if (p != null) {
      return Card(
        child: Column(
          children: [
            ListTile(
              leading: const TrainyIcon(TrainySymbol.plan),
              title: Text(
                p.name,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              subtitle: Text(
                [
                  if (p.currentSlots.any((s) => s.kind == 'strength') &&
                      p.strengthGoal.isNotEmpty)
                    planLabel(context, p.strengthGoal),
                  if (p.hasRunning &&
                      p.strengthSettings['manualRunning'] != true &&
                      p.runningGoal.isNotEmpty)
                    planLabel(context, p.runningGoal),
                  if (p.strengthSettings['manualRunning'] == true)
                    context.planning('manualRuns')
                  else
                    '${p.days.length} ${context.cardio('days')}',
                ].where((s) => s.trim().isNotEmpty).join(' · '),
              ),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap:
                  onOpenCalendar ??
                  () => Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => const TrainingPlanScreen(),
                    ),
                  ),
            ),
            if (onFreeSession != null) ...[
              const Divider(height: 1, indent: 56, endIndent: 16),
              ListTile(
                leading: const TrainyIcon(TrainySymbol.training),
                title: Text(
                  context.planning('freeSession'),
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: onFreeSession,
              ),
            ],
          ],
        ),
      );
    }
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: IconTheme.merge(
                data: IconThemeData(
                  color: Theme.of(context).colorScheme.onPrimaryContainer,
                ),
                child: const TrainyIcon(TrainySymbol.plan, size: 40),
              ),
            ),
            const SizedBox(height: 20),
            Text(
              context.plan('planIntro'),
              style: Theme.of(context).textTheme.headlineSmall,
            ),
            const SizedBox(height: 8),
            Text(context.plan('planHint')),
            const SizedBox(height: 24),
            FilledButton(
              onPressed:
                  () => openPlanSetup(
                    context,
                    resume: state.pendingDraft != null,
                  ),
              child: Text(
                state.pendingDraft == null
                    ? context.plan('createPlan')
                    : context.planning('resumeProgram'),
              ),
            ),
            if (state.pendingDraft != null)
              TextButton(
                onPressed: () => openPlanSetup(context, startFresh: true),
                child: Text(context.planning('discardPlanDraft')),
              ),
          ],
        ),
      ),
    );
  }
}

class TrainingPlanScreen extends StatefulWidget {
  const TrainingPlanScreen({super.key, this.initialDate});
  final DateTime? initialDate;
  @override
  State<TrainingPlanScreen> createState() => _TrainingPlanScreenState();
}

class _TrainingPlanScreenState extends State<TrainingPlanScreen>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;
  final _scroll = ScrollController();
  final _weekKeys = <String, GlobalKey>{};
  GlobalKey? _anchor;
  double? _anchorY;
  final _loadingEarlier = <String>{};
  bool _awayFromTop = false;
  String _filter = 'allSports';
  int _weeks = 4, _backWeeks = 0;
  late DateTime _date = DateUtils.dateOnly(
    widget.initialDate ?? DateTime.now(),
  );
  @override
  void initState() {
    super.initState();
    _scroll.addListener(() {
      final away = _scroll.offset > 200;
      if (away != _awayFromTop && mounted) setState(() => _awayFromTop = away);
    });
  }

  void _restoreAnchor(String date) {
    if (_anchor == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final box = _anchor?.currentContext?.findRenderObject();
      if (box is RenderBox && _anchorY != null) {
        final delta = box.localToGlobal(Offset.zero).dy - _anchorY!;
        _scroll.jumpTo(
          (_scroll.offset + delta).clamp(0, _scroll.position.maxScrollExtent),
        );
      }
      _loadingEarlier.remove(date);
      if (_loadingEarlier.isEmpty) {
        _anchor = null;
        _anchorY = null;
      }
    });
  }

  void _earlier() {
    final date = dateKey(_weekStart(-_backWeeks));
    _anchor = _weekKeys[date];
    final box = _anchor?.currentContext?.findRenderObject();
    _anchorY = box is RenderBox ? box.localToGlobal(Offset.zero).dy : null;
    _loadingEarlier.addAll(
      List.generate(4, (i) => dateKey(_weekStart(-_backWeeks - i - 1))),
    );
    setState(() => _backWeeks += 4);
  }

  Future<void> _jump({DateTime? target}) async {
    final chosen =
        target ??
        await showDatePicker(
          context: context,
          initialDate: _date,
          firstDate: DateTime(2000),
          lastDate: DateTime(2100),
        );
    if (chosen == null || !mounted) return;
    setState(() {
      _date = DateUtils.dateOnly(chosen);
      _backWeeks = 0;
      _weeks = 4;
      _anchor = null;
      _loadingEarlier.clear();
    });
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  bool _activating = false;
  Future<void> _activateSaved(TrainingProgram saved) async {
    final programs = context.read<TrainingProgramProvider>();
    final cardio = context.read<CardioProvider>();
    final equipment = context.read<TrainingProfileProvider>();
    final repo = programs.repository;
    final revision = await repo.revision(saved.id);
    final key = 'activate:${saved.id}';
    final prior = await repo.draft(key);
    late final PlanProfileDraft draft;
    draft = PlanProfileDraft(
      () => repo.saveDraft(key, {
        'revision': revision,
        'profiles': draft.toJson(),
      }),
    );
    if (prior != null &&
        prior['revision'] == revision &&
        prior['profiles'] is Map) {
      draft.restore(Map<String, dynamic>.from(prior['profiles']));
    }
    if (!mounted) return;
    final resuming = programs.active == null && saved.status == 'archived';
    if (saved.currentSlots.any(
          (s) => s.kind == 'strength' && (s.workoutId == null || resuming),
        ) &&
        ProfileReadiness.strength(
          draft.user ?? await repo.userProfile(),
          draft.availablePlaces(await equipment.profiles()),
        ).isNotEmpty) {
      if (!mounted) return;
      final done = await Navigator.push<bool>(
        context,
        MaterialPageRoute(
          builder: (_) => StrengthProfileScreen(planDraft: draft),
        ),
      );
      if (done != true || !mounted) return;
    }
    if (!mounted) return;
    if (saved.hasRunning &&
        saved.strengthSettings['manualRunning'] != true &&
        ProfileReadiness.running(draft.running ?? cardio.profile).isNotEmpty) {
      final done = await Navigator.push<bool>(
        context,
        MaterialPageRoute(
          builder:
              (_) => CardioProfileScreen(
                provider: cardio,
                setupRepository: repo,
                planDraft: draft,
                offerReplan: false,
              ),
        ),
      );
      if (done != true || !mounted) return;
    }
    final changes = draft.changes({
      if (saved.hasRunning) 'running',
      ...saved.currentSlots.map((s) => s.kind),
    });
    if (!mounted) return;
    if (changes != null) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder:
            (c) => AlertDialog(
              title: Text(c.planning('activateSaved')),
              content: Text(
                [
                  saved.name,
                  c.planning('profilesInPreview'),
                  if (changes.user != null) c.plan('strengthProfile'),
                  if (changes.running != null) c.plan('runningProfile'),
                ].join('\n'),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(c, false),
                  child: Text(c.planning('cancel')),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(c, true),
                  child: Text(c.plan('activate')),
                ),
              ],
            ),
      );
      if (confirmed != true || !mounted) return;
    }
    await repo.activate(
      saved.id,
      profiles: changes,
      expectedRevision: revision,
    );
    if (!mounted) return;
    await _refreshActivated(saved);
  }

  Future<void> _refreshActivated(TrainingProgram saved) async {
    final programs = context.read<TrainingProgramProvider>();
    final cardio = context.read<CardioProvider>();
    final equipment = context.read<TrainingProfileProvider>();
    await Future.wait([programs.load(), cardio.load(), equipment.reload()]);
    if (!mounted) return;
    if (programs.error != null ||
        cardio.error != null ||
        equipment.error != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(context.planning('savedReload')),
          action: SnackBarAction(
            label: context.plan('retry'),
            onPressed: () {
              if (mounted) _refreshActivated(saved);
            },
          ),
        ),
      );
      return;
    }
    await _jump(
      target:
          saved.start.isAfter(DateTime.now()) ? saved.start : DateTime.now(),
    );
  }

  Future<void> _editProgram(TrainingProgram plan) async {
    final choice = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      builder:
          (c) => SafeArea(
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final item in [
                    ('strength', Icons.fitness_center),
                    ('running', Icons.directions_run),
                    ('bothSports', Icons.calendar_month_outlined),
                    ('newProgram', Icons.refresh),
                    ('profiles', Icons.person_outline),
                  ])
                    ListTile(
                      leading: Icon(item.$2),
                      title: Text(c.planning(item.$1)),
                      onTap: () => Navigator.pop(c, item.$1),
                    ),
                ],
              ),
            ),
          ),
    );
    if (choice == null || !mounted) return;
    if (choice == 'profiles') {
      await Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => const UserTrainingProfileScreen()),
      );
      return;
    }
    DateTime? effectiveFrom;
    final changed = await openPlanSetup(
      context,
      onApplied: (date) => effectiveFrom = date,
      plan: choice == 'newProgram' ? null : plan,
      section: choice == 'strength' || choice == 'running' ? choice : null,
    );
    if (!mounted) return;
    final active = context.read<TrainingProgramProvider>().active;
    if (changed && active != null) {
      _filter = 'allSports';
      final today = DateUtils.dateOnly(DateTime.now());
      await _jump(
        target:
            effectiveFrom ??
            (active.start.isAfter(today) ? active.start : today),
      );
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  DateTime _weekStart(int offset) => DateTime(
    _date.year,
    _date.month,
    _date.day - _date.weekday + 1 + offset * 7,
  );

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final state = context.watch<TrainingProgramProvider>();
    final p = state.active;
    final runs = context.watch<CardioProvider>().occurrences.where(
      (o) => o.planId == p?.id,
    );
    final horizon = p == null ? null : PlanHorizon.of(p, runs);
    final calendarEnd = horizon?.end;
    final automaticRuns =
        p?.hasRunning == true && p!.strengthSettings['manualRunning'] != true;
    final ended = horizon?.ended ?? false;
    final renewRuns = automaticRuns && (horizon?.runsEnded ?? false);
    final leadingWidth =
        ModalRoute.of(context)?.impliesAppBarDismissal == true
            ? kToolbarHeight
            : 0.0;
    final compact =
        MediaQuery.sizeOf(context).width - leadingWidth <
            ((p?.name.length ?? 0) > 14 ? 460 : 395) ||
        MediaQuery.textScalerOf(context).scale(14) > 16;
    final locale = Localizations.localeOf(context).toString();
    final monday = _weekStart(0);
    final current = calendarDays(DateTime.now(), monday);
    final canAdvance =
        !_weekStart(1).isAfter(DateTime(2100)) &&
        (calendarEnd == null || !_weekStart(1).isAfter(calendarEnd));
    return Scaffold(
      appBar: AppBar(
        title: PageHeading(
          p?.name ?? context.plan('myPlan'),
          help: context.planning('calendarHelp'),
        ),
        actions: [
          if (p != null)
            if (compact)
              IconButton(
                tooltip: context.planning('changeProgram'),
                onPressed: () => _editProgram(p),
                icon: const Icon(Icons.tune_rounded),
              )
            else
              TextButton.icon(
                onPressed: () => _editProgram(p),
                icon: const Icon(Icons.tune_rounded),
                label: Text(context.planning('changeProgram')),
              ),
        ],
      ),
      body: ListView(
        controller: _scroll,
        padding: const EdgeInsets.all(16),
        children: [
          if (p == null && state.plans.isEmpty) const TrainingPlanCard(),
          if (p != null) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
              child: Text(
                [
                  if (p.currentSlots.any((s) => s.kind == 'strength'))
                    planLabel(context, p.strengthGoal),
                  if (p.hasRunning)
                    automaticRuns
                        ? planLabel(context, p.runningGoal)
                        : context.planning('manualRuns'),
                  '${DateFormat.yMMMd(locale).format(p.start)} – ${calendarEnd == null ? context.plan('indefinite') : DateFormat.yMMMd(locale).format(calendarEnd)}',
                ].where((value) => value.trim().isNotEmpty).join(' · '),
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
            if (ended || renewRuns)
              Card(
                margin: const EdgeInsets.only(bottom: 12),
                child: ListTile(
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 6,
                  ),
                  leading: const Icon(Icons.event_repeat_rounded),
                  title: Text(
                    context.planning(ended ? 'planEnded' : 'runsEnded'),
                  ),
                  subtitle: Text(
                    context.planning('planNext'),
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.primary,
                    ),
                  ),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () async {
                    await openPlanSetup(
                      context,
                      plan: p,
                      section:
                          p.hasRunning && (!ended || p.currentSlots.isEmpty)
                              ? 'running'
                              : null,
                    );
                    if (mounted) await _jump(target: DateTime.now());
                  },
                ),
              ),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                if (p.hasRunning && p.currentSlots.isNotEmpty)
                  for (final sport in ['allSports', 'strength', 'running'])
                    ChoiceChip(
                      label: Text(context.planning(sport)),
                      selected: _filter == sport,
                      onSelected: (_) => setState(() => _filter = sport),
                    ),
              ],
            ),
            if (p.hasRunning && p.currentSlots.isNotEmpty)
              const SizedBox(height: 8),
            Row(
              children: [
                IconButton(
                  tooltip: context.planning('previousWeek'),
                  icon: const Icon(Icons.chevron_left_rounded),
                  onPressed:
                      _weekStart(-1).isBefore(DateTime(2000))
                          ? null
                          : () => _jump(target: _weekStart(-1)),
                ),
                Expanded(
                  child: TextButton(
                    onPressed: () => _jump(),
                    child: Text(
                      DateFormat.yMMMM(locale).format(_date),
                      textAlign: TextAlign.center,
                    ),
                  ),
                ),
                if (_awayFromTop ||
                    _backWeeks > 0 ||
                    current < 0 ||
                    current >= 7)
                  IconButton(
                    tooltip: context.planning('showToday'),
                    onPressed: () => _jump(target: DateTime.now()),
                    icon: const Icon(Icons.today_rounded),
                  ),
                IconButton(
                  tooltip: context.planning('nextWeek'),
                  onPressed:
                      canAdvance ? () => _jump(target: _weekStart(1)) : null,
                  icon: const Icon(Icons.chevron_right_rounded),
                ),
              ],
            ),
            if (p.currentSlots.isEmpty &&
                p.hasRunning &&
                _backWeeks == 0 &&
                DateUtils.isSameDay(_date, DateTime.now()))
              NextRunLink(
                runs: runs,
                start: _date,
                onOpen: (date) => _jump(target: date),
              ),
            if (_weekStart(-_backWeeks).isAfter(p.start))
              TextButton.icon(
                onPressed: _earlier,
                icon: const Icon(Icons.expand_less),
                label: Text(context.planning('earlierWeeks')),
              ),
            const SizedBox(height: 8),
            for (var week = -_backWeeks; week < _weeks; week++)
              if (week <= 0 ||
                  calendarEnd == null ||
                  !_weekStart(week).isAfter(calendarEnd))
                Padding(
                  key: _weekKeys.putIfAbsent(
                    dateKey(_weekStart(week)),
                    () => GlobalKey(),
                  ),
                  padding: const EdgeInsets.only(bottom: 16),
                  child: PlanWeekView(
                    key: ValueKey('${p.id}:${dateKey(_date)}:$week'),
                    revision: (
                      context.watch<ProgressProvider?>()?.revision,
                      context.watch<CardioProvider>().revision,
                    ),
                    program: p,
                    filter:
                        p.hasRunning && p.currentSlots.isNotEmpty
                            ? _filter
                            : 'allSports',
                    date: _weekStart(week),
                    onDateChanged: (_) {},
                    onLoaded: () => _restoreAnchor(dateKey(_weekStart(week))),
                  ),
                ),
            if (calendarEnd == null || !_weekStart(_weeks).isAfter(calendarEnd))
              TextButton(
                onPressed: () => setState(() => _weeks += 4),
                child: Text(context.planning('moreWeeks')),
              ),
            const SizedBox(height: 16),
            if (p.hasRunning &&
                p.strengthSettings['manualRunning'] != true) ...[
              TextButton(
                onPressed:
                    () => Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => RunningReplanScreen(plan: p),
                      ),
                    ),
                child: Text(context.recording('replan')),
              ),
              const RunningRecommendationCard(showFeedback: true),
              RunningForecastView(
                key: ValueKey(dateKey(_date)),
                occurrences:
                    context
                        .watch<CardioProvider>()
                        .occurrences
                        .where((o) => o.planId == p.id)
                        .toList(),
                onWeek: (date) => _jump(target: date),
              ),
            ],
          ],
          if (state.plans.isNotEmpty &&
              (state.plans.length > 1 || p == null)) ...[
            Text(
              context.plan(p == null ? 'choosePlan' : 'savedPlans'),
              style: Theme.of(context).textTheme.titleMedium,
            ),
            for (final saved in state.plans)
              ListTile(
                title: Text(saved.name),
                trailing:
                    saved.id == p?.id
                        ? const Icon(Icons.check)
                        : const Icon(Icons.chevron_right),
                onTap: () async {
                  if (_activating || saved.id == p?.id) return;
                  try {
                    _activating = true;
                    await _activateSaved(saved);
                  } catch (_) {
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text(context.plan('error'))),
                      );
                    }
                  } finally {
                    _activating = false;
                  }
                },
              ),
          ],
          if (p != null || state.plans.isNotEmpty)
            OutlinedButton.icon(
              onPressed: () => openPlanSetup(context),
              icon: const Icon(Icons.add),
              label: Text(context.plan('createPlan')),
            ),
        ],
      ),
    );
  }
}

class PlanWeekView extends StatefulWidget {
  const PlanWeekView({
    super.key,
    required this.program,
    required this.date,
    required this.onDateChanged,
    this.todayFirst = false,
    this.filter = 'allSports',
    this.beforeEntries,
    this.todayOverride,
    this.onLoaded,
    this.onOpenCalendar,
    this.revision,
  });
  final (int?, int)? revision;
  final TrainingProgram? program;
  final Widget? beforeEntries;
  final DateTime date;
  final DateTime? todayOverride;
  final VoidCallback? onLoaded;
  final VoidCallback? onOpenCalendar;
  final ValueChanged<DateTime> onDateChanged;
  final bool todayFirst;
  final String filter;
  @override
  State<PlanWeekView> createState() => _PlanWeekViewState();
}

class _PlanWeekViewState extends State<PlanWeekView> {
  late Future<List<ProgramEntry>> _entries;
  @override
  void initState() {
    super.initState();
    _reload();
  }

  @override
  void didUpdateWidget(covariant PlanWeekView old) {
    super.didUpdateWidget(old);
    // Keep the loaded rows while refreshing. Replacing the widget here
    // collapses every week to a spinner and loses the user's scroll position.
    if (old.program != widget.program ||
        old.date != widget.date ||
        old.revision != widget.revision) {
      _reload();
    }
  }

  DateTime get _monday => DateTime(
    widget.date.year,
    widget.date.month,
    widget.date.day - widget.date.weekday + 1,
  );
  void _reload() {
    final store = context.read<TrainingProgramProvider>();
    _entries =
        widget.todayFirst
            ? store.repository.weekEntries(
              widget.program,
              _monday,
              DateTime(_monday.year, _monday.month, _monday.day + 21),
            )
            : store.calendarWeek(widget.program, _monday);
    _entries.then((_) {
      if (mounted) widget.onLoaded?.call();
    }, onError: (Object _) {});
  }

  // Loading cardio can replace this keyed week before the action completes.
  VoidCallback _saveFailure({bool series = false}) {
    final messenger = ScaffoldMessenger.of(context);
    final message =
        series ? context.planning('noSeries') : context.plan('savingError');
    return () {
      if (messenger.mounted) {
        messenger.showSnackBar(SnackBar(content: Text(message)));
      }
    };
  }

  Future<void> _add(DateTime day) async {
    final plan = widget.program;
    if (plan == null ||
        day.isBefore(DateUtils.dateOnly(plan.start)) ||
        (plan.endDate != null && day.isAfter(plan.endDate!))) {
      return;
    }
    final sport = await choosePlanValue(context, 'typeQuestion', [
      'strength',
      'running',
      'mobility',
    ], 'strength');
    if (sport == null || !mounted) return;
    final store = context.read<TrainingProgramProvider>();
    final cardio = context.read<CardioProvider>();
    final showFailure = _saveFailure();
    try {
      if (sport == 'running') {
        final workout = await Navigator.push<CardioWorkout>(
          context,
          MaterialPageRoute(
            builder:
                (_) => RunningWorkoutPicker(
                  replacing: false,
                  saveLabel: context.planning('editOne'),
                  onSave:
                      (workout) => store.repository.addCardioOccurrence(
                        plan,
                        day,
                        workout,
                      ),
                ),
          ),
        );
        if (workout == null) return;
        await cardio.load();
      } else {
        final id = await Navigator.push<String>(
          context,
          MaterialPageRoute(
            builder:
                (_) => TrainingLibraryScreen(
                  initialSport: sport,
                  pickWorkout: true,
                ),
          ),
        );
        if (id == null) return;
        await store.repository.save(
          plan.copyWith(
            slots: [
              ...plan.slots,
              ProgramSlot(
                weekday: day.weekday,
                label: sport == 'strength' ? 'fullBody' : 'mobility',
                kind: sport,
                workoutId: id,
                from: day,
                until: day,
              ),
            ],
          ),
        );
      }
      await store.load();
      if (mounted) setState(_reload);
    } catch (_) {
      showFailure();
    }
  }

  Future<void> _open(ProgramEntry entry) async {
    if ((entry.isFree ||
            entry.completed ||
            entry.partial ||
            entry.cardio?.status == 'skipped') &&
        entry.sessionId != null) {
      if (entry.kind == 'running') {
        final rows = await context.read<CardioProvider>().repository.history();
        final row = rows.where((r) => r['id'] == entry.sessionId).firstOrNull;
        if (row != null && mounted) {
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
      } else {
        await Navigator.push(
          context,
          MaterialPageRoute(
            builder:
                (_) =>
                    StrengthSessionSummaryScreen(sessionId: entry.sessionId!),
          ),
        );
      }
      return;
    }
    if (entry.cardio != null) {
      await Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => PlannedCardioScreen(entry: entry)),
      );
    } else if (entry.needsWorkout) {
      final id = await Navigator.push<String>(
        context,
        MaterialPageRoute(
          builder:
              (_) => TrainingLibraryScreen(
                initialSport: entry.kind,
                pickWorkout: true,
              ),
        ),
      );
      if (id != null && mounted) {
        final showFailure = _saveFailure();
        try {
          final store = context.read<TrainingProgramProvider>();
          await store.repository.save(
            widget.program!.copyWith(
              slots:
                  widget.program!.slots
                      .map(
                        (s) =>
                            s.id == entry.slotId
                                ? s.copyWith(workoutId: id)
                                : s,
                      )
                      .toList(),
            ),
            activate: false,
          );
          await store.load();
        } catch (_) {
          showFailure();
        }
      }
    } else {
      final w =
          context
              .read<WorkoutProvider>()
              .workouts
              .where((w) => w.canonicalId == entry.workoutId)
              .firstOrNull;
      if (w != null) {
        await Navigator.push(
          context,
          MaterialPageRoute(
            builder:
                (_) => WorkoutDetailScreen(
                  workout: w,
                  plannedOccurrenceId: entry.id,
                  plannedEntry: entry,
                  trainingProgramId: entry.planId,
                  planActionsBuilder: _planActions,
                ),
          ),
        );
      }
    }
    if (mounted) setState(_reload);
  }

  Widget _planActions(ProgramEntry e) =>
      e.completed ||
              e.sessionId != null ||
              calendarDays(e.date, DateTime.now()) < 0
          ? const SizedBox.shrink()
          : PopupMenuButton<String>(
            icon: const Icon(Icons.more_horiz_rounded),
            onSelected: (action) async {
              if (!mounted) return;
              Navigator.pop(context);
              await _actions(e, chosen: action);
            },
            itemBuilder:
                (_) => [
                  for (final action in [
                    'replaceWorkout',
                    if (e.cardio == null && e.workoutId != null)
                      e.splitSourceId == null ? 'splitSession' : 'undoSplit',
                  ])
                    PopupMenuItem(
                      value: action,
                      child: Text(context.strength(action)),
                    ),
                ],
          );

  Future<void> _commitMove(ProgramEntry e, DateTime date) async {
    final store = context.read<TrainingProgramProvider>(),
        cardio = context.read<CardioProvider>();
    final plan = widget.program!;
    final messenger = ScaffoldMessenger.of(context);
    final message = context.strength('moved');
    final undo = context.strength('undoMove');
    final showFailure = _saveFailure();
    CardioMoveReceipt? receipt;
    if (e.cardio != null) {
      receipt = await cardio.repository.move(e.cardio!, date);
      await cardio.load();
    } else {
      await store.repository.moveStrength(plan, e, date, future: false);
    }
    await store.load();
    if (mounted) setState(_reload);
    if (!messenger.mounted) return;
    messenger.showSnackBar(
      SnackBar(
        content: Text(message),
        action: SnackBarAction(
          label: undo,
          onPressed: () async {
            try {
              // Read back before undoing: a workout started in the meantime stays protected.
              final moved =
                  (await store.repository.entries(
                    plan,
                    date,
                    DateTime(date.year, date.month, date.day + 1),
                  )).where((x) => x.id == e.id).firstOrNull;
              if (moved == null ||
                  !movablePlanEntry(moved) ||
                  moved.workoutId != e.workoutId ||
                  moved.splitSourceId != e.splitSourceId) {
                showFailure();
                return;
              }
              if (moved.cardio != null) {
                await cardio.repository.undoMove(receipt);
                await cardio.load();
              } else {
                await store.repository.moveStrength(
                  plan,
                  moved,
                  e.date,
                  future: false,
                );
              }
              await store.load();
              if (mounted) setState(_reload);
            } catch (_) {
              showFailure();
            }
          },
        ),
      ),
    );
  }

  Future<void> _move(ProgramEntry entry, {bool series = false}) async {
    final date = await showDatePicker(
      context: context,
      initialDate: entry.date,
      firstDate: widget.program!.start,
      lastDate: widget.program!.endDate ?? DateTime(2100),
    );
    if (date == null || !mounted) return;
    await _drop(entry, date, series: series);
  }

  bool _moving = false;
  Future<void> _drop(
    ProgramEntry entry,
    DateTime date, {
    bool series = false,
  }) async {
    if (_moving || entry.date == date || !movablePlanEntry(entry)) return;
    _moving = true;
    final state = context.read<TrainingProgramProvider>();
    final cardio = context.read<CardioProvider>();
    final plan = widget.program!;
    final showFailure = _saveFailure(series: series);
    try {
      DateTime offset(DateTime d, int n) =>
          DateTime(d.year, d.month, d.day + n);
      final from = entry.date.isBefore(date) ? entry.date : date;
      final to = entry.date.isAfter(date) ? entry.date : date;
      final neighbors = await state.repository.entries(
        plan,
        offset(from, -1),
        series ? offset(plan.endDate ?? offset(to, 730), 2) : offset(to, 2),
      );
      if (!mounted) return;
      if (series) {
        if (!await confirmSeriesMove(context, plan, entry, date, neighbors) ||
            !mounted) {
          return;
        }
        if (entry.cardio != null) {
          await cardio.repository.move(entry.cardio!, date, future: true);
        } else {
          await state.repository.moveStrength(plan, entry, date, future: true);
        }
      } else {
        final target = await chooseMoveTarget(
          context,
          plan,
          entry,
          date,
          neighbors,
        );
        if (!mounted || target == null) return;
        if (target.id == entry.id) {
          await _commitMove(entry, date);
          return;
        }
        await state.repository.swapEntries(entry, target);
      }
      await cardio.load();
      await state.load();
      if (mounted) setState(_reload);
    } catch (_) {
      showFailure();
    } finally {
      _moving = false;
    }
  }

  Future<void> _entryMenu(ProgramEntry entry) async {
    final slot =
        widget.program!.slots.where((s) => s.id == entry.slotId).firstOrNull;
    final choice = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      builder:
          (c) => SafeArea(
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final key in [
                    'moveOne',
                    if (entry.splitSourceId == null &&
                        (entry.cardio != null
                            ? canMoveRunSeries(widget.program!, entry)
                            : slot != null && slot.until == null))
                      'seriesFrom',
                    if (entry.cardio == null) 'replaceWorkout',
                    if (entry.cardio == null && entry.workoutId != null)
                      entry.splitSourceId == null
                          ? 'splitSession'
                          : 'undoSplit',
                  ])
                    ListTile(
                      title: Text(
                        key == 'moveOne' || key == 'seriesFrom'
                            ? c.planning(key)
                            : c.strength(key),
                      ),
                      onTap: () => Navigator.pop(c, key),
                    ),
                ],
              ),
            ),
          ),
    );
    if (!mounted || choice == null) return;
    if (choice == 'moveOne' || choice == 'seriesFrom') {
      await _move(entry, series: choice == 'seriesFrom');
    } else {
      await _actions(entry, chosen: choice);
    }
  }

  Future<void> _confirmPartial(ProgramEntry entry) async {
    final ok = await showDialog<bool>(
      context: context,
      builder:
          (c) => AlertDialog(
            title: Text(c.completion('confirm')),
            content: Text(c.completion('confirmHint')),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(c, false),
                child: Text(MaterialLocalizations.of(c).cancelButtonLabel),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(c, true),
                child: Text(c.completion('confirm')),
              ),
            ],
          ),
    );
    if (ok != true || !mounted) return;
    final store = context.read<TrainingProgramProvider>();
    final runs = context.read<CardioProvider>();
    final failure = _saveFailure();
    try {
      await store.repository.confirmPartial(entry);
      await store.load();
      if (entry.cardio != null) await runs.load();
      if (mounted) setState(_reload);
    } catch (_) {
      failure();
    }
  }

  Widget _entry(ProgramEntry e) => PlanWorkoutTile(
    entry: e,
    onTap: () => _open(e),
    onActions:
        e.partial && !e.completed && !e.isFree
            ? () => _confirmPartial(e)
            : widget.program != null && movablePlanEntry(e)
            ? () => _entryMenu(e)
            : null,
    units: context.read<CardioProvider>().profile.units,
    profile: context.read<CardioProvider>().profile,
  );

  Future<void> _actions(ProgramEntry e, {required String chosen}) async {
    if (e.completed || e.sessionId != null) return;
    final showFailure = _saveFailure();
    try {
      final store = context.read<TrainingProgramProvider>();
      if (chosen == 'replaceWorkout') {
        final id = await Navigator.push<String>(
          context,
          MaterialPageRoute(
            builder:
                (_) => TrainingLibraryScreen(
                  initialSport: e.kind,
                  pickWorkout: true,
                ),
          ),
        );
        if (id == null || !mounted) return;
        if (!await applyStrengthChange(context, widget.program!, e, id)) return;
      } else if (chosen == 'splitSession') {
        await Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => StrengthSplitScreen(entry: e)),
        );
      } else if (chosen == 'undoSplit') {
        await store.repository.undoSplit(e.splitSourceId!);
      }
      await store.load();
      if (mounted) await context.read<WorkoutProvider>().loadWorkouts();
      if (mounted) setState(_reload);
    } catch (_) {
      showFailure();
    }
  }

  Widget _restDay(List<ProgramEntry> entries) {
    final theme = Theme.of(context);
    final horizon = PlanHorizon.of(
      widget.program!,
      context.read<CardioProvider>().occurrences,
      today: widget.todayOverride,
    );
    if (horizon.ended && widget.date.isAfter(horizon.end!)) {
      return ListTile(
        contentPadding: EdgeInsets.zero,
        leading: const TrainyIcon(TrainySymbol.plan),
        title: Text(
          context.planning('planEnded'),
          style: theme.textTheme.titleMedium,
        ),
        subtitle: Text(context.planning('planNext')),
        trailing: const Icon(Icons.chevron_right_rounded),
        onTap: widget.onOpenCalendar,
      );
    }
    final format = DateFormat.MMMEd(Localizations.localeOf(context).toString());
    final next =
        entries
            .where((e) => e.date.isAfter(widget.date) && movablePlanEntry(e))
            .firstOrNull;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Icon(
              Icons.nights_stay_rounded,
              color: theme.colorScheme.onPrimaryContainer,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 8,
                children: [
                  Text(
                    context.planning('restDay'),
                    style: theme.textTheme.titleMedium,
                  ),
                  Text(
                    format.format(widget.date),
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        if (next != null) ...[
          const SizedBox(height: 16),
          Text(
            '${context.planning('seeNext')} · ${format.format(next.date)}',
            style: theme.textTheme.labelLarge?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 6),
          _entry(next),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<List<ProgramEntry>>(
    future: _entries,
    builder: (context, snapshot) {
      if (snapshot.hasError) {
        return PlanError('error', onRetry: () => setState(_reload));
      }
      if (!snapshot.hasData) return const SizedBox(height: 48);
      final entries = snapshot.data!;
      final selected =
          entries
              .where((e) => dateKey(e.date) == dateKey(widget.date))
              .toList();
      if (!widget.todayFirst) {
        return PlanWeekBlock(
          monday: _monday,
          planStart: widget.program?.start,
          planEnd: widget.program?.endDate,
          entries: entries,
          entryBuilder:
              (e) =>
                  widget.filter == 'allSports' || widget.filter == e.kind
                      ? _entry(e)
                      : TextButton(
                        onPressed: () => _open(e),
                        child: Text(
                          '${context.planning('otherSession')} · ${context.planning(e.kind)}',
                        ),
                      ),
          onMove: widget.program == null ? null : _drop,
          onAccessibleMove: widget.program == null ? null : _move,
          onAdd: widget.program == null ? null : _add,
        );
      }
      return WeekActivityCard(
        date: widget.date,
        todayOverride: widget.todayOverride,
        entries: entries,
        streak: context.watch<ProgressProvider?>()?.currentStreak ?? 0,
        onDateChanged: widget.onDateChanged,
        details:
            selected.isEmpty && widget.program == null
                ? widget.beforeEntries
                : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (widget.beforeEntries != null) widget.beforeEntries!,
                    if (selected.isEmpty) _restDay(entries),
                    for (final e in selected) ...[
                      if (e != selected.first) const SizedBox(height: 12),
                      _entry(e),
                      if (movablePlanEntry(e) && !e.needsWorkout) ...[
                        const SizedBox(height: 8),
                        FilledButton.icon(
                          icon: const Icon(Icons.play_arrow_rounded),
                          onPressed: () => _open(e),
                          label: Text(context.plan('start')),
                        ),
                      ],
                    ],
                  ],
                ),
      );
    },
  );
}

class PlannedCardioScreen extends StatefulWidget {
  const PlannedCardioScreen({
    super.key,
    required this.entry,
    this.onSave,
    this.profile,
    this.preview = false,
    this.readOnly = false,
  });
  final ProgramEntry entry;
  final Future<void> Function(CardioWorkout)? onSave;
  final bool preview, readOnly;
  final AthleteRunningProfile? profile;
  @override
  State<PlannedCardioScreen> createState() => _PlannedCardioScreenState();
}

class _PlannedCardioScreenState extends State<PlannedCardioScreen> {
  late ScheduledCardioWorkout _occurrence = widget.entry.cardio!;
  AthleteRunningProfile get _profile =>
      widget.profile ?? context.read<CardioProvider>().profile;
  CardioWorkout get _workout =>
      widget.entry.completed || widget.entry.sessionId != null
          ? _occurrence.workout
          : CardioTraining.effectiveWorkout(_occurrence.workout, _profile);
  String? _error;
  bool _saving = false;
  CardioWorkout? _pending;

  Future<void> _changeWorkout({bool replace = false, int? index}) async {
    final label = context.planning(widget.preview ? 'applySession' : 'editOne');
    final CardioWorkout? value;
    if (index != null) {
      final edited = await editRunningPace(
        context,
        _workout,
        index,
        profile: _profile,
      );
      if (edited == null) return;
      value = withRunningStep(_occurrence.workout, index, edited.steps[index]);
    } else {
      value = await Navigator.push<CardioWorkout>(
        context,
        MaterialPageRoute(
          builder:
              (_) =>
                  replace
                      ? RunningWorkoutPicker(
                        sport: _workout.sport,
                        profile: _profile,
                        saveLabel: label,
                      )
                      : CardioEditorScreen(
                        workout: _workout,
                        units: _profile.units,
                        profile: _profile,
                        saveLabel: label,
                        lockSport: true,
                      ),
        ),
      );
    }
    if (value != null && mounted) await _saveWorkout(value);
  }

  Future<void> _saveWorkout(CardioWorkout value) async {
    if (_saving) return;
    final p = context.read<CardioProvider>();
    setState(() {
      _saving = true;
      _error = null;
      _pending = null;
    });
    try {
      if (widget.onSave != null) {
        await widget.onSave!(value);
      } else {
        if (!await applyRunChange(context, _occurrence, value)) return;
        await p.load();
      }
      if (mounted) {
        setState(() {
          _occurrence = ScheduledCardioWorkout(
            id: _occurrence.id,
            planId: _occurrence.planId,
            date: _occurrence.date,
            status: _occurrence.status,
            sessionId: _occurrence.sessionId,
            workout: value,
            locked:
                p.occurrences
                    .where((o) => o.id == _occurrence.id)
                    .firstOrNull
                    ?.locked ??
                _occurrence.locked,
          );
          _error = null;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _error = 'savingError';
          _pending = value;
        });
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.watch<CardioProvider>();
    final timeOnly = _workout.steps.every((s) => s.goal == StepGoal.time);
    final seconds =
        _workout.expandedSteps().fold<double>(
          0,
          (n, s) => n + (s.goal == StepGoal.time ? s.amount : 0),
        ) +
        [
          ..._workout.warmup,
          ..._workout.cooldown,
        ].fold<int>(0, (n, s) => n + s.seconds);
    final editable =
        !widget.readOnly &&
        !widget.entry.completed &&
        widget.entry.sessionId == null;
    return Scaffold(
      appBar: AppBar(title: Text(_workout.name)),
      bottomNavigationBar:
          widget.preview || !editable
              ? null
              : SafeArea(
                minimum: const EdgeInsets.all(16),
                child: FilledButton.icon(
                  onPressed:
                      _saving
                          ? null
                          : () => startCardioWorkout(
                            context,
                            _workout,
                            occurrenceId: widget.entry.id,
                          ),
                  icon: const Icon(Icons.play_arrow),
                  label: Text(context.cardio('start')),
                ),
              ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (timeOnly) ...[
            Text(
              '${context.cardio('time')}: ${CardioUnits.clock(seconds)}',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 16),
          ],
          if (_workout.routeMeters != null) ...[
            Text(
              '${_workout.routeName?.isNotEmpty == true ? '${_workout.routeName} · ' : ''}${CardioUnits.distance(_workout.routeMeters!, p.profile.units)}',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            if (_workout.estimatedSeconds != null)
              Text(
                '${context.recording('estimatedDuration')}: ≈ ${CardioUnits.clock(_workout.estimatedSeconds!)}',
              ),
            const SizedBox(height: 8),
            Text(context.recording('routeFit')),
            const SizedBox(height: 16),
          ],
          if (editable) ...[
            if (!_occurrence.locked &&
                _workout.steps.any(
                  (s) => s.targetSource != 'manual' && s.maxSpeed != null,
                )) ...[
              Text(
                context.forecast('hint'),
                style: Theme.of(context).textTheme.bodyMedium,
              ),
              const SizedBox(height: 16),
            ],
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  onPressed: _saving ? null : () => _changeWorkout(),
                  icon: const Icon(Icons.edit_outlined),
                  label: Text(context.plan('edit')),
                ),
                OutlinedButton.icon(
                  onPressed:
                      _saving ? null : () => _changeWorkout(replace: true),
                  icon: const Icon(Icons.swap_horiz),
                  label: Text(context.strength('replaceWorkout')),
                ),
              ],
            ),
            const SizedBox(height: 24),
          ],
          if (_workout.warmup.isNotEmpty) ...[
            cardioRoutinePreview(
              context,
              'warmup',
              _workout.warmup,
              Icons.wb_sunny_outlined,
            ),
            const SizedBox(height: 16),
          ],
          Text(
            context.cardio('core'),
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: 8),
          for (final (index, step) in _workout.steps.indexed)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Card(
                child: ListTile(
                  title: Text(
                    '${step.repeat > 1 ? '${step.repeat} × ' : ''}${cardioStepLabel(context, step)}',
                  ),
                  subtitle: Text(
                    cardioStepDescription(step, p.profile.units, context),
                  ),
                  trailing:
                      editable &&
                              _workout.sport == CardioSport.running &&
                              step.movement == 'run'
                          ? IconButton(
                            tooltip: context.cardio('pace'),
                            icon: const Icon(Icons.speed_rounded),
                            onPressed:
                                _saving
                                    ? null
                                    : () => _changeWorkout(index: index),
                          )
                          : null,
                ),
              ),
            ),
          if (_workout.cooldown.isNotEmpty) ...[
            const SizedBox(height: 8),
            cardioRoutinePreview(
              context,
              'cooldown',
              _workout.cooldown,
              Icons.nights_stay_outlined,
            ),
          ],
          if (_error != null)
            PlanError(
              _error!,
              onRetry: _pending == null ? null : () => _saveWorkout(_pending!),
            ),
        ],
      ),
    );
  }
}
