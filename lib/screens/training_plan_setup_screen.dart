import 'dart:convert';
import 'dart:developer' show TimelineTask;
import '../services/running_replan.dart';
import '../services/cardio_training.dart';
import '../services/plan_calendar_conflicts.dart';
import '../services/plan_draft_review.dart';
import '../widgets/plan_conflict_review.dart';
import '../services/running_week_schedule.dart';
import '../services/running_plan_engine.dart';
import '../widgets/plan_week_setup.dart';
import '../widgets/plan_move_sheet.dart';
import '../services/strength_planning.dart';
import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import '../l10n/plan_l10n.dart';
import '../l10n/cardio_l10n.dart';
import '../models/cardio.dart';
import '../models/training_program.dart';
import '../providers/cardio_provider.dart';
import '../providers/training_program_provider.dart';
import '../providers/workout_provider.dart';
import '../widgets/plan_controls.dart';
import '../widgets/running_forecast_view.dart';
import 'cardio_profile_screen.dart';
import 'running_workout_picker.dart';
import '../models/plan_profile_draft.dart';
import '../models/run_transfer.dart';
import '../widgets/running_reference_fields.dart';
import 'strength_profile_screen.dart';
import 'training_library_screen.dart';
import '../l10n/planning_l10n.dart';
import '../l10n/running_pace_l10n.dart';
import '../widgets/running_pace_card.dart';
import '../services/profile_readiness.dart';
import '../providers/training_profile_provider.dart';
import '../widgets/plan_week_block.dart';
import '../utils/goal_utils.dart';
import '../utils/uuid_v4.dart';
import '../l10n/strength_l10n.dart';
import '../models/strength_plan.dart';
import '../providers/exercise_provider.dart';
import 'strength_plan_wizard.dart';
import 'strength_proposal_screen.dart';
import 'workout_detail_screen.dart';
import 'training_plan_screen.dart' show PlannedCardioScreen;
import '../widgets/strength_focus_editor.dart';

class TrainingPlanSetupScreen extends StatefulWidget {
  const TrainingPlanSetupScreen({
    super.key,
    this.existing,
    this.initialSection,
    this.startFresh = false,
    this.refreshRunning = false,
    this.onApplied,
    this.reviewedRevision,
  });
  final TrainingProgram? existing;
  final String? initialSection;
  final bool startFresh, refreshRunning;
  final ValueChanged<DateTime>? onApplied;
  final String? reviewedRevision;

  static Future<bool> confirmReview(BuildContext context) async =>
      await showDialog<bool>(
        context: context,
        builder:
            (c) => AlertDialog(
              title: Text(c.planning('editCurrentPlan')),
              content: Text(c.planning('draftOutdated')),
              scrollable: true,
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(c, false),
                  child: Text(c.planning('cancel')),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(c, true),
                  child: Text(c.planning('reviewDraft')),
                ),
              ],
            ),
      ) ??
      false;
  @override
  State<TrainingPlanSetupScreen> createState() =>
      _TrainingPlanSetupScreenState();
}

class _TrainingPlanSetupScreenState extends State<TrainingPlanSetupScreen> {
  int _revision = 0;
  late TrainingProgram? _plan = widget.existing;

  @override
  Widget build(BuildContext context) => _PlanEditor(
    key: ValueKey(_revision),
    setup: widget,
    existing: _plan,
    startFresh: _revision == 0 && widget.startFresh,
    onReload:
        (plan) => setState(() {
          _plan = plan;
          _revision++;
        }),
  );
}

/// A new editor after reconciliation also resets every nested controller,
/// including partially filled profile forms and the preview's drag handlers.
class _PlanEditor extends StatefulWidget {
  const _PlanEditor({
    super.key,
    required this.setup,
    required this.existing,
    required this.startFresh,
    required this.onReload,
  });
  final TrainingPlanSetupScreen setup;
  final TrainingProgram? existing;
  final bool startFresh;
  final ValueChanged<TrainingProgram?> onReload;
  String? get initialSection => setup.initialSection;
  bool get refreshRunning => setup.refreshRunning;
  ValueChanged<DateTime>? get onApplied => setup.onApplied;
  @override
  State<_PlanEditor> createState() => _PlanEditorState();
}

class _PlanEditorState extends State<_PlanEditor> {
  final _name = TextEditingController(), _target = TextEditingController();
  final _form = GlobalKey<FormState>();
  TrainingProgram? _program;
  Set<String> _sports = {};
  Set<int> _available = {1, 2, 3, 4, 5, 6, 7};
  int _strengthCount = 3, _runningCount = 3;
  int _step = 0, _previewWeeks = 4, _previewStartWeek = 0;
  bool _busy = false, _ready = false, _runningChanged = false;
  bool _runningProfileApplied = false;
  String? _error;
  RunningPlanProposal? _running;
  StrengthPlanProposal? _strength;
  Map<String, dynamic>? _strengthDraft;
  final _protectedEntries = <String, ProgramEntry>{};
  var _strengthMoves = <String, String>{};
  final _strengthReplacements = <String, String>{};
  Set<String> _runningEdits = {};
  Future<void> _writes = Future.value();
  bool _hasDraft = false;
  bool _confirming = false;
  bool _chooseMode = false;
  bool _referenceReviewed = false;
  Map<String, dynamic>? _timeInputs;
  late final _profiles = PlanProfileDraft(() async {
    if (!mounted || _saved) throw StateError('editor_closed');
    _persist();
    await _writes;
    if (_writeFailed) throw StateError('draft_failed');
  });
  AthleteRunningProfile get _runningProfile =>
      _profiles.running ?? context.read<CardioProvider>().profile;

  String get _draftKey =>
      widget.initialSection == null
          ? 'plan:${widget.existing?.id ?? 'new'}'
          : 'plan:${widget.existing?.id ?? 'new'}:${widget.initialSection}';
  String? _revision;
  Map<String, dynamic>? _baseline;
  bool _saved = false, _writeFailed = false, _dirtyRunning = false;
  bool _reassess = false;
  bool _manualRunning = false, _manualStrength = false;
  int _strengthMinutes = 45, _runMinutes = 30, _dailyLimit = 60;
  DateTime? _effectiveFrom;
  final _origins = <String, DateTime>{};
  final _addedRuns = <String>{};
  final _acceptedFixedDays = <DateTime>{};
  bool get _requiresPreview =>
      _program!.hasRunning &&
      !_manualRunning &&
      _runningChanged &&
      (_running == null || _dirtyRunning);

  bool get _expiredTarget =>
      _program!.targetDate != null && !_program!.targetDate!.isAfter(_start);

  // The end of an automatically generated block can be earlier than the
  // plan's optional end date. Opening the running editor must allow renewal.
  bool get _needsRunningBlock =>
      widget.existing?.hasRunning == true &&
      !_manualRunning &&
      _program!.hasRunning &&
      !context.read<CardioProvider>().occurrences.any(
        (o) =>
            o.planId == _program!.id &&
            o.status == 'planned' &&
            o.sessionId == null &&
            !o.date.isBefore(_start),
      );
  List<ScheduledCardioWorkout> get _forecast {
    final byId = <String, ScheduledCardioWorkout>{
      for (final o in [
        ...?_running?.occurrences,
        ..._fixedRuns,
        for (final e in _carry)
          if (e.cardio != null) e.cardio!,
      ])
        if (!o.date.isBefore(_start) &&
            !(_program!.endDate?.isBefore(o.date) ?? false))
          o.id: o,
    };
    return byId.values.toList()..sort((a, b) => a.date.compareTo(b.date));
  }

  final _fixedRuns = <ScheduledCardioWorkout>[];
  List<ProgramEntry> _keepOptions = [];
  Set<String> _keepIds = {};
  List<ProgramEntry> get _carry =>
      _keepOptions.where((e) => _keepIds.contains(e.id)).toList();
  bool get _sharedWeek => widget.initialSection == null;
  bool get _combined =>
      _sports.contains('strength') && _sports.contains('running');
  bool _canMove(ProgramEntry e) =>
      !_protectedEntries.containsKey(e.id) && !_keepIds.contains(e.id);
  DateTime get _start => RunningWeekSchedule.startDate(
    _program!.start,
    effectiveFrom: _effectiveFrom,
  );

  Future<T> _measure<T>(String name, Future<T> Function() work) async {
    final task = TimelineTask()..start('Plan · $name');
    try {
      return await work();
    } finally {
      task.finish();
    }
  }

  DateTime _previewMonday(int week) {
    final start = _start;
    return DateTime(
      start.year,
      start.month,
      start.day - start.weekday + 1 + week * 7,
    );
  }

  DateTime? get _previewEnd {
    final p = _program!;
    if (p.endDate != null || p.currentSlots.isNotEmpty) return p.endDate;
    final dates =
        (_running?.occurrences ??
                context.read<CardioProvider>().occurrences.where(
                  (o) => o.planId == p.id,
                ))
            .map((o) => o.date)
            .toList();
    dates.addAll(_carry.where((e) => e.cardio != null).map((e) => e.date));
    dates.sort();
    return dates.lastOrNull;
  }

  List<String> get _steps =>
      widget.existing != null && widget.initialSection != null
          ? [widget.initialSection!, 'preview']
          : [
            'interests',
            if (_sports.contains('strength')) 'strength',
            if (_sports.contains('running')) 'running',
            if (_sports.contains('mobility')) 'mobility',
            'preview',
          ];
  @override
  void initState() {
    super.initState();
    _measure('load', _load);
  }

  Future<Map<String, dynamic>> _snapshot(TrainingProgram? plan) async {
    final repo = context.read<TrainingProgramProvider>().repository;
    final runner = context.read<CardioProvider>().profile;
    final places = context.read<TrainingProfileProvider?>();
    final strength =
        widget.initialSection == null || widget.initialSection == 'strength';
    return PlanDraftReview.baseline(
      plan: plan,
      runner: runner,
      user: strength ? await repo.userProfile() : null,
      equipment: [
        for (final p in places?.activeProfiles ?? [])
          [p.id, p.name, p.equipmentCodes.toList()..sort()],
      ],
    );
  }

  Future<bool> _reviewChanges(Map<String, dynamic> draft) async {
    if (_ready || widget.setup.reviewedRevision != _revision) {
      setState(() => _confirming = true);
      final approve = await TrainingPlanSetupScreen.confirmReview(context);
      if (!mounted) return false;
      setState(() => _confirming = false);
      if (!approve) return false;
    }
    final store = context.read<TrainingProgramProvider>();
    final cardio = context.read<CardioProvider>();
    final places = context.read<TrainingProfileProvider?>();
    final repo = store.repository;
    final id = draft['program']['id'] as String;
    final revision = await repo.revision(id);
    await store.load();
    await cardio.load();
    if (widget.initialSection != 'running') await places?.reload();
    if (!mounted) return false;
    if (store.error != null ||
        cardio.error != null ||
        widget.initialSection != 'running' && places?.error != null) {
      throw StateError('reload');
    }
    final plan = widget.existing == null ? null : store.active;
    if (widget.existing != null && plan?.id != id) {
      throw StateError('inactive_plan');
    }
    final latest = await _snapshot(plan);
    final options =
        plan == null && store.active != null
            ? await repo.carryOverOptions(store.active!)
            : const <ProgramEntry>[];
    final reviewed = PlanDraftReview.reconcile(
      draft: draft,
      latest: latest,
      revision: revision,
      section: widget.initialSection,
      plan: plan,
      runs: cardio.occurrences,
      carryOptions: options.map((e) => e.id).toSet(),
    );
    if (await repo.revision(id) != revision) throw StateError('stale_proposal');
    if (!mounted) return false;
    await repo.saveDraft(_draftKey, reviewed);
    if (mounted) widget.onReload(plan);
    return true;
  }

  Future<void> _load() async {
    try {
      final repo = context.read<TrainingProgramProvider>().repository;
      final draft = widget.startFresh ? null : await repo.draft(_draftKey);
      if (!mounted) return;
      if (draft != null && draft['revision'] != null) {
        _revision = await repo.revision(draft['program']['id'] as String);
        if (!mounted) return;
        if (draft['revision'] != _revision) {
          if (!await _reviewChanges(draft) && mounted) {
            Navigator.pop(context, false);
          }
          return;
        }
      }
      _baseline =
          draft?['baseline'] as Map<String, dynamic>? ??
          await _snapshot(widget.existing);
      if (!mounted) return;
      final previous = context.read<TrainingProgramProvider>().active;
      final runningProfile = context.read<CardioProvider>().profile;
      _runMinutes = runningProfile.planning.minutesPerSession ?? 30;
      _runningCount = runningProfile.planning.desiredDays ?? 3;
      if (widget.existing == null && previous != null) {
        _keepOptions = await repo.carryOverOptions(previous);
      }
      if (!mounted) return;
      _program =
          widget.existing ??
          TrainingProgram(
            name: context.plan('myPlan'),
            start: DateUtils.dateOnly(DateTime.now()),
            strengthGoal: previous?.strengthGoal ?? 'generalFitness',
            runningGoal:
                previous?.runningGoal ??
                runningProfile.planning.goal ??
                'runFaster',
          );
      _sports =
          widget.existing == null
              ? <String>{}
              : {
                if (_program!.hasRunning) 'running',
                ..._program!.currentSlots.map((s) => s.kind),
              };
      _available = _program!.availableDays.toSet();
      if (widget.existing != null) {
        _strengthCount =
            _program!.strengthSeries.map((s) => s.weekday).toSet().length;
        if (_program!.hasRunning) _runningCount = _program!.runningDays.length;
        if (_strengthCount == 0) _strengthCount = 3;
      }
      if (widget.initialSection != null) {
        _sports.add(widget.initialSection!);
      }
      _runningChanged = widget.existing == null || widget.refreshRunning;
      _dirtyRunning = widget.refreshRunning;
      final settings = _program!.strengthSettings;
      _manualRunning = settings['manualRunning'] == true;
      _manualStrength = settings['manualStrength'] == true;
      _strengthMinutes = settings['minutes'] as int? ?? 45;
      _dailyLimit = settings['dailyLimit'] as int? ?? 60;
      _runMinutes = settings['runMinutes'] as int? ?? _runMinutes;
      if (draft != null) {
        _hasDraft = true;
        if (draft['profiles'] case final Map values) {
          _profiles.restore(Map<String, dynamic>.from(values));
        }
        _referenceReviewed = draft['referenceReviewed'] == true;
        if (draft['timeInputs'] case final Map values) {
          _timeInputs = Map<String, dynamic>.from(values);
        }
        _reassess = draft['reassess'] == true;
        _dirtyRunning = draft['dirtyRunning'] == true;
        _manualStrength = draft['manualStrength'] == true;
        _manualRunning = draft['manualRunning'] == true;
        _strengthMinutes = draft['strengthMinutes'] as int? ?? _strengthMinutes;
        _runMinutes = draft['runMinutes'] as int? ?? _runMinutes;
        _dailyLimit = draft['dailyLimit'] as int? ?? _dailyLimit;
        _addedRuns.addAll(Set<String>.from(draft['addedRuns'] ?? []));
        _keepIds = Set.from(draft['keepIds'] ?? []);
        _effectiveFrom = DateTime.tryParse(
          draft['effectiveFrom'] as String? ?? '',
        );
        for (final e in (draft['origins'] as Map? ?? {}).entries) {
          _origins[e.key] = DateTime.parse(e.value);
        }
        _runningProfileApplied = draft['runningProfileApplied'] == true;
        _program = TrainingProgram.fromJson(
          Map<String, dynamic>.from(draft['program'] as Map),
        );
        _sports = Set<String>.from(draft['sports'] as List);
        _available = Set<int>.from(draft['available'] as List);
        _strengthCount = draft['strengthCount'] as int? ?? 3;
        _runningCount = draft['runningCount'] as int? ?? 3;
        _step = _steps.indexOf(draft['section'] as String? ?? '');
        if (_step < 0 && draft['wizardVersion'] == 2) {
          _step = draft['step'] as int? ?? 0;
          if (_sports.contains('strength') && _step >= 2) _step--;
        }
        if (draft['strengthDraft'] is Map) {
          _strengthDraft = Map<String, dynamic>.from(draft['strengthDraft']);
        } else if (draft['wizardVersion'] != 4 &&
            draft['strength'] == null &&
            draft['section'] == 'strength') {
          _strengthDraft = await repo.draft('strength-plan:${_program!.id}');
        }
        if (draft['strength'] is Map) {
          _strength = StrengthPlanProposal.fromJson(
            Map<String, dynamic>.from(draft['strength']),
          );
          _syncStrengthPreview();
        }
        _strengthMoves.addAll(
          Map<String, String>.from(draft['strengthMoves'] ?? const {}),
        );
        _strengthReplacements.addAll(
          Map<String, String>.from(draft['strengthReplacements'] ?? const {}),
        );
        _runningChanged = draft['runningChanged'] == true;
        _runningEdits = Set<String>.from(draft['runningEdits'] ?? const []);
        final savedRunning = draft['running'] as Map?;
        if (savedRunning != null) {
          final r = Map<String, dynamic>.from(savedRunning);
          _running = RunningPlanProposal.fromJson(r, planId: _program!.id);
        }
      }
      if (!mounted) return;
      _revision ??= await repo.revision(_program!.id);
      if (widget.existing != null) {
        final assigned = {
          for (final slot in widget.existing!.slots) slot.id: slot.workoutId,
        };
        for (final e in await repo.entries(
          widget.existing!,
          RunningWeekSchedule.startDate(widget.existing!.start),
          DateTime(_start.year + 2, _start.month, _start.day),
        )) {
          if (e.completed ||
              e.sessionId != null ||
              e.cardio != null && RunningReplan.isProtected(e.cardio!)) {
            _protectedEntries[e.id] = e;
          }
          if (e.cardio == null &&
              (e.splitSourceId != null ||
                  assigned[e.slotId] != e.workoutId ||
                  e.originalDate != null &&
                      dateKey(e.originalDate!) != dateKey(e.date))) {
            _protectedEntries[e.id] = e;
          }
        }
      }
      if (!mounted) return;
      _strengthMoves.removeWhere((id, _) => _protectedEntries.containsKey(id));
      _strengthReplacements.removeWhere(
        (id, _) => _protectedEntries.containsKey(id),
      );
      _pruneRemovedSlotEdits();
      _step = _step.clamp(0, _steps.length - 1);
      if (widget.initialSection == 'running' && !_program!.hasRunning) {
        _program = _program!.copyWith(
          runningDays: ProgramSplits.suggestedDays(_available, _runningCount),
        );
        _runningChanged = true;
      }
      if (_steps[_step] == 'preview' &&
          _running != null &&
          widget.existing != null) {
        _fixedRuns.addAll(
          _protectedEntries.values
              .map((e) => e.cardio)
              .whereType<ScheduledCardioWorkout>(),
        );
      }
      if (!_manualRunning && _steps.contains('running')) {
        final expiredDraft =
            _running != null &&
            _running!.request.startDate.isBefore(_start) &&
            !_running!.occurrences.any((o) => !o.date.isBefore(_start));
        if (expiredDraft) _runningChanged = _dirtyRunning = true;
        if (_steps[_step] == 'preview' &&
            (expiredDraft ||
                _expiredTarget ||
                _running == null && _needsRunningBlock)) {
          _step = _steps.indexOf('running');
        }
      }
      if (!_sharedWeek && draft == null) {
        final section = widget.initialSection;
        if (section == 'running' && !_manualRunning) {
          _chooseMode = ProfileReadiness.running(_runningProfile).isNotEmpty;
        } else if (section == 'strength' && !_manualStrength) {
          final places = context.read<TrainingProfileProvider>();
          _chooseMode =
              ProfileReadiness.strengthForGeneration(
                await repo.userProfile(),
                await places.profiles(),
              ).isNotEmpty;
        }
      }
      if (!mounted) return;
      _name.text = _program!.name;
      _target.text =
          draft?['targetText'] as String? ??
          (_program!.targetSeconds == null
              ? ''
              : CardioUnits.clock(_program!.targetSeconds!));
      _name.addListener(_persist);
      _target.addListener(_targetChanged);
      setState(() => _ready = true);
      if (!_chooseMode &&
          _steps[_step] == 'running' &&
          !_manualRunning &&
          !await _ensureProfiles({'running'}) &&
          mounted) {
        if (_profiles.closeRequested) {
          await _closeDraft();
        } else {
          _back();
        }
      }
    } catch (_) {
      if (mounted) setState(() => _error = 'error');
    }
  }

  void _targetChanged() {
    _runningChanged = true;
    _dirtyRunning = true;
    _persist();
  }

  void _pruneRemovedSlotEdits() {
    if (_strengthMoves.isEmpty && _strengthReplacements.isEmpty) return;
    final slots = {for (final slot in _program!.slots) slot.id: slot};
    bool removed(String key, String _) {
      final sep = key.lastIndexOf(':');
      if (sep < 0) return true;
      final slot = slots[key.substring(0, sep)];
      final date = DateTime.tryParse(key.substring(sep + 1));
      return slot == null || date == null || !_occursOn(slot, date);
    }

    _strengthMoves.removeWhere((key, target) {
      final date = DateTime.tryParse(target);
      return removed(key, target) ||
          date == null ||
          date.isBefore(_start) ||
          (_program!.endDate?.isBefore(date) ?? false);
    });
    _strengthReplacements.removeWhere(removed);
  }

  void _persist() {
    if (!_ready || _saved) return;
    _hasDraft = true;
    _pruneRemovedSlotEdits();
    _program = _program!.copyWith(
      name: _name.text,
      availableDays: _available.toList()..sort(),
    );
    final repo = context.read<TrainingProgramProvider>().repository;
    final data = {
      'wizardVersion': 4,
      'profiles': _profiles.toJson(),
      'referenceReviewed': _referenceReviewed,
      'timeInputs': _timeInputs,
      if (_strengthDraft != null) 'strengthDraft': _strengthDraft,
      'section': _steps.elementAtOrNull(_step),
      'revision': _revision,
      'baseline': _baseline,
      'effectiveFrom': _effectiveFrom?.toIso8601String(),
      'addedRuns': _addedRuns.toList(),
      'keepIds': _keepIds.toList(),
      'reassess': _reassess,
      'dirtyRunning': _dirtyRunning,
      'manualStrength': _manualStrength,
      'manualRunning': _manualRunning,
      'strengthMinutes': _strengthMinutes,
      'runMinutes': _runMinutes,
      'dailyLimit': _dailyLimit,
      'origins': {for (final e in _origins.entries) e.key: dateKey(e.value)},
      'strength': _strength?.toJson(),
      'strengthMoves': {..._strengthMoves},
      'strengthReplacements': {..._strengthReplacements},
      'program': _program!.toJson(),
      'sports': _sports.toList(),
      'available': _available.toList(),
      'strengthCount': _strengthCount,
      'runningCount': _runningCount,
      'step': _step,
      'runningChanged': _runningChanged,
      'runningProfileApplied': _runningProfileApplied,
      'runningEdits': _runningEdits.toList(),
      'targetText': _target.text,
      if (_running != null) 'running': _running!.toJson(),
    };
    _writes = _writes
        .then((_) async {
          await repo.saveDraft(_draftKey, data);
          _writeFailed = false;
        })
        .catchError((Object e) {
          _writeFailed = true;
          if (mounted) setState(() => _error = 'savingError');
        });
  }

  void _change(VoidCallback f, {bool running = false}) {
    setState(() {
      _error = null;
      f();
      if (running) {
        _runningChanged = true;
        _dirtyRunning = true;
      }
    });
    _persist();
  }

  void _switchStrengthMode(bool manual) {
    if (_manualStrength == manual) return;
    _change(() {
      _manualStrength = manual;
      _strength = null;
      final p = _program!;
      final settings = {...p.strengthSettings, 'manualStrength': manual};
      if (manual) settings.remove('proposal');
      _program = p.copyWith(strengthSettings: settings);
      if (manual && !_sharedWeek && _program!.strengthSeries.isEmpty) {
        _setStrengthDays(
          ProgramSplits.suggestedDays(_available, _strengthCount).toSet(),
        );
      }
    });
  }

  void _switchRunningMode(bool manual) {
    if (_manualRunning == manual) return;
    _change(() {
      _manualRunning = manual;
      final p = _program!;
      _program = p.copyWith(
        strengthSettings: {...p.strengthSettings, 'manualRunning': manual},
      );
      if (manual) {
        final saved = context.read<CardioProvider>().occurrences.where(
          (o) => o.planId == p.id,
        );
        final known = saved.map((o) => o.id).toSet();
        _addedRuns.addAll(_runningEdits.difference(known));
        _running = RunningWeekSchedule.manualProposal(
          _running,
          saved,
          _runningEdits,
        );
        _fixedRuns.clear();
      }
      // Preserve hand-picked dates so automatic scheduling can plan around them.
      if (!manual && !_program!.hasRunning) {
        _program = _program!.copyWith(
          runningDays: ProgramSplits.suggestedDays(_available, _runningCount),
        );
      }
    }, running: true);
  }

  void _setStrengthDays(Set<int> days, {String? split}) {
    final p = _program!, actual = split ?? p.split;
    final next = ProgramSplits.slots(days.toList(), actual);
    final slots = <ProgramSlot>[];
    final moved =
        p.strengthSeries.where((s) => !days.contains(s.weekday)).toList();
    for (final s in next) {
      var old =
          p.slots
              .where(
                (o) =>
                    o.kind == 'strength' &&
                    o.weekday == s.weekday &&
                    o.cycleWeek == s.cycleWeek &&
                    o.until == null,
              )
              .firstOrNull;
      if (old == null && split == null && moved.isNotEmpty) {
        old = moved
            .removeAt(0)
            .copyWith(weekday: s.weekday, cycleWeek: s.cycleWeek);
      }
      slots.add(
        old == null
            ? s
            : split == null
            ? old
            : old.copyWith(
              label: s.label,
              focus: s.focus,
              clearWorkout: old.label != s.label,
            ),
      );
    }
    final today = DateUtils.dateOnly(DateTime.now());
    for (final old in p.slots.where(
      (s) => s.kind == 'strength' && !slots.any((n) => n.id == s.id),
    )) {
      if (widget.existing != null || old.until != null) {
        slots.add(
          old.until != null
              ? old
              : old.copyWith(
                until: DateTime(today.year, today.month, today.day - 1),
              ),
        );
      }
    }
    _program = p.copyWith(
      split: actual,
      slots: [...p.slots.where((s) => s.kind != 'strength'), ...slots],
    );
  }

  List<ProgramSlot> get _currentSlots =>
      _program!.slots
          .where(
            (s) =>
                s.until == null ||
                !s.until!.isBefore(DateUtils.dateOnly(DateTime.now())),
          )
          .toList();
  Future<bool> _distribute() async {
    final days = _available.toList()..sort();
    final strengthCount = _sports.contains('strength') ? _strengthCount : 0;
    final runCount =
        _sports.contains('running') && !_manualRunning ? _runningCount : 0;
    final previous = _program!.strengthSeries.map((s) => s.weekday).toSet();
    final keepStrengthDays =
        previous.length == strengthCount && _available.containsAll(previous);
    final count = strengthCount.clamp(0, days.length);
    List<Set<String>>? generatedFocus(int frequency) {
      if (_manualStrength ||
          frequency == 0 ||
          keepStrengthDays && frequency == strengthCount) {
        return null;
      }
      final settings = _program!.strengthSettings;
      return StrengthPlanning.splitLabels(
        frequency,
        pair: settings['pair'] as String? ?? 'mixedSplit',
        secondPair: settings['secondPair'] as String?,
      ).map(StrengthPlanning.focus).toList();
    }

    final focus = generatedFocus(count);
    final lifts =
        keepStrengthDays
            ? (previous.toList()..sort())
            : focus == null
            ? ProgramSplits.suggestedDays(days, count)
            : StrengthPlanning.suggestDays(days, focus);
    // A single sport needs one time question. Only a mixed week needs
    // an additional ceiling for days with two sessions.
    if (!_combined) {
      final duration = strengthCount > 0 ? _strengthMinutes : _runMinutes;
      if (_dailyLimit < duration) _dailyLimit = duration;
    }
    final strengthBudget =
        strengthCount > 0 && !_manualStrength && _strengthMinutes > _dailyLimit
            ? _dailyLimit
            : _strengthMinutes;
    final runBudget =
        runCount > 0 && _runMinutes > _dailyLimit ? _dailyLimit : _runMinutes;
    final changedMinutes = <String, (int, int)>{
      if (strengthBudget != _strengthMinutes)
        'strength': (_strengthMinutes, strengthBudget),
      if (runBudget != _runMinutes) 'running': (_runMinutes, runBudget),
    };
    final options = RunningWeekSchedule.options(
      available: _available,
      strengthDays: lifts,
      runningCount: runCount,
      strengthMinutes: strengthBudget,
      runningMinutes: runBudget,
      dayMinutes: {for (final d in days) d: _dailyLimit},
      preferredRuns: _program!.runningDays,
      generatedFocus: generatedFocus,
      heavyDays: {
        if (keepStrengthDays)
          for (final slot in _program!.strengthSeries)
            if (slot.legHeavy) slot.weekday,
      },
    );
    if (options.isEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(context.planning('noWeekFits'))));
      setState(() => _error = 'noWeekFits');
      return false;
    }
    final first = options.first;
    final needsChoice =
        changedMinutes.isNotEmpty ||
        first.strengthDays.length != strengthCount ||
        first.runningDays.length != runCount ||
        first.combinedDays.isNotEmpty ||
        (widget.existing?.hasRunning == true &&
            widget.existing!.strengthSettings['manualRunning'] != true &&
            runCount > 0 &&
            !_program!.runningDays.toSet().containsAll(first.runningDays));
    final choice =
        needsChoice
            ? await chooseWeek(
              context,
              options,
              changedMinutes: changedMinutes,
              requestedStrength: strengthCount,
              requestedRunning: runCount,
            )
            : first;
    if (choice == null || !mounted) return false;
    _strengthMinutes = strengthBudget;
    if (runBudget != _runMinutes) {
      _runMinutes = runBudget;
      _runningChanged = _dirtyRunning = true;
    }
    if (strengthCount > 0) {
      _strengthCount = choice.strengthDays.length;
      _setStrengthDays(choice.strengthDays.toSet());
    }
    if (runCount > 0) {
      _runningCount = choice.runningDays.length;
      if (!DateUtils.isSameDay(_program!.start, widget.existing?.start) ||
          jsonEncode(_program!.runningDays) != jsonEncode(choice.runningDays)) {
        _runningChanged = true;
        _dirtyRunning = true;
      }
      _program = _program!.copyWith(runningDays: choice.runningDays);
    }
    final settings = {..._program!.strengthSettings};
    if (!_sports.contains('strength') ||
        _manualStrength ||
        settings['minutes'] != _strengthMinutes ||
        settings['count'] != _strengthCount) {
      settings.remove('proposal');
      _strength = null;
    }
    _program = _program!.copyWith(
      availableDays: days,
      strengthSettings: {
        ...settings,
        'count': _strengthCount,
        'minutes': _strengthMinutes,
        'available': days,
        'dailyLimit': _dailyLimit,
        'runMinutes': _runMinutes,
        'manualStrength': _manualStrength,
        'manualRunning': _manualRunning,
      },
    );
    if (!_sports.contains('running')) {
      _program = _program!.copyWith(runningDays: []);
      _running = null;
      _fixedRuns.clear();
      _runningEdits.clear();
      _addedRuns.clear();
      _origins.clear();
    }
    _program = _program!.copyWith(
      slots: _program!.slots.where((s) => _sports.contains(s.kind)).toList(),
    );
    if (_sports.contains('mobility') &&
        !_program!.slots.any((s) => s.kind == 'mobility')) {
      _program = _program!.copyWith(
        slots: [
          ..._program!.slots,
          ProgramSlot(weekday: days.last, label: 'mobility', kind: 'mobility'),
        ],
      );
    }
    return true;
  }

  Future<bool> _resolveWeek() async {
    final p = _program!;
    if (!p.hasRunning || _manualRunning) return true;
    final strength =
        _currentSlots
            .where((s) => s.kind == 'strength' && s.until == null)
            .toList();
    final heavy =
        strength.where((s) => s.legHeavy).map((s) => s.weekday).toSet();
    final days = strength.map((s) => s.weekday).toSet();
    final minutes = p.strengthSettings['minutes'] as int? ?? _strengthMinutes;
    final runBudget = _runMinutes > _dailyLimit ? _dailyLimit : _runMinutes;
    final conflict =
        _runMinutes > _dailyLimit ||
        p.runningDays.any(
          (d) =>
              heavy.contains(d) ||
              (days.contains(d) && minutes + _runMinutes > _dailyLimit),
        );
    if (!conflict) return true;
    final options =
        RunningWeekSchedule.options(
          available: _available,
          strengthDays: days.toList(),
          runningCount: p.runningDays.length,
          preferredRuns: p.runningDays,
          heavyDays: heavy,
          strengthMinutes: minutes,
          runningMinutes: runBudget,
          dayMinutes: {for (final d in _available) d: _dailyLimit},
        ).where((option) => option.strengthDays.length == days.length).toList();
    if (options.isEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(context.planning('noWeekFits'))));
      return false;
    }
    final choice = await chooseWeek(
      context,
      options,
      requestedStrength: days.length,
      requestedRunning: p.runningDays.length,
      changedMinutes: {
        if (runBudget != _runMinutes) 'running': (_runMinutes, runBudget),
      },
    );
    if (!mounted || choice == null) return false;
    _change(() {
      _runMinutes = runBudget;
      _program = p.copyWith(
        runningDays: choice.runningDays,
        strengthSettings: {...p.strengthSettings, 'runMinutes': runBudget},
      );
    }, running: true);
    return true;
  }

  Future<void> _preview() async {
    if (!_program!.hasRunning ||
        !_runningChanged ||
        _manualRunning ||
        (_running != null && !_dirtyRunning)) {
      return;
    }
    if (!await _ensureProfiles({'running'})) return;
    if (!mounted) return;
    final cardio = context.read<CardioProvider>();
    final p = _runningProfile;
    if (!mounted) return;
    final profile = AthleteRunningProfile.fromJson({
      ...p.toJson(),
      'weekdays': _program!.runningDays,
      'planning': {
        ...p.planning.toJson(),
        'desiredDays': _program!.runningDays.length,
        'minutesPerSession': _runMinutes,
        'dayMinutes': {
          for (final d in _available)
            '$d':
                _program!.runningBudget(
                  p,
                  d,
                  minutes: _runMinutes,
                  dailyLimit: _dailyLimit,
                ) ??
                _runMinutes,
        },
      },
    });
    final seconds = CardioUnits.parseDuration(_target.text);
    _program = _program!.copyWith(
      targetSeconds: seconds,
      clearTargetTime: seconds == null,
      clearTargetDate: _expiredTarget,
    );
    final fitness = await cardio.repository.fitness();
    if (!mounted) return;
    final constraints = await RunningReplan(
      cardio.repository,
    ).constraints(_program!, effectiveFrom: _start);
    if (!mounted) return;
    final edited = {
      for (final run
          in _running?.occurrences ?? const <ScheduledCardioWorkout>[])
        if (_runningEdits.contains(run.id)) run.id: run,
    };
    _fixedRuns
      ..clear()
      ..addAll(constraints.fixed.map((run) => edited[run.id] ?? run));
    final added =
        _running?.occurrences
            .where((o) => _addedRuns.contains(o.id))
            .toList() ??
        <ScheduledCardioWorkout>[];
    if (added.any(
      (o) =>
          o.date.isBefore(_start) ||
          (_program!.endDate?.isBefore(o.date) ?? false),
    )) {
      throw StateError('carry_over_conflict');
    }
    final generated = AdaptiveRunningPlanEngine().generate(
      profile,
      RunningPlanRequest(
        targetMeters: _program!.targetMeters,
        startDate: _start,
        targetSeconds: seconds,
        targetDate: _program!.targetDate,
        goal: _program!.runningGoal,
        fitness: fitness,
        hardTrainingDays:
            _currentSlots
                .where((s) => s.kind == 'strength' && s.legHeavy)
                .map((s) => s.weekday)
                .toList(),
      ),
      context.cardio,
      endDate: _program!.endDate,
      fixed: [
        ...added,
        ..._fixedRuns,
        for (final e in _carry)
          if (e.cardio != null) e.cardio!,
      ],
      origins: constraints.origins,
      heavyDates:
          _strength == null && widget.existing != null
              ? constraints.heavyDates
              : null,
    );
    if (generated.occurrences.isEmpty &&
        added.isEmpty &&
        _carry.every((e) => e.cardio == null) &&
        constraints.fixed.isEmpty) {
      throw StateError('no_week');
    }
    final refreshed = RunningPlanProposal(
      id: generated.id,
      request: generated.request,
      baseWeeks: generated.baseWeeks,
      warnings: generated.warnings,
      occurrences: [
        ...generated.occurrences,
        ...added,
        for (final run in _fixedRuns)
          if (edited.containsKey(run.id) && !_addedRuns.contains(run.id)) run,
      ]..sort((a, b) => a.date.compareTo(b.date)),
    );
    final previous =
        _running ??
        RunningPlanProposal(
          id: _program!.id,
          request: generated.request,
          baseWeeks: 0,
          warnings: const [],
          occurrences:
              cardio.occurrences
                  .where(
                    (o) =>
                        o.planId == _program!.id &&
                        !RunningReplan.isProtected(o),
                  )
                  .toList(),
        );
    _running = RunningWeekSchedule.reconcileEdits(
      previous,
      refreshed,
      _runningEdits,
      origins: _origins,
    );
    _dirtyRunning = false;
    if (mounted) setState(() {});
  }

  List<ScheduledCardioWorkout> get _manualOccurrences {
    final current =
        _running?.occurrences ??
        context.read<CardioProvider>().occurrences.where(
          (o) => o.planId == _program!.id,
        );
    return current
        .where(
          (o) =>
              o.status == 'planned' &&
              o.sessionId == null &&
              !o.date.isBefore(_start) &&
              !(_program!.endDate?.isBefore(o.date) ?? false),
        )
        .toList()
      ..sort((a, b) => a.date.compareTo(b.date));
  }

  Future<void> _editRun(ScheduledCardioWorkout o) async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder:
            (_) => PlannedCardioScreen(
              entry: ProgramEntry(
                id: o.id,
                planId: o.planId,
                date: o.date,
                name: o.workout.name,
                kind: 'running',
                cardio: o,
                completed: o.status == 'completed',
                sessionId: o.sessionId,
              ),
              preview: true,
              profile: _runningProfile,
              onSave: (workout) async {
                final proposal = _running;
                final items =
                    proposal?.occurrences ??
                    context
                        .read<CardioProvider>()
                        .occurrences
                        .where((e) => e.planId == _program!.id)
                        .toList();
                _change(() {
                  _runningEdits.add(o.id);
                  _runningChanged = true;
                  _running = RunningPlanProposal(
                    id: proposal?.id ?? _program!.id,
                    request:
                        proposal?.request ??
                        RunningPlanRequest(
                          targetMeters: _program!.targetMeters,
                          startDate: _start,
                        ),
                    baseWeeks: proposal?.baseWeeks ?? 0,
                    warnings: proposal?.warnings ?? [],
                    occurrences: [
                      for (final e in items)
                        e.id == o.id
                            ? ScheduledCardioWorkout(
                              id: e.id,
                              planId: e.planId,
                              date: e.date,
                              workout: workout,
                              locked:
                                  e.locked ||
                                  !isRunTargetChange(e.workout, workout),
                              status: e.status,
                              sessionId: e.sessionId,
                            )
                            : e,
                    ],
                  );
                });
              },
            ),
      ),
    );
  }

  void _back() {
    if (_busy) return;
    if (_step > 0) {
      _change(() => _step--);
    } else {
      _closeDraft();
    }
  }

  Future<void> _closeDraft() async {
    _profiles.closeRequested = false;
    if (_busy) return;
    if (!_hasDraft || _saved) {
      Navigator.pop(context, _saved);
      return;
    }
    _persist();
    setState(() => _busy = true);
    await _writes;
    if (!mounted) return;
    if (_writeFailed) {
      setState(() {
        _busy = false;
        _error = 'savingError';
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(context.planning('savingError')),
          action: SnackBarAction(
            label: context.plan('retry'),
            onPressed: _closeDraft,
          ),
        ),
      );
      return;
    }
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(context.planning('draftSaved'))));
    Navigator.pop(context, false);
  }

  Future<void> _reloadSaved() async {
    final store = context.read<TrainingProgramProvider>();
    final workouts = context.read<WorkoutProvider>();
    final cardio = context.read<CardioProvider>();
    final exercises = context.read<ExerciseProvider?>();
    final places = context.read<TrainingProfileProvider?>();
    if (_profiles.places != null) await places?.reload();
    if (places?.error != null && _profiles.places != null) {
      throw StateError('reload');
    }
    await store.load();
    if (store.error != null || store.active?.id != _program!.id) {
      throw StateError('reload');
    }
    await workouts.loadWorkouts();
    await exercises?.loadExercises();
    await cardio.load();
    if (workouts.error != null || cardio.error != null) {
      throw StateError('reload');
    }
    if (mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(context.plan('planSaved'))));
      widget.onApplied?.call(_start);
      Navigator.pop(context, true);
    }
  }

  Future<void> _next({bool strengthReady = false}) async {
    if (_busy) return;
    if (!strengthReady && !_saved && _form.currentState?.validate() != true) {
      return;
    }
    final step = _steps[_step];
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (_saved) {
        await _measure('refresh', _reloadSaved);
        return;
      }
      if (step == 'interests') {
        if (_sports.isEmpty || _available.isEmpty) {
          setState(
            () => _error = _sports.isEmpty ? 'chooseSport' : 'dayRequired',
          );
          return;
        }
        if (_carry.length != _keepIds.length ||
            _carry.any(
              (e) => !_sports.contains(e.kind) || e.date.isBefore(_start),
            )) {
          setState(() => _error = 'keepConflict');
          return;
        }
        if (!await _distribute() || !mounted) return;
      }
      if (step == 'strength' &&
          _manualStrength &&
          _currentSlots.any(
            (s) => s.kind == 'strength' && s.workoutId == null,
          )) {
        setState(() => _error = 'missingWorkouts');
        return;
      }
      if (step == 'running' && _manualRunning) {
        final weekdays = {
          for (final run in _manualOccurrences) run.date.weekday,
          for (final e in _carry)
            if (e.cardio != null) e.date.weekday,
        };
        if (weekdays.isEmpty) {
          setState(() => _error = 'addRunFirst');
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(context.planning('addRunFirst'))),
          );
          return;
        }
        _program = _program!.copyWith(runningDays: weekdays.toList()..sort());
      }
      if (step == 'running' &&
          !_manualRunning &&
          (!_program!.hasRunning ||
              _program!.runningDays.length > 6 ||
              !_available.containsAll(_program!.runningDays))) {
        setState(() => _error = 'dayRequired');
        return;
      }
      if (step == 'running' &&
          !_manualRunning &&
          (_expiredTarget || _needsRunningBlock && _running == null)) {
        _runningChanged = _dirtyRunning = true;
      }
      if (step != 'preview' && (_program!.endDate?.isBefore(_start) ?? false)) {
        final end = await showDatePicker(
          context: context,
          helpText: context.plan('endDate'),
          initialDate: _start.add(const Duration(days: 90)),
          firstDate: _start,
          lastDate: DateTime(2100),
        );
        if (!mounted || end == null) return;
        _change(
          () => _program = _program!.copyWith(endDate: end),
          running: _program!.hasRunning,
        );
      }
      if (step != 'preview') {
        final next = _steps[_step + 1];
        if (next == 'running' &&
            !_manualRunning &&
            !await _ensureProfiles({'running'})) {
          return;
        }
        if (!mounted) return;
        if (next == 'preview' && !await _resolveWeek()) return;
        if (!mounted) return;
        if (next == 'preview') {
          await _measure('generate', _preview);
          if (!mounted || _requiresPreview || _profiles.closeRequested) return;
        }
        _change(() => _step++);
        return;
      }
      if (_program!.endDate?.isBefore(_start) ?? false) {
        setState(() => _error = 'invalidPlanRange');
        return;
      }
      if (_program!.days.isEmpty) {
        setState(() => _error = 'emptyPlanHint');
        return;
      }
      if (_generatedStrength != null &&
          (!_generatedStrength!.ready || !_generatedStrength!.reviewed)) {
        setState(() => _error = 'reviewRequired');
        return;
      }
      if (!await _ensureProfiles(_requiredSports) || !mounted) return;
      if (_program!.hasRunning &&
          !_manualRunning &&
          _runningChanged &&
          (_running == null || _dirtyRunning)) {
        await _measure('generate', _preview);
        if (mounted) _persist();
        return;
      }
      if (_carry.any(
        (e) =>
            e.date.isBefore(_start) ||
            (_program!.endDate?.isBefore(e.date) ?? false),
      )) {
        setState(() => _error = 'keepConflict');
        return;
      }
      final repo = context.read<TrainingProgramProvider>().repository;
      final locale = Localizations.localeOf(context).languageCode;
      await _writes;
      if (!mounted) return;
      await _measure(
        'save',
        () => repo.save(
          _program!.copyWith(name: _name.text),
          running: _runningChanged ? _running : null,
          strength: _generatedStrength,
          locale: locale,
          strengthMoves: _strengthMoves,
          strengthReplacements: _strengthReplacements,
          runningEdits: _runningEdits,
          runningOrigins: _origins,
          manualRunning: _manualRunning,
          carryOver: _carry,
          profiles: _profiles.changes(_sports),
          expectedRevision: _revision,
          draftId: _draftKey,
          effectiveFrom: _effectiveFrom,
        ),
      );
      _saved = true;
      if (mounted) await _measure('refresh', _reloadSaved);
    } catch (error, stack) {
      if (!mounted) return;
      if (!_saved && error is StateError && error.message == 'stale_proposal') {
        try {
          final repo = context.read<TrainingProgramProvider>().repository;
          _persist();
          await _writes;
          if (_writeFailed) throw StateError('draft_failed');
          final draft = await repo.draft(_draftKey);
          if (mounted && draft != null && await _reviewChanges(draft)) return;
          if (!mounted) return;
        } catch (refreshError) {
          if (!mounted) return;
          setState(() => _error = 'savingError');
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(context.planning('savingError'))),
          );
          return;
        }
      } else {
        debugPrint('Plan $step failed: $error\n$stack');
      }
      final message =
          _saved
              ? 'savedReload'
              : switch (error) {
                StateError(message: 'no_week') => 'noWeekFits',
                StateError(message: 'stale_proposal') => 'stalePlan',
                StateError(message: 'carry_over_conflict') => 'keepConflict',
                _ => 'savingError',
              };
      setState(() => _error = message);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(context.planning(message))));
    } finally {
      if (mounted) {
        setState(() => _busy = false);
        if (_profiles.closeRequested) await _closeDraft();
      }
    }
  }

  /// Manually assigned workouts replace their generated draft, including its
  /// readiness check; an unused reduced draft must not block activation.
  StrengthPlanProposal? get _generatedStrength =>
      _strength == null
          ? null
          : StrengthPlanProposal(
            workouts:
                _strength!.workouts
                    .where(
                      (w) => _program!.slots.any(
                        (s) => s.id == w.slotId && s.workoutId == null,
                      ),
                    )
                    .toList(),
          );

  Set<String> get _requiredSports => {
    if (_generatedStrength?.workouts.isNotEmpty == true) 'strength',
    if (_program!.hasRunning && _runningChanged && !_manualRunning) 'running',
  };

  Future<void> _skipSport(String sport) async {
    if (widget.existing != null && widget.initialSection == sport) {
      await _closeDraft();
      return;
    }
    if (sport == 'running') {
      await context.read<TrainingProgramProvider>().repository.saveDraft(
        'running-plan:${_program!.id}',
        _program!.toJson(),
      );
      if (!mounted) return;
    }
    _change(() {
      _sports.remove(sport);
      if (sport == 'running') {
        _program = _program!.copyWith(runningDays: []);
        _running = null;
      } else {
        _program = _program!.copyWith(
          slots: _program!.slots.where((s) => s.kind != sport).toList(),
        );
        if (sport == 'strength') _strength = null;
      }
      _step = 0;
    });
  }

  void _syncStrengthPreview() {
    _program = _program!.copyWith(
      strengthSettings: {
        ..._program!.strengthSettings,
        'proposal': _strength!.toJson(),
      },
    );
  }

  void _strengthComplete(StrengthSetupResult result) {
    final changedLoad =
        _combined &&
        !_manualRunning &&
        _sharedWeek &&
        !setEquals(
          _currentSlots
              .where((s) => s.kind == 'strength' && s.legHeavy)
              .map((s) => s.weekday)
              .toSet(),
          result.slots.where((s) => s.legHeavy).map((s) => s.weekday).toSet(),
        );
    _change(() {
      _strengthDraft = null;
      _strengthMinutes = result.settings['minutes'] as int;
      _strengthCount = result.settings['count'] as int;
      final formerIds =
          widget.existing?.strengthSeries.map((s) => s.id).toSet();
      final regenerated =
          formerIds != null &&
          !result.slots.any((s) => formerIds.contains(s.id));
      _strength = result.proposal;
      _program = _program!.copyWith(
        strengthGoal: result.goal,
        strengthSettings: {
          ..._program!.strengthSettings,
          ...result.settings,
          'proposal': result.proposal.toJson(),
        },
        slots: [
          ..._program!.slots.where(
            (s) =>
                s.kind != 'strength' ||
                s.until != null && (!regenerated || s.from == s.until),
          ),
          ...result.slots,
        ],
      );
    }, running: changedLoad);
    _next(strengthReady: true);
  }

  Future<bool> _ensureProfiles(Set<String> sports) async {
    for (final sport in sports.where(
      (s) => s == 'strength' || s == 'running',
    )) {
      if (!mounted) return false;
      final cardio = context.read<CardioProvider>();
      final repo = context.read<TrainingProgramProvider>().repository;
      final places = context.read<TrainingProfileProvider>();
      Future<bool> ready() async =>
          sport == 'running'
              ? ProfileReadiness.running(_runningProfile).isEmpty
              : ProfileReadiness.strength(
                _profiles.user ?? await repo.userProfile(),
                _profiles.availablePlaces(await places.profiles()),
              ).isEmpty;
      if (await ready() && !(sport == 'running' && _reassess)) {
        if (sport == 'running' &&
            widget.existing?.hasRunning != true &&
            !_runningProfileApplied) {
          _useRunningProfile(_runningProfile);
        }
        continue;
      }
      if (!mounted) return false;
      final completed = await Navigator.push<bool>(
        context,
        MaterialPageRoute(
          builder:
              (_) =>
                  sport == 'running'
                      ? CardioProfileScreen(
                        provider: cardio,
                        setupRepository: repo,
                        planDraft: _profiles,
                        reassess: _reassess,
                        planDays: _available.toList(),
                        planCount: _runningCount.clamp(1, _available.length),
                        planMinutes: _runMinutes,
                        dailyLimit: _dailyLimit,
                        offerReplan: false,
                      )
                      : StrengthProfileScreen(planDraft: _profiles),
        ),
      );
      if (!mounted) return false;
      if (_profiles.closeRequested) return false;
      if (completed != true || !await ready()) {
        if (mounted) setState(() => _error = 'profileRequired');
        return false;
      }
      if (sport == 'running') {
        if (_reassess || widget.existing?.hasRunning != true) {
          _useRunningProfile(_runningProfile);
        }
        _referenceReviewed = true;
        _reassess = false;
        _dirtyRunning = true;
        _runningChanged = true;
      }
    }
    return true;
  }

  void _useRunningProfile(AthleteRunningProfile profile) {
    if (!_sharedWeek &&
        widget.existing?.hasRunning != true &&
        !_runningProfileApplied) {
      final compatible = _available.intersection(profile.weekdays.toSet());
      _runningCount = profile.planning.desiredDays ?? _runningCount;
      _runMinutes = profile.planning.minutesPerSession ?? _runMinutes;
      if (compatible.length >= _runningCount) {
        final strengthDays =
            _currentSlots
                .where((s) => s.kind == 'strength')
                .map((s) => s.weekday)
                .toSet();
        _program = _program!.copyWith(
          runningDays: ProgramSplits.suggestedDays(
            compatible,
            _runningCount,
            avoid: strengthDays,
          ),
          strengthSettings: {
            ..._program!.strengthSettings,
            'runMinutes': _runMinutes,
          },
        );
      }
    }
    _runningProfileApplied = true;
    if (widget.existing?.hasRunning != true && _program!.runningGoal.isEmpty) {
      _program = _program!.copyWith(
        runningGoal: profile.planning.goal ?? 'runFaster',
      );
    }
    _dirtyRunning = true;
  }

  Future<void> _editRunningProfile({bool referenceOnly = false}) async {
    final cardio = context.read<CardioProvider>();
    final planDays = _available.toList();
    final changed = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder:
            (_) => CardioProfileScreen(
              provider: cardio,
              setupRepository:
                  context.read<TrainingProgramProvider>().repository,
              initialQuestion: referenceOnly ? 'reference' : null,
              planDraft: _profiles,
              planDays: planDays,
              planCount: _runningCount.clamp(1, planDays.length),
              planMinutes: _runMinutes,
              dailyLimit: _dailyLimit,
              offerReplan: false,
            ),
      ),
    );
    if (!mounted) return;
    if (_profiles.closeRequested) return _closeDraft();
    if (changed != true) return;
    _change(() {
      _referenceReviewed = true;
      _timeInputs = null;
      _runningProfileApplied = true;
    }, running: true);
  }

  Future<void> _assign(ProgramSlot s) async {
    final id = await Navigator.push<String>(
      context,
      MaterialPageRoute(
        builder:
            (_) =>
                TrainingLibraryScreen(initialSport: s.kind, pickWorkout: true),
      ),
    );
    if (id != null && mounted) {
      _change(
        () =>
            _program = _program!.copyWith(
              slots:
                  _program!.slots
                      .map((o) => o.id == s.id ? o.copyWith(workoutId: id) : o)
                      .toList(),
            ),
      );
    }
  }

  Future<void> _editSlot(ProgramSlot slot) async {
    final result = await editStrengthFocus(context, slot);
    if (result != null && mounted) {
      _change(
        () =>
            _program = _program!.copyWith(
              slots: [
                for (final s in _program!.slots) s.id == slot.id ? result : s,
              ],
            ),
      );
    }
  }

  Widget _choice(
    String title,
    String value,
    List<String> values,
    ValueChanged<String> apply,
  ) => Card(
    child: ListTile(
      title: Text(context.plan(title)),
      subtitle: Text(planLabel(context, value)),
      trailing: const Icon(Icons.chevron_right),
      onTap: () async {
        final v = await choosePlanValue(context, title, values, value);
        if (v != null && mounted && v != value) {
          _change(() => apply(v), running: true);
        }
      },
    ),
  );
  Widget _slot(ProgramSlot s) {
    final workout =
        context
            .watch<WorkoutProvider>()
            .workouts
            .where((w) => w.canonicalId == s.workoutId)
            .firstOrNull;
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: GoalIcon(s.kind),
      title: Text(planLabel(context, s.label)),
      subtitle: Text(
        '${DateFormat.E(Localizations.localeOf(context).toString()).format(DateTime(2024, 1, s.weekday))}${s.cycleWeek == 0 ? '' : ' · ${context.plan('weekNumber')} ${s.cycleWeek}'} · ${workout?.name ?? context.plan('assignWorkout')}',
      ),
      trailing: IconButton(
        tooltip: context.plan('assignWorkout'),
        icon: const Icon(Icons.fitness_center),
        onPressed: () => _assign(s),
      ),
      onTap: () => s.kind == 'strength' ? _editSlot(s) : _assign(s),
    );
  }

  Future<void> _reviewStrength(
    StrengthWorkoutDraft draft, {
    Widget? planActions,
  }) async {
    final places = _profiles.availablePlaces(
      await context.read<TrainingProfileProvider>().profiles(),
    );
    if (!mounted) return;
    final result = await Navigator.push<StrengthWorkoutDraft>(
      context,
      MaterialPageRoute(
        builder:
            (_) => StrengthProposalScreen(
              workout: draft,
              places: places,
              planActions: planActions,
            ),
      ),
    );
    if (result != null && mounted) {
      _change(() {
        _strength = StrengthPlanProposal(
          workouts: [
            for (final w in _strength!.workouts)
              w.slotId == result.slotId ? result : w,
          ],
        );
        _syncStrengthPreview();
      });
    }
  }

  // A split, replacement or move supersedes its original appointment.
  // Regenerating a series can give the same weekday a new ID.
  bool _isReplacedInPreview(ProgramSlot slot, String id, DateTime date) {
    final existing = widget.existing;
    if (existing == null) return false;
    for (final e in _protectedEntries.values) {
      if (e.splitSourceId == id) return true;
      if (slot.until != null ||
          e.kind != slot.kind ||
          e.slotId == slot.id ||
          !DateUtils.isSameDay(e.originalDate ?? e.date, date)) {
        continue;
      }
      if (_program!.strengthSeries.any((s) => s.id == e.slotId)) continue;
      if (existing.slots.any(
        (old) =>
            old.id == e.slotId &&
            old.until == null &&
            old.weekday == slot.weekday &&
            old.cycleWeek == slot.cycleWeek,
      )) {
        return true;
      }
    }
    return false;
  }

  bool _occursOn(ProgramSlot slot, DateTime date) {
    final p = _program!;
    final firstMonday = DateTime(
      p.start.year,
      p.start.month,
      p.start.day - p.start.weekday + 1,
    );
    final week = calendarDays(date, firstMonday) ~/ 7;
    return !date.isBefore(_start) &&
        !(p.endDate?.isBefore(date) ?? false) &&
        slot.weekday == date.weekday &&
        (slot.cycleWeek == 0 || slot.cycleWeek == week % 2 + 1) &&
        !(slot.from?.isAfter(date) ?? false) &&
        !(slot.until?.isBefore(date) ?? false);
  }

  List<ProgramEntry> _strengthPreviewEntries(DateTime monday) {
    final p = _program!, result = <ProgramEntry>[];
    final horizon = DateTime(monday.year, monday.month, monday.day + 7);
    final dates = <DateTime>{
      for (
        var d = monday;
        d.isBefore(horizon);
        d = DateTime(d.year, d.month, d.day + 1)
      )
        if (!d.isBefore(_start)) d,
      for (final move in _strengthMoves.entries)
        if (calendarDays(DateTime.parse(move.value), monday) >= 0 &&
            calendarDays(DateTime.parse(move.value), monday) < 7)
          if (DateTime.tryParse(move.key.split(':').last)
              case final DateTime original)
            original,
    };
    for (final date in dates) {
      for (final slot in p.slots.where((s) => _occursOn(s, date))) {
        final id = '${slot.id}:${dateKey(date)}';
        final target =
            _strengthMoves[id] == null
                ? date
                : DateTime.parse(_strengthMoves[id]!);
        if (calendarDays(target, monday) < 0 ||
            calendarDays(target, monday) >= 7) {
          continue;
        }
        if (_isReplacedInPreview(slot, id, date)) continue;
        final protected = _protectedEntries[id];
        if (protected != null) {
          result.add(protected);
          continue;
        }
        final draft =
            _generatedStrength?.workouts
                .where((w) => w.slotId == slot.id)
                .firstOrNull;
        final assigned =
            context
                .read<WorkoutProvider>()
                .workouts
                .where(
                  (w) =>
                      w.canonicalId ==
                      (_strengthReplacements[id] ?? slot.workoutId),
                )
                .firstOrNull;
        result.add(
          ProgramEntry(
            id: id,
            planId: p.id,
            date: target,
            originalDate: date,
            name: assigned?.name ?? draft?.name ?? slot.label,
            kind: slot.kind,
            slotId: slot.id,
            workoutId: _strengthReplacements[id] ?? slot.workoutId ?? draft?.id,
          ),
        );
      }
    }
    return result;
  }

  String? _proposalSummary(ProgramEntry e) {
    if (_strengthReplacements.containsKey(e.id)) return null;
    final w =
        _generatedStrength?.workouts
            .where((w) => w.slotId == e.slotId)
            .firstOrNull;
    if (w == null || w.variants.isEmpty) return null;
    String range(List<int> values) {
      values.sort();
      return values.first == values.last
          ? '${values.first}'
          : '${values.first}–${values.last}';
    }

    final count = range([for (final v in w.variants) v.exercises.length]);
    final duration = range([
      for (final v in w.variants) (v.estimatedSeconds / 60).ceil(),
    ]);
    return '$count ${context.strength('exercises')} · ~$duration min';
  }

  Future<void> _choosePreviewDate(ProgramEntry e) async {
    if (e.date.isBefore(_start) ||
        (_program!.endDate?.isBefore(_start) ?? false)) {
      return;
    }
    final date = await showDatePicker(
      context: context,
      initialDate: e.date,
      firstDate: _start,
      lastDate: _program!.endDate ?? DateTime(2100),
    );
    if (date != null && mounted) _movePreview(e, date);
  }

  Future<void> _movePreview(ProgramEntry e, DateTime date) async {
    if (_busy ||
        DateUtils.isSameDay(e.date, date) ||
        date.isBefore(_start) ||
        (_program!.endDate?.isBefore(date) ?? false) ||
        e.completed ||
        e.sessionId != null ||
        _keepIds.contains(e.id) ||
        _protectedEntries.containsKey(e.id)) {
      return;
    }
    DateTime monday(DateTime d, int offset) =>
        DateTime(d.year, d.month, d.day + offset - d.weekday + 1);
    final weeks = {
      for (final d in [date, e.date])
        for (final offset in [-7, 0, 7]) monday(d, offset),
    };
    final target = await chooseMoveTarget(
      context,
      _program!,
      e,
      date,
      weeks.expand(_previewEntries).toList(),
      protectedIds: {..._keepIds, ..._protectedEntries.keys},
    );
    if (!mounted || target == null || _busy) return;
    final previousMoves = Map<String, String>.from(_strengthMoves),
        previousRunning = _running;
    final previousOrigins = {..._origins};
    final wasRunningChanged = _runningChanged;
    final previousRunningEdits = {..._runningEdits};
    void move(ProgramEntry e, DateTime date) {
      if (e.cardio == null) {
        _strengthMoves[e.id] = dateKey(date);
      } else {
        _origins.putIfAbsent(e.id, () => e.date);
        _runningEdits.add(e.id);
        final source = _running;
        final items =
            source?.occurrences ??
            context
                .read<CardioProvider>()
                .occurrences
                .where((o) => o.planId == _program!.id)
                .toList();
        _running = RunningPlanProposal(
          id: source?.id ?? _program!.id,
          request:
              source?.request ??
              RunningPlanRequest(
                targetMeters: _program!.targetMeters,
                startDate: _start,
              ),
          baseWeeks: source?.baseWeeks ?? 0,
          warnings: source?.warnings ?? [],
          occurrences: [
            for (final o in items)
              o.id == e.id
                  ? ScheduledCardioWorkout(
                    id: o.id,
                    planId: o.planId,
                    date: date,
                    workout: o.workout,
                    locked: true,
                    status: o.status,
                    sessionId: o.sessionId,
                  )
                  : o,
          ],
        );
        _runningChanged = true;
      }
    }

    _change(() {
      move(e, date);
      if (e.id != target.id) move(target, e.date);
    });
    final confirmedRunning = _running;
    final confirmedMoves = jsonEncode(_strengthMoves);
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(context.strength('moved')),
        action: SnackBarAction(
          label: context.strength('undoMove'),
          onPressed: () {
            if (!mounted ||
                _busy ||
                _saved ||
                _running != confirmedRunning ||
                jsonEncode(_strengthMoves) != confirmedMoves) {
              return;
            }
            _change(() {
              _origins
                ..clear()
                ..addAll(previousOrigins);
              _strengthMoves = previousMoves;
              _running = previousRunning;
              _runningChanged = wasRunningChanged;
              _runningEdits = previousRunningEdits;
            });
          },
        ),
      ),
    );
  }

  List<ProgramEntry> _previewEntries(DateTime monday) {
    final p = _program!;
    final running =
        _running?.occurrences ??
        context
            .read<CardioProvider>()
            .occurrences
            .where(
              (e) =>
                  e.planId == p.id &&
                  (p.hasRunning ||
                      e.date.isBefore(_start) ||
                      RunningReplan.isProtected(e)),
            )
            .toList();
    final strengthEntries = _strengthPreviewEntries(monday);
    for (final kept in _carry.where(
      (e) =>
          e.cardio == null &&
          calendarDays(e.date, monday) >= 0 &&
          calendarDays(e.date, monday) < 7,
    )) {
      final same = strengthEntries.where(
        (e) => e.kind == kept.kind && !_protectedEntries.containsKey(e.id),
      );
      final replaced =
          same.where((e) => e.date == kept.date).firstOrNull ??
          same.firstOrNull;
      if (replaced != null) strengthEntries.remove(replaced);
    }
    final entries = <ProgramEntry>[
      ...strengthEntries.where(
        (e) =>
            calendarDays(e.date, monday) >= 0 &&
            calendarDays(e.date, monday) < 7,
      ),
      for (final e in _protectedEntries.values)
        if (e.cardio == null &&
            !strengthEntries.any((item) => item.id == e.id) &&
            calendarDays(e.date, monday) >= 0 &&
            calendarDays(e.date, monday) < 7)
          e,
      for (final e in _carry)
        if (calendarDays(e.date, monday) >= 0 &&
            calendarDays(e.date, monday) < 7)
          e,
      for (final o in [
        ...running,
        for (final f in _fixedRuns)
          if (!running.any((r) => r.id == f.id)) f,
      ])
        if (calendarDays(o.date, monday) >= 0 &&
            calendarDays(o.date, monday) < 7 &&
            (p.endDate == null || !o.date.isAfter(p.endDate!)))
          (_runningEdits.contains(o.id) ? null : _protectedEntries[o.id]) ??
              ProgramEntry(
                id: o.id,
                planId: p.id,
                date: o.date,
                name: o.workout.name,
                kind: 'running',
                cardio: o,
                completed: o.status == 'completed',
                sessionId: o.sessionId,
              ),
    ];
    return entries;
  }

  // The recurring week is already checked by _resolveWeek. Recheck only
  // weeks whose actual dates differ, including dates outside the visible month.
  CalendarConflict? _calendarConflict() {
    final p = _program!;
    final start = _start;
    final exceptions = {
      for (final e in [..._carry, ..._protectedEntries.values]) e.date,
      for (final day in _strengthMoves.values) DateTime.parse(day),
      for (final slot in p.slots)
        if (slot.from != null && slot.from == slot.until) slot.from!,
      for (final o
          in _manualRunning && p.hasRunning
              ? _manualOccurrences
              : _running?.occurrences ?? const <ScheduledCardioWorkout>[])
        if (_manualRunning ||
            _addedRuns.contains(o.id) ||
            _runningEdits.contains(o.id))
          o.date,
    };
    final days =
        exceptions
            .where(
              (d) =>
                  !d.isBefore(start) &&
                  !(p.endDate?.isBefore(d) ?? false) &&
                  !_acceptedFixedDays.contains(d),
            )
            .toSet();
    if (days.isEmpty) return null;
    final weeks = {
      for (final d in days) DateTime(d.year, d.month, d.day - d.weekday + 1),
    };
    final entries =
        weeks
            .expand(_previewEntries)
            .where((e) => days.contains(e.date))
            .toList();
    // Both sports may already have fixed entries in the active calendar.
    final changedDays = {
      for (final e in entries)
        if (!_protectedEntries.containsKey(e.id)) e.date,
    };
    final previous = context.read<TrainingProgramProvider>().active;
    final source = previous?.slots.where(
      (s) => !p.slots.any((slot) => slot.id == s.id),
    );
    return PlanCalendarConflicts.first(
      source == null ? p : p.copyWith(slots: [...p.slots, ...source]),
      entries.where((e) => changedDays.contains(e.date)).toList(),
    );
  }

  void _reviewConflict(CalendarConflict conflict) {
    final d = conflict.date;
    reviewCalendarConflict(
      context,
      conflict,
      plan: _program!,
      start: _start,
      neighbors: [
        for (final offset in [-7, 0, 7])
          ..._previewEntries(
            DateTime(d.year, d.month, d.day - d.weekday + 1 + offset),
          ),
      ],
      canMove: _canMove,
      onMove: _movePreview,
      onChooseDate: _choosePreviewDate,
      onEdit:
          () => _change(() {
            _acceptedFixedDays.clear();
            _step = 0;
          }),
      onKeepFixed: () => setState(() => _acceptedFixedDays.add(d)),
    );
  }

  void _showPreviewWeek(DateTime date) {
    setState(() {
      _previewStartWeek = calendarDays(date, _previewMonday(0)) ~/ 7;
      if (_previewStartWeek < 0) _previewStartWeek = 0;
      _previewWeeks = _previewStartWeek + 4;
    });
  }

  Widget _weekPreview(int week) {
    final p = _program!;
    final monday = _previewMonday(week);
    final entries = _previewEntries(monday);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (entries.any(
          (e) => planPlacementWarning(p, e, e.date, entries) != null,
        ))
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(context.planning('strengthOverlap')),
          ),
        PlanWeekBlock(
          monday: monday,
          planStart: _start,
          planEnd: p.endDate,
          entries: entries,
          onAdd: _addPreview,
          onMove: _movePreview,
          canMove: _canMove,
          onAccessibleMove: _choosePreviewDate,
          entryBuilder:
              (e) => PlanWorkoutTile(
                entry: e,
                units: _runningProfile.units,
                profile: _runningProfile,
                detail: _proposalSummary(e),
                onTap: () => _openPreviewEntry(e),
              ),
        ),
      ],
    );
  }

  Future<void> _replacePreviewStrength(ProgramEntry e) async {
    final id = await Navigator.push<String>(
      context,
      MaterialPageRoute(
        builder:
            (_) =>
                TrainingLibraryScreen(initialSport: e.kind, pickWorkout: true),
      ),
    );
    if (id == null || !mounted) return;
    _change(() => _strengthReplacements[e.id] = id);
  }

  Future<void> _openPreviewEntry(ProgramEntry e) async {
    if (e.cardio != null) {
      if (e.sessionId != null ||
          e.completed ||
          _keepIds.contains(e.id) ||
          _protectedEntries.containsKey(e.id)) {
        await Navigator.push(
          context,
          MaterialPageRoute(
            builder:
                (_) => PlannedCardioScreen(
                  profile: _runningProfile,
                  entry: e,
                  preview: true,
                  readOnly: true,
                ),
          ),
        );
        return;
      }
      await _editRun(e.cardio!);
      return;
    }
    final Widget? actions =
        _protectedEntries.containsKey(e.id) || _keepIds.contains(e.id)
            ? null
            : OutlinedButton.icon(
              icon: const Icon(Icons.swap_horiz),
              label: Text(context.strength('replaceWorkout')),
              onPressed: () async {
                Navigator.pop(context);
                await _replacePreviewStrength(e);
              },
            );
    final proposed =
        _generatedStrength?.workouts
            .where((w) => w.slotId == e.slotId)
            .firstOrNull;
    if (proposed != null &&
        !_strengthReplacements.containsKey(e.id) &&
        !_protectedEntries.containsKey(e.id)) {
      await _reviewStrength(proposed, planActions: actions);
      return;
    }
    final assigned =
        context
            .read<WorkoutProvider>()
            .workouts
            .where((w) => w.canonicalId == e.workoutId)
            .firstOrNull;
    if (assigned != null) {
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder:
              (_) => WorkoutDetailScreen(
                workout: assigned,
                planActions: actions,
                previewOnly: true,
              ),
        ),
      );
      return;
    }
    final draft =
        _generatedStrength?.workouts
            .where((w) => w.slotId == e.slotId)
            .firstOrNull;
    if (draft != null) {
      await _reviewStrength(draft, planActions: actions);
    } else if (!_protectedEntries.containsKey(e.id)) {
      await _replacePreviewStrength(e);
    }
  }

  Future<void> _addPreview(DateTime date, {String? onlySport}) async {
    final p = _program!;
    if (date.isBefore(_start) ||
        (p.endDate != null && date.isAfter(p.endDate!))) {
      return;
    }
    final choices = _sports.toList();
    if (choices.isEmpty) return;
    final sport =
        onlySport ??
        await choosePlanValue(context, 'typeQuestion', choices, choices.first);
    if (sport == null || !mounted) return;
    if (sport != 'running') {
      final workoutId = await Navigator.push<String>(
        context,
        MaterialPageRoute(
          builder:
              (_) =>
                  TrainingLibraryScreen(initialSport: sport, pickWorkout: true),
        ),
      );
      if (workoutId == null || !mounted) return;
      final s = ProgramSlot(
        weekday: date.weekday,
        kind: sport,
        workoutId: workoutId,
        label: sport == 'strength' ? 'fullBody' : 'mobility',
        from: date,
        until: date,
      );
      _change(
        () => _program = _program!.copyWith(slots: [..._program!.slots, s]),
      );
      return;
    }
    final cardio = context.read<CardioProvider>();
    final workout = await Navigator.push<CardioWorkout>(
      context,
      MaterialPageRoute(
        builder:
            (_) => RunningWorkoutPicker(
              profile: _runningProfile,
              replacing: false,
              saveLabel: context.planning('draftApply'),
            ),
      ),
    );
    if (workout == null || !mounted) return;
    final previous = _running;
    final id = UuidV4.generate();
    _change(() {
      _addedRuns.add(id);
      _runningEdits.add(id);
      if (!p.hasRunning) _manualRunning = true;
      _runningChanged = true;
      _program = _program!.copyWith(
        runningDays:
            _program!.hasRunning ? _program!.runningDays : [date.weekday],
      );
      _running = RunningPlanProposal(
        id: previous?.id ?? p.id,
        request:
            previous?.request ??
            RunningPlanRequest(
              targetMeters: p.targetMeters,
              startDate: p.start,
            ),
        baseWeeks: previous?.baseWeeks ?? 0,
        warnings: previous?.warnings ?? [],
        occurrences: [
          ...previous?.occurrences ??
              cardio.occurrences.where((e) => e.planId == p.id),
          ScheduledCardioWorkout(
            id: id,
            planId: previous?.id ?? p.id,
            date: date,
            workout: workout,
            locked: true,
          ),
        ],
      );
    });
  }

  String _summary(TrainingProgram p) => [
    if (p.currentSlots.any((s) => s.kind == 'strength'))
      '${context.plan('strength')} · ${weekdayList(context, p.currentSlots.where((s) => s.kind == 'strength').map((s) => s.weekday).toSet())}',
    if (p.hasRunning)
      if (p.strengthSettings['manualRunning'] == true)
        context.planning('manualRuns')
      else
        '${context.plan('running')} · ${weekdayList(context, p.runningDays)} · ${CardioUnits.distance(p.targetMeters, context.read<CardioProvider>().profile.units, locale: Localizations.localeOf(context).toString())}',
  ].join('\n');

  Future<void> _datesChanged(VoidCallback change) async {
    if (_busy) return;
    _change(change, running: _runningChanged);
    setState(() => _busy = true);
    try {
      await _preview();
      if (mounted) _persist();
    } catch (_) {
      if (mounted) setState(() => _error = 'stalePlan');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    _name.dispose();
    _target.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_ready) {
      return Scaffold(
        body: Center(
          child:
              _error == null
                  ? CircularProgressIndicator(value: _confirming ? 1 : null)
                  : TextButton(
                    onPressed: _load,
                    child: Text(context.plan('retry')),
                  ),
        ),
      );
    }
    final p = _program!, title = _steps[_step];
    final conflict =
        title == 'preview' && !_requiresPreview && !_saved
            ? _calendarConflict()
            : null;
    if (_saved && !_busy) {
      return Scaffold(
        body: SafeArea(
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(context.planning('savedReload')),
                FilledButton(
                  onPressed: _next,
                  child: Text(context.plan('retry')),
                ),
              ],
            ),
          ),
        ),
      );
    }
    if (_chooseMode) {
      final strength = title == 'strength';
      return Scaffold(
        appBar: AppBar(
          title: Text(context.planning(title)),
          actions: [CloseButton(onPressed: _busy ? null : _closeDraft)],
        ),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.all(20),
            children: [
              Text(
                context.planning('choosePlanningMode'),
                style: Theme.of(context).textTheme.titleLarge,
              ),
              const SizedBox(height: 16),
              FilledButton(
                onPressed:
                    _busy
                        ? null
                        : () async {
                          if (!strength) {
                            setState(() => _busy = true);
                            final ready = await _ensureProfiles({'running'});
                            if (!mounted) return;
                            setState(() => _busy = false);
                            if (_profiles.closeRequested) return _closeDraft();
                            if (!ready) return;
                          }
                          setState(() => _chooseMode = false);
                        },
                child: Text(context.planning('generatePlan')),
              ),
              const SizedBox(height: 8),
              OutlinedButton(
                onPressed:
                    _busy
                        ? null
                        : () {
                          _chooseMode = false;
                          strength
                              ? _switchStrengthMode(true)
                              : _switchRunningMode(true);
                        },
                child: Text(context.planning('planManually')),
              ),
            ],
          ),
        ),
      );
    }
    if (title == 'strength' && !_manualStrength) {
      return AbsorbPointer(
        absorbing: _busy,
        child: StrengthPlanWizard(
          key: ValueKey('strength-wizard-${p.id}'),
          program: p,
          profiles: _profiles,
          parentError: _error,
          onClose: _closeDraft,
          onManual: () => _switchStrengthMode(true),
          onComplete: _strengthComplete,
          onBack: _back,
          sharedWeek: _sharedWeek,
          nextIsPreview: _steps[_step + 1] == 'preview',
          parentBusy: _busy,
          draft: _strengthDraft,
          onDraft: (draft) {
            if (!mounted || _saved) return Future.value();
            _strengthDraft = draft;
            _persist();
            return _writes;
          },
          onSkip: () => _skipSport('strength'),
        ),
      );
    }
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop && !_busy) _back();
      },
      child: Scaffold(
        appBar: AppBar(
          leading: BackButton(onPressed: _busy ? null : _back),
          title: Text(
            context.plan(widget.existing == null ? 'createPlan' : 'myPlan'),
          ),
          actions: [
            if (_ready) CloseButton(onPressed: _busy ? null : _closeDraft),
          ],
        ),
        bottomNavigationBar:
            !_ready
                ? null
                : SafeArea(
                  minimum: const EdgeInsets.all(20),
                  child: FilledButton(
                    onPressed:
                        _busy
                            ? null
                            : conflict == null
                            ? _next
                            : () => _reviewConflict(conflict),
                    child: Text(
                      conflict != null
                          ? context.planning('checkSession')
                          : title == 'preview'
                          ? _requiresPreview
                              ? context.planning('refreshPreview')
                              : (widget.existing == null
                                  ? context.planning('activatePlan')
                                  : context.planning('applyChanges'))
                          : title != 'interests' &&
                              _steps[_step + 1] == 'preview'
                          ? context.planning('previewPlan')
                          : context.plan('next'),
                    ),
                  ),
                ),
        body: AbsorbPointer(
          absorbing: _busy,
          child: Form(
            key: _form,
            child: ListView(
              key: ValueKey(_step),
              padding: const EdgeInsets.all(20),
              children: [
                if (title != 'interests' || _busy)
                  LinearProgressIndicator(
                    value:
                        _busy && !_confirming
                            ? null
                            : (_step + 1) / _steps.length,
                  ),
                const SizedBox(height: 24),
                Text(
                  title == 'interests'
                      ? context.planning('chooseTraining')
                      : title == 'preview'
                      ? context.planning('currentWeekPlan')
                      : context.strength(title),
                  style: Theme.of(context).textTheme.headlineSmall,
                ),
                const SizedBox(height: 24),
                if (title == 'interests') ...[
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final s in ['strength', 'running', 'mobility'])
                        FilterChip(
                          label: Text(context.plan(s)),
                          selected: _sports.contains(s),
                          onSelected:
                              (v) => _change(() {
                                if (v) {
                                  _sports.add(s);
                                } else {
                                  _sports.remove(s);
                                  _keepIds.removeAll(
                                    _keepOptions
                                        .where((e) => e.kind == s)
                                        .map((e) => e.id),
                                  );
                                }
                              }, running: s == 'running'),
                        ),
                    ],
                  ),
                  if (_sports.isNotEmpty) ...[
                    const SizedBox(height: 20),
                    Text(
                      context.planning('weekAvailability'),
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    PlanDayPicker(
                      selected: _available,
                      onChanged:
                          (v) => _change(
                            () => _available = v,
                            running: _sports.contains('running'),
                          ),
                    ),
                    if (_combined) ...[
                      const SizedBox(height: 16),
                      MinutesPicker(
                        value: _dailyLimit,
                        label: context.planning('dailyLimit'),
                        onChanged:
                            (v) => _change(
                              () => _dailyLimit = v,
                              running: _sports.contains('running'),
                            ),
                      ),
                    ],
                    if (_sports.contains('strength'))
                      SportScheduleField(
                        sport: 'strength',
                        manual: _manualStrength,
                        count: _strengthCount,
                        minutes: _strengthMinutes,
                        onCount: (v) => _change(() => _strengthCount = v),
                        onMinutes: (v) => _change(() => _strengthMinutes = v),
                        onManual: _switchStrengthMode,
                      ),
                    if (_sports.contains('running'))
                      SportScheduleField(
                        sport: 'running',
                        manual: _manualRunning,
                        count: _runningCount,
                        minutes: _runMinutes,
                        onCount:
                            (v) =>
                                _change(() => _runningCount = v, running: true),
                        onMinutes:
                            (v) =>
                                _change(() => _runMinutes = v, running: true),
                        onManual: _switchRunningMode,
                      ),
                  ],
                  if (widget.existing == null &&
                      _sports.contains('running') &&
                      !_manualRunning &&
                      context.read<CardioProvider>().profile.setupVersion > 0)
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(context.planning('updateBaseline')),
                      subtitle: Text(context.planning('reviewPause')),
                      value: _reassess,
                      onChanged:
                          (v) => _change(() => _reassess = v, running: true),
                    ),
                  if (_keepOptions.any((e) => _sports.contains(e.kind)))
                    CarryOverSelection(
                      entries:
                          _keepOptions
                              .where((e) => _sports.contains(e.kind))
                              .toList(),
                      selected: _keepIds,
                      onChanged:
                          (v) => _change(
                            () => _keepIds = v,
                            running: _sports.contains('running'),
                          ),
                    ),
                ],
                if (title == 'strength' && _manualStrength) ...[
                  if (!_sharedWeek)
                    PlanModeChoice(
                      manual: true,
                      onChanged: _switchStrengthMode,
                    ),
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.person_outline_rounded),
                    title: Text(context.plan('strengthProfile')),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () async {
                      final changed = await Navigator.push<bool>(
                        context,
                        MaterialPageRoute(
                          builder:
                              (_) =>
                                  StrengthProfileScreen(planDraft: _profiles),
                        ),
                      );
                      if (!mounted) return;
                      if (_profiles.closeRequested) return _closeDraft();
                      if (changed == true) _change(() {});
                    },
                  ),
                  for (final slot in _currentSlots.where(
                    (s) => s.kind == 'strength',
                  ))
                    _slot(slot),
                ],
                if (title == 'running') ...[
                  if (!_sharedWeek)
                    PlanModeChoice(
                      manual: _manualRunning,
                      onChanged: _switchRunningMode,
                    ),
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.person_outline_rounded),
                    title: Text(context.planning('currentState')),
                    subtitle: Text(
                      _runningProfile.level == null
                          ? context.plan('runningProfile')
                          : '${context.plan('runningProfile')} · ${context.planning(_runningProfile.level!.name)}',
                    ),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: _editRunningProfile,
                  ),
                  if (_referenceReviewed)
                    RunningPaceCard(
                      profile: _runningProfile,
                      start: _start,
                      onEdit: () => _change(() => _referenceReviewed = false),
                    )
                  else if (ProfileReadiness.running(_runningProfile).isEmpty &&
                      (_runningProfile.continuousMinutes >= 30 ||
                          _runningProfile.referenceSeconds != null ||
                          _runningProfile.bestSeconds != null))
                    RunningReferenceFields(
                      profile: _runningProfile,
                      start: _start,
                      initialDraft: _timeInputs,
                      onDraft: (data) {
                        _timeInputs = data;
                        _persist();
                      },
                      onChanged:
                          (value) => _change(
                            () => _profiles.running = value,
                            running: !_manualRunning,
                          ),
                    ),
                  const SizedBox(height: 16),
                ],
                if (title == 'running' && _manualRunning) ...[
                  for (final kept in _carry.where((e) => e.cardio != null))
                    ListTile(
                      leading: const Icon(Icons.lock_outline),
                      title: Text(kept.name),
                      subtitle: Text(
                        DateFormat.yMMMEd(
                          Localizations.localeOf(context).toString(),
                        ).format(kept.date),
                      ),
                      onTap: () => _openPreviewEntry(kept),
                    ),
                  for (final run in _manualOccurrences)
                    ListTile(
                      title: Text(run.workout.name),
                      subtitle: Text(
                        DateFormat.yMMMEd(
                          Localizations.localeOf(context).toString(),
                        ).format(run.date),
                      ),
                      onTap: () => _editRun(run),
                    ),
                  OutlinedButton.icon(
                    icon: const Icon(Icons.add),
                    label: Text(context.planning('addRun')),
                    onPressed: () async {
                      if (_program!.endDate?.isBefore(_start) ?? false) {
                        final end = await showDatePicker(
                          context: context,
                          helpText: context.plan('endDate'),
                          initialDate: _start.add(const Duration(days: 90)),
                          firstDate: _start,
                          lastDate: DateTime(2100),
                        );
                        if (!context.mounted || end == null) return;
                        _change(
                          () => _program = _program!.copyWith(endDate: end),
                        );
                      }
                      final last = _program!.endDate ?? DateTime(2100);
                      final initial =
                          Iterable.generate(
                                7,
                                (i) => DateTime(
                                  _start.year,
                                  _start.month,
                                  _start.day + i,
                                ),
                              )
                              .where(
                                (date) =>
                                    !date.isAfter(last) &&
                                    _available.contains(date.weekday),
                              )
                              .firstOrNull;
                      if (initial == null) {
                        setState(() => _error = 'fixedRunDay');
                        return;
                      }
                      final day = await showDatePicker(
                        context: context,
                        initialDate: initial,
                        firstDate: _start,
                        lastDate: last,
                        selectableDayPredicate:
                            (d) => _available.contains(d.weekday),
                      );
                      if (day != null && mounted) {
                        await _addPreview(day, onlySport: 'running');
                      }
                    },
                  ),
                ],
                if (title == 'running' && !_manualRunning) ...[
                  if (_needsRunningBlock || _expiredTarget)
                    Card(
                      child: ListTile(
                        leading: const Icon(Icons.event_repeat_rounded),
                        title: Text(
                          context.paceCopy(
                            _expiredTarget ? 'expiredTarget' : 'newBlock',
                          ),
                        ),
                      ),
                    ),
                  Text(
                    context.planning('myGoal'),
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  _choice(
                    'runningGoal',
                    p.runningGoal.isEmpty ? 'runFaster' : p.runningGoal,
                    ['runFaster', 'runFurther', 'firstDistance'],
                    (v) => _program = p.copyWith(runningGoal: v),
                  ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<double>(
                    value: p.targetMeters,
                    isExpanded: true,
                    decoration: InputDecoration(
                      labelText: context.plan('targetDistance'),
                    ),
                    items: [
                      for (final d in {
                        5000.0,
                        10000.0,
                        21097.5,
                        42195.0,
                        p.targetMeters,
                      })
                        DropdownMenuItem(
                          value: d,
                          child: Text(
                            CardioUnits.distance(
                              d,
                              context.read<CardioProvider>().profile.units,
                              locale:
                                  Localizations.localeOf(context).toString(),
                            ),
                          ),
                        ),
                    ],
                    onChanged:
                        (v) => _change(
                          () => _program = p.copyWith(targetMeters: v),
                          running: true,
                        ),
                  ),
                  const SizedBox(height: 16),
                  TextFormField(
                    controller: _target,
                    keyboardType: TextInputType.datetime,
                    decoration: InputDecoration(
                      labelText: context.plan('targetTime'),
                      suffixText: 'min',
                      hintText: context.plan('durationHint'),
                      errorMaxLines: 3,
                    ),
                    validator:
                        (v) =>
                            v == null ||
                                    v.trim().isEmpty ||
                                    CardioUnits.parseDuration(v) != null
                                ? null
                                : context.plan('durationError'),
                  ),
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(context.plan('targetDate')),
                    subtitle: Text(
                      p.targetDate == null
                          ? '—'
                          : DateFormat.yMMMd(
                            Localizations.localeOf(context).toString(),
                          ).format(p.targetDate!),
                    ),
                    trailing:
                        p.targetDate == null
                            ? const Icon(Icons.chevron_right)
                            : IconButton(
                              tooltip: context.plan('delete'),
                              onPressed:
                                  () => _change(
                                    () =>
                                        _program = p.copyWith(
                                          clearTargetDate: true,
                                        ),
                                    running: true,
                                  ),
                              icon: const Icon(Icons.clear),
                            ),
                    onTap: () async {
                      final latest = _previewMonday(104);
                      final date = await showDatePicker(
                        context: context,
                        initialDate:
                            p.targetDate != null &&
                                    p.targetDate!.isAfter(_start) &&
                                    !p.targetDate!.isAfter(latest)
                                ? p.targetDate!
                                : _start.add(const Duration(days: 90)),
                        firstDate: DateTime(
                          _start.year,
                          _start.month,
                          _start.day + 1,
                        ),
                        lastDate: latest,
                      );
                      if (date != null && mounted) {
                        _change(
                          () => _program = p.copyWith(targetDate: date),
                          running: true,
                        );
                      }
                    },
                  ),
                  if (!_sharedWeek) ...[
                    const SizedBox(height: 16),
                    Text(
                      context.planning('planSchedule'),
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    const SizedBox(height: 12),
                  ],
                  if (!_sharedWeek)
                    MinutesPicker(
                      value: _runMinutes,
                      label: context.planning('sessionLength'),
                      onChanged:
                          (minutes) => _change(() {
                            _runMinutes = minutes;
                            if (!_combined && minutes > _dailyLimit) {
                              _dailyLimit = minutes;
                            }
                            _program = p.copyWith(
                              strengthSettings: {
                                ...p.strengthSettings,
                                'runMinutes': minutes,
                                'dailyLimit': _dailyLimit,
                              },
                            );
                          }, running: true),
                    ),
                  if (!_sharedWeek)
                    PlanDayPicker(
                      selected: p.runningDays.toSet(),
                      available: _available,
                      onChanged:
                          (v) => _change(
                            () =>
                                _program = p.copyWith(
                                  runningDays: v.toList()..sort(),
                                ),
                            running: true,
                          ),
                    ),
                ],
                if (title == 'mobility') ...[
                  PlanDayPicker(
                    selected:
                        _currentSlots
                            .where((s) => s.kind == 'mobility')
                            .map((s) => s.weekday)
                            .toSet(),
                    available: _available,
                    onChanged:
                        (v) => _change(
                          () =>
                              _program = p.copyWith(
                                slots: [
                                  ...p.slots.where((s) => s.kind != 'mobility'),
                                  for (final d in v)
                                    _currentSlots
                                            .where(
                                              (s) =>
                                                  s.kind == 'mobility' &&
                                                  s.weekday == d,
                                            )
                                            .firstOrNull ??
                                        ProgramSlot(
                                          weekday: d,
                                          label: 'mobility',
                                          kind: 'mobility',
                                        ),
                                ],
                              ),
                        ),
                  ),
                  for (final s in _currentSlots.where(
                    (s) => s.kind == 'mobility',
                  ))
                    _slot(s),
                ],
                if (title == 'preview') ...[
                  if (_profiles.changes(_sports) != null)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.person_outline_rounded),
                      title: Text(context.planning('profilesInPreview')),
                      subtitle: Text(
                        [
                          if (_profiles.user != null &&
                              _sports.contains('strength'))
                            [
                              context.plan('strengthProfile'),
                              context.planning(_profiles.user!.strengthLevel),
                              ...?_profiles.places?.map((e) => e.name),
                            ].join(' · '),
                          if (_profiles.running != null &&
                              _sports.contains('running'))
                            [
                              context.plan('runningProfile'),
                              if (_runningProfile.level != null)
                                context.planning(_runningProfile.level!.name),
                            ].join(' · '),
                          if (_profiles.running != null &&
                              _sports.contains('running'))
                            ...runningResultLines(
                              context,
                              _runningProfile,
                              showDate: false,
                            ),
                        ].join('\n'),
                      ),
                    ),
                  if (conflict != null)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.event_busy_outlined),
                      title: Text(
                        DateFormat.MMMEd(
                          Localizations.localeOf(context).toString(),
                        ).format(conflict.date),
                      ),
                      subtitle: Text(context.planning(conflict.warningKey)),
                      onTap: () => _reviewConflict(conflict),
                    ),
                  if (widget.existing != null)
                    for (final removed in {
                      if (widget.existing!.hasRunning) 'running',
                      ...widget.existing!.currentSlots.map((s) => s.kind),
                    }.difference(_sports))
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(Icons.event_busy_outlined),
                        title: Text(context.plan(removed)),
                        subtitle: Text(context.planning('removedSport')),
                      ),
                  if (widget.existing != null) ...[
                    Text(
                      '${context.planning('previousWeekPlan')} · ${_summary(widget.existing!)}',
                    ),
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(context.planning('effectiveFrom')),
                      subtitle: Text(
                        DateFormat.yMMMd(
                          Localizations.localeOf(context).toString(),
                        ).format(_start),
                      ),
                      trailing: const Icon(Icons.calendar_today_outlined),
                      onTap: () async {
                        final lower = RunningWeekSchedule.startDate(p.start);
                        if (p.endDate?.isBefore(lower) ?? false) return;
                        final date = await showDatePicker(
                          context: context,
                          initialDate: _start,
                          firstDate: lower,
                          lastDate: p.endDate ?? DateTime(2100),
                        );
                        if (mounted && date != null) {
                          await _datesChanged(() => _effectiveFrom = date);
                        }
                      },
                    ),
                  ],
                  Text(
                    _summary(p),
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  if (p.currentSlots.isEmpty && p.hasRunning && _manualRunning)
                    if (_previewStartWeek == 0)
                      NextRunLink(
                        runs: [
                          ..._manualOccurrences,
                          for (final e in _carry)
                            if (e.cardio != null) e.cardio!,
                        ],
                        start: _start,
                        onOpen: _showPreviewWeek,
                      )
                    else
                      TextButton.icon(
                        icon: const Icon(Icons.first_page),
                        label: Text(context.planning('firstWeek')),
                        onPressed: () => _showPreviewWeek(_start),
                      ),
                  if (_protectedEntries.isNotEmpty)
                    Text(
                      '${context.planning('protectedEntries')} · ${_protectedEntries.length}',
                    ),

                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(context.plan('endDate')),
                    subtitle: Text(
                      p.endDate == null
                          ? context.plan('indefinite')
                          : DateFormat.yMMMd(
                            Localizations.localeOf(context).toString(),
                          ).format(p.endDate!),
                    ),
                    trailing:
                        p.endDate == null
                            ? const Icon(Icons.chevron_right)
                            : IconButton(
                              tooltip: context.plan('delete'),
                              icon: const Icon(Icons.clear),
                              onPressed:
                                  () => _datesChanged(
                                    () =>
                                        _program = p.copyWith(
                                          clearEndDate: true,
                                        ),
                                  ),
                            ),
                    onTap: () async {
                      final end = await showDatePicker(
                        context: context,
                        initialDate:
                            p.endDate != null && !p.endDate!.isBefore(_start)
                                ? p.endDate!
                                : _start.add(const Duration(days: 90)),
                        firstDate: _start,
                        lastDate: DateTime(2100),
                      );
                      if (end != null && mounted) {
                        await _datesChanged(
                          () => _program = p.copyWith(endDate: end),
                        );
                      }
                    },
                  ),
                  TextFormField(
                    controller: _name,
                    decoration: InputDecoration(
                      labelText: context.plan('name'),
                    ),
                    validator:
                        (v) =>
                            v == null || v.trim().isEmpty
                                ? context.plan('nameRequired')
                                : null,
                  ),
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(context.plan('startDate')),
                    subtitle: Text(
                      DateFormat.yMMMd(
                        Localizations.localeOf(context).toString(),
                      ).format(p.start),
                    ),
                    trailing:
                        widget.existing == null
                            ? const Icon(Icons.chevron_right)
                            : null,
                    onTap:
                        widget.existing != null
                            ? null
                            : () async {
                              final now = DateUtils.dateOnly(DateTime.now());
                              final date = await showDatePicker(
                                context: context,
                                initialDate:
                                    p.start.isBefore(now) ? now : p.start,
                                firstDate: now,
                                lastDate: DateTime(now.year + 2),
                              );
                              if (date != null && mounted) {
                                if (p.endDate?.isBefore(date) ?? false) {
                                  setState(() => _error = 'invalidPlanRange');
                                  return;
                                }
                                await _datesChanged(
                                  () => _program = p.copyWith(start: date),
                                );
                              }
                            },
                  ),
                  if (_currentSlots.any(
                    (s) =>
                        s.workoutId == null &&
                        !(_generatedStrength?.workouts.any(
                              (w) => w.slotId == s.id,
                            ) ??
                            false),
                  ))
                    Text(
                      context.plan('missingWorkouts'),
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  if (_running != null && !_manualRunning)
                    RunningForecastView(
                      key: ValueKey(_previewStartWeek),
                      occurrences: _forecast,
                      onWeek: _showPreviewWeek,
                    ),
                  for (
                    var week = _previewStartWeek;
                    week < _previewWeeks;
                    week++
                  )
                    if (_previewEnd == null ||
                        !_previewMonday(week).isAfter(_previewEnd!))
                      Padding(
                        padding: const EdgeInsets.only(top: 16),
                        child: _weekPreview(week),
                      ),
                  if (_previewEnd == null ||
                      !_previewMonday(_previewWeeks).isAfter(_previewEnd!))
                    TextButton(
                      onPressed: () => setState(() => _previewWeeks += 4),
                      child: Text(context.planning('moreWeeks')),
                    ),
                  if (_running != null) ...[
                    const SizedBox(height: 16),
                    for (final warning in _running!.warnings)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Text(
                          context.cardio(warning),
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ),
                  ],
                  const SizedBox(height: 16),
                  Text(
                    context.plan('planEstimate'),
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
                if (_error != null)
                  Text(
                    context.planning(_error!),
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
