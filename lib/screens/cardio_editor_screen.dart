import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../providers/cardio_provider.dart';
import '../l10n/refinement_l10n.dart';
import '../l10n/cardio_l10n.dart';
import '../l10n/plan_l10n.dart';
import '../l10n/l10n.dart';
import '../l10n/running_editor_l10n.dart';
import '../l10n/running_pace_l10n.dart';
import '../models/cardio.dart';
import '../services/cardio_training.dart';
import '../services/running_workout_edit.dart';
import '../utils/uuid_v4.dart';

/// Edits a detached value. Saving an occurrence never mutates its template.
class CardioEditorScreen extends StatefulWidget {
  const CardioEditorScreen({
    super.key,
    required this.workout,
    required this.units,
    this.lockSport = false,
    this.profile,
    this.saveLabel,
    this.onSave,
  });
  final CardioWorkout workout;
  final DistanceSystem units;
  final bool lockSport;
  final AthleteRunningProfile? profile;
  final String? saveLabel;
  final Future<void> Function(CardioWorkout)? onSave;
  @override
  State<CardioEditorScreen> createState() => _CardioEditorState();
}

class _CardioEditorState extends State<CardioEditorScreen> {
  late final _name = TextEditingController(text: widget.workout.name);
  late CardioSport _sport = widget.workout.sport;
  late bool _indoor = widget.workout.indoor,
      _autoPause = widget.workout.autoPause;
  late final _steps = [...widget.workout.steps];
  late List<RoutineStep> _warmup = widget.workout.warmup,
      _cooldown = widget.workout.cooldown;
  String? _error;
  bool _saving = false;
  AthleteRunningProfile get _profile =>
      widget.profile ??
      context.read<CardioProvider?>()?.profile ??
      const AthleteRunningProfile();
  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _step([int? index]) async {
    final step = await Navigator.of(context).push<CardioStep>(
      MaterialPageRoute(
        builder:
            (_) => CardioStepScreen(
              step:
                  index == null
                      ? CardioTraining.prescribe(
                        _profile,
                        CardioIntensity.easy,
                        sport: _sport,
                      )
                      : _steps[index],
              units: widget.units,
              sport: _sport,
              profile: _profile,
              workout: widget.workout,
              siblings: _steps,
              index: index,
            ),
      ),
    );
    if (step != null && mounted) {
      setState(() {
        if (index == null) {
          _steps.add(step);
        } else {
          _steps[index] = step;
        }
      });
    }
  }

  Future<void> _insertBlock() async {
    final block = await showModalBottomSheet<CardioWorkout>(
      context: context,
      showDragHandle: true,
      builder:
          (ctx) => SafeArea(
            child: ListView(
              shrinkWrap: true,
              children: [
                for (final item in ctx.read<CardioProvider>().runningBlocks)
                  ListTile(
                    title: Text(item.name),
                    subtitle: Text(
                      cardioStepDescription(
                        CardioTraining.effectiveWorkout(
                          item,
                          _profile,
                        ).steps.single,
                        widget.units,
                        ctx,
                      ),
                    ),
                    onTap: () => Navigator.pop(ctx, item),
                  ),
              ],
            ),
          ),
    );
    if (block == null || !mounted) return;
    final step = RunningBlock.copy(
      CardioTraining.effectiveWorkout(block, _profile),
    );
    setState(() => _steps.add(step));
  }

  Future<void> _saveBlock(CardioStep step) async {
    await editRunningBlock(context, step, profile: _profile);
  }

  Future<void> _routine(bool cooling) async {
    final value = await Navigator.of(context).push<List<RoutineStep>>(
      MaterialPageRoute(
        builder:
            (_) => CardioRoutineEditor(
              steps: cooling ? _cooldown : _warmup,
              cooling: cooling,
            ),
      ),
    );
    if (value != null && mounted) {
      setState(() {
        if (cooling) {
          _cooldown = value;
        } else {
          _warmup = value;
        }
      });
    }
  }

  Future<void> _save() async {
    if (_saving) return;
    if (_name.text.trim().isEmpty || _steps.isEmpty) {
      setState(
        () =>
            _error = context.runEdit(
              _name.text.trim().isEmpty ? 'nameNeeded' : 'stepNeeded',
            ),
      );
      return;
    }
    final original = widget.workout;
    final unchanged =
        _sport == original.sport && sameRunStructure(original.steps, _steps);
    if (!unchanged &&
        (original.routeMeters != null ||
            original.steps.any((s) => s.routeTotalMeters != null))) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder:
            (ctx) => AlertDialog(
              content: Text(ctx.runEdit('detachRoute')),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: Text(ctx.cardio('cancel')),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: Text(ctx.runEdit('detach')),
                ),
              ],
            ),
      );
      if (confirmed != true || !mounted) return;
    }
    final w = CardioWorkout(
      id: widget.workout.id,
      name: _name.text.trim(),
      sport: _sport,
      indoor: _indoor,
      autoPause: _autoPause,
      templateCode: widget.workout.templateCode,
      ruleVersion: widget.workout.ruleVersion,
      runWalkStage: widget.workout.runWalkStage,
      trainingPhase: widget.workout.trainingPhase,
      targetsUpdatedAt: widget.workout.targetsUpdatedAt,
      targetEvidenceIds: widget.workout.targetEvidenceIds,
      routeMeters: unchanged ? original.routeMeters : null,
      routeName: unchanged ? original.routeName : null,
      estimatedSeconds:
          unchanged &&
                  _warmup == original.warmup &&
                  _cooldown == original.cooldown
              ? original.estimatedSeconds
              : null,
      steps: [
        for (final step in _steps)
          unchanged ? step : step.copyWith(clearRoute: true),
      ],
      warmup: _warmup,
      cooldown: _cooldown,
    );
    try {
      w.validate();
    } on FormatException {
      setState(() => _error = context.cardio('invalid'));
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() => _saving = true);
    try {
      await widget.onSave?.call(w);
      if (mounted) Navigator.pop(context, w);
    } catch (_) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = context.plan('savingError');
        });
      }
    }
  }

  void _move(int from, int to) {
    if (_saving || from == to) return;
    setState(() => _steps.insert(to, _steps.removeAt(from)));
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_saving,
    child: AbsorbPointer(absorbing: _saving, child: _editor(context)),
  );

  Widget _editor(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(context.cardio('edit'))),
    bottomNavigationBar: SafeArea(
      minimum: const EdgeInsets.all(16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_error != null)
            Text(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          FilledButton(
            onPressed: _saving ? null : _save,
            child:
                _saving
                    ? const SizedBox.square(
                      dimension: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                    : Text(widget.saveLabel ?? context.cardio('save')),
          ),
        ],
      ),
    ),
    body: ListView(
      padding: const EdgeInsets.all(20),
      children: [
        TextField(
          controller: _name,
          maxLength: 120,
          decoration: InputDecoration(labelText: context.cardio('name')),
        ),
        const SizedBox(height: 8),
        if (!widget.lockSport)
          DropdownButtonFormField<CardioSport>(
            value: _sport,
            isExpanded: true,
            decoration: InputDecoration(labelText: context.cardio('sport')),
            items: [
              for (final s in CardioSport.values)
                DropdownMenuItem(value: s, child: Text(context.cardio(s.name))),
            ],
            onChanged: (s) {
              if (s != null) setState(() => _sport = s);
            },
          ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(context.cardio('indoor')),
          value: _indoor,
          onChanged: (v) => setState(() => _indoor = v),
        ),
        if (_indoor) Text(context.cardio('indoorInfo')),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(context.cardio('autoPause')),
          value: _autoPause && !_indoor,
          onChanged: _indoor ? null : (v) => setState(() => _autoPause = v),
        ),
        const SizedBox(height: 16),
        Card(
          child: ListTile(
            leading: const Icon(Icons.wb_sunny_outlined),
            title: Text(context.cardio('warmup')),
            subtitle: Text(
              CardioUnits.clock(
                _warmup.fold<int>(0, (int a, b) => a + b.seconds),
              ),
            ),
            trailing: const Icon(Icons.edit_outlined),
            onTap: () => _routine(false),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 16),
          child: Text(
            context.cardio('core'),
            style: Theme.of(context).textTheme.titleLarge,
          ),
        ),
        ReorderableListView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          itemCount: _steps.length,
          onReorder: (from, to) => _move(from, to > from ? to - 1 : to),
          itemBuilder: (context, i) {
            final s = _steps[i];
            return Card(
              key: ValueKey(s.id),
              margin: const EdgeInsets.only(bottom: 8),
              child: ListTile(
                onTap: () => _step(i),
                title: Text(
                  '${s.repeat > 1 ? '${s.repeat} × ' : ''}${cardioStepLabel(context, s)}',
                ),
                subtitle: Text(cardioStepDescription(s, widget.units, context)),
                trailing: PopupMenuButton<String>(
                  onSelected: (v) {
                    if (v == 'up' || v == 'down') {
                      _move(i, i + (v == 'up' ? -1 : 1));
                      return;
                    }
                    if (v == 'saveBlock') {
                      _saveBlock(s);
                      return;
                    }
                    setState(() {
                      if (v == 'delete') {
                        _steps.removeAt(i);
                      } else {
                        _steps.insert(
                          i + 1,
                          s.copyWith(id: UuidV4.generate(), clearRoute: true),
                        );
                      }
                    });
                  },
                  itemBuilder:
                      (_) => [
                        if (_sport == CardioSport.running)
                          PopupMenuItem(
                            value: 'saveBlock',
                            child: Text(context.runEdit('saveBlock')),
                          ),
                        if (i > 0)
                          PopupMenuItem(
                            value: 'up',
                            child: Text(context.l10n.moveUp),
                          ),
                        if (i + 1 < _steps.length)
                          PopupMenuItem(
                            value: 'down',
                            child: Text(context.l10n.moveDown),
                          ),
                        for (final k in ['copy', 'delete'])
                          PopupMenuItem(
                            value: k,
                            child: Text(context.cardio(k)),
                          ),
                      ],
                ),
              ),
            );
          },
        ),
        OutlinedButton.icon(
          onPressed: () => _step(),
          icon: const Icon(Icons.add),
          label: Text(context.cardio('add')),
        ),
        if (_sport == CardioSport.running &&
            (context.watch<CardioProvider?>()?.runningBlocks.isNotEmpty ??
                false))
          TextButton.icon(
            onPressed: _insertBlock,
            icon: const Icon(Icons.bookmarks_outlined),
            label: Text(context.runEdit('addBlock')),
          ),
        const SizedBox(height: 16),
        Card(
          child: ListTile(
            leading: const Icon(Icons.nights_stay_outlined),
            title: Text(context.cardio('cooldown')),
            subtitle: Text(
              CardioUnits.clock(
                _cooldown.fold<int>(0, (int a, b) => a + b.seconds),
              ),
            ),
            trailing: const Icon(Icons.edit_outlined),
            onTap: () => _routine(true),
          ),
        ),
        const SizedBox(height: 24),
      ],
    ),
  );
}

Widget cardioRoutinePreview(
  BuildContext context,
  String title,
  List<RoutineStep> steps,
  IconData icon,
) => Card(
  child: Padding(
    padding: const EdgeInsets.all(16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(icon),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                '${context.cardio(title)} · ${context.session("extraRoutine")}',
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            Text(
              CardioUnits.clock(steps.fold<int>(0, (n, s) => n + s.seconds)),
            ),
          ],
        ),
        const SizedBox(height: 8),
        for (final step in steps)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Text(
              '${step.customName.isEmpty ? context.cardio(step.exercise) : step.customName} · ${CardioUnits.clock(step.seconds)}',
            ),
          ),
      ],
    ),
  ),
);

String cardioStepLabel(BuildContext context, CardioStep step) {
  final name = step.name.trim();
  if (step.role == CardioStepRole.warmup ||
      step.role == CardioStepRole.cooldown ||
      step.role == CardioStepRole.recovery) {
    final phase = context.cardio(step.role!.name);
    return name.isEmpty ? phase : '$phase · $name';
  }
  return name.isEmpty ? context.cardio(step.intensity.name) : name;
}

String cardioStepDescription(
  CardioStep s,
  DistanceSystem units,
  BuildContext context,
) {
  final goal =
      s.goal == StepGoal.time
          ? CardioUnits.clock(s.amount)
          : CardioUnits.distance(s.amount, units);
  final target = CardioTraining.targetDescription(s, units, context.cardio);
  return '$goal · $target${s.targetSource == 'estimated' ? ' · ${context.refine('estimated')}' : ''}${s.recoverySeconds > 0 ? ' · ${context.cardio('recovery')} ${CardioUnits.clock(s.recoverySeconds)}' : ''}';
}

/// Direct plan action. Only the chosen section changes, never the template.
Future<CardioWorkout?> editRunningPace(
  BuildContext context,
  CardioWorkout workout,
  int index, {
  AthleteRunningProfile? profile,
}) async {
  final source = profile ?? context.read<CardioProvider>().profile;
  final result = await Navigator.push<CardioStep>(
    context,
    MaterialPageRoute(
      builder:
          (_) => CardioStepScreen(
            step: workout.steps[index],
            sport: workout.sport,
            units: source.units,
            profile: source,
            paceOnly: true,
            index: index,
            workout: workout,
            siblings: workout.steps,
          ),
    ),
  );
  return result == null ? null : withRunningStep(workout, index, result);
}

Future<void> editRunningBlock(
  BuildContext context,
  CardioStep step, {
  String? blockId,
  AthleteRunningProfile? profile,
}) async {
  final provider = context.read<CardioProvider>();
  final athlete = profile ?? provider.profile;
  final saved = await Navigator.push<CardioStep>(
    context,
    MaterialPageRoute(
      builder:
          (_) => CardioStepScreen(
            step: step.copyWith(clearRoute: true),
            sport: CardioSport.running,
            profile: athlete,
            units: athlete.units,
            onSaveBlock: (value) async {
              await provider.repository.saveWorkout(
                RunningBlock.save(value, id: blockId),
              );
              await provider.load();
            },
          ),
    ),
  );
  if (saved != null && context.mounted) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(context.runEdit('saved'))));
  }
}

class CardioStepScreen extends StatefulWidget {
  const CardioStepScreen({
    super.key,
    required this.step,
    required this.units,
    required this.sport,
    this.profile,
    this.paceOnly = false,
    this.siblings = const [],
    this.workout,
    this.index,
    this.onSaveBlock,
  });
  final CardioStep step;
  final DistanceSystem units;
  final CardioSport sport;
  final AthleteRunningProfile? profile;
  final bool paceOnly;
  final List<CardioStep> siblings;
  final int? index;
  final CardioWorkout? workout;
  final Future<void> Function(CardioStep)? onSaveBlock;
  @override
  State<CardioStepScreen> createState() => _CardioStepState();
}

class _CardioStepState extends State<CardioStepScreen> {
  late final _name = TextEditingController(text: widget.step.name);
  late StepGoal _goal = widget.step.goal;
  late CardioStepRole _role =
      widget.step.role ??
      (widget.step.intensity == CardioIntensity.recovery ||
              widget.step.movement == 'rest'
          ? CardioStepRole.recovery
          : CardioStepRole.work);
  late CardioIntensity _intensity = widget.step.intensity;
  late String _movement = widget.step.movement;
  late String _target = _mode(widget.step);
  String _mode(CardioStep step) {
    if (step.primaryTarget != 'pace' || !_running) return step.primaryTarget;
    if (step.maxSpeed == null) {
      return step.minSpeed == null ? 'effort' : 'floor';
    }
    if (step.minSpeed == null) return 'cap';
    return step.minSpeed == step.maxSpeed ? 'single' : 'range';
  }

  late String _recoveryMovement =
      widget.step.standingRecovery ? 'rest' : widget.step.recoveryMovement;
  late CardioStep _suggestion = widget.step;
  late String _source = widget.step.targetSource;
  void _suggest({bool force = false}) {
    final profile = widget.profile ?? context.read<CardioProvider?>()?.profile;
    if (profile == null || (!force && _source == 'manual')) return;
    _suggestion = CardioTraining.refreshTarget(
      _suggestion.copyWith(
        intensity: _intensity,
        targetVariant:
            _intensity == widget.step.intensity
                ? widget.step.targetVariant
                : '',
      ),
      profile,
      sport: widget.sport,
      force: true,
    );
    _source = _suggestion.targetSource;
    _low.text = _speedText(_suggestion.minSpeed);
    _high.text = _speedText(_suggestion.maxSpeed);
    _minHr.text = _suggestion.minHeartRate?.toString() ?? '';
    _maxHr.text = _suggestion.maxHeartRate?.toString() ?? '';
    _target = _mode(_suggestion);
    _error = _cue = null;
  }

  late final _originalAmount = (widget.step.amount /
          (_goal == StepGoal.time ? 60 : _unit))
      .toStringAsFixed(2);
  late final _amount = TextEditingController(text: _originalAmount);
  late final _repeat = TextEditingController(text: '${widget.step.repeat}');
  late final _rest = TextEditingController(
    text: '${widget.step.recoverySeconds}',
  );
  late final _low = TextEditingController(
    text: _speedText(widget.step.minSpeed),
  );
  late final _high = TextEditingController(
    text: _speedText(widget.step.maxSpeed),
  );
  late final _minHr = TextEditingController(
    text: widget.step.minHeartRate?.toString() ?? '',
  );
  late final _maxHr = TextEditingController(
    text: widget.step.maxHeartRate?.toString() ?? '',
  );
  String? _error, _cue;
  bool _sending = false, _savingBlock = false;
  CardioProvider? _speaker;
  bool get _running => widget.sport == CardioSport.running;
  bool get _cycling => widget.sport == CardioSport.cycling;
  double get _unit => CardioUnits.distanceUnit(widget.units);
  String _speedText(double? speed) =>
      speed == null
          ? ''
          : _cycling
          ? (speed * 3600 / _unit).toStringAsFixed(1)
          : CardioUnits.clock(_unit / speed);
  double? _parseSpeed(String text) {
    if (text.trim().isEmpty) return null;
    if (_cycling) return double.parse(text.replaceAll(',', '.')) * _unit / 3600;
    final speed = parseRunningSpeed(text, widget.units);
    if (speed == null) throw const FormatException('invalidPace');
    return speed;
  }

  @override
  void dispose() {
    unawaited(_speaker?.stopPreview());
    for (final c in [
      _name,
      _amount,
      _repeat,
      _rest,
      _low,
      _high,
      _minHr,
      _maxHr,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  CardioStep? _readStep() {
    try {
      final manualPace =
          _running && _target != 'effort' && _target != 'heart_rate';
      double? speed(TextEditingController field, double? original) {
        if (manualPace && field.text.trim().isEmpty) {
          throw const FormatException('invalidPace');
        }
        // Keep canonical m/s and unrounded distances when editing another field.
        return field.text == _speedText(original)
            ? original
            : _parseSpeed(field.text);
      }

      final high =
          _running && (!manualPace || _target == 'floor')
              ? null
              : speed(_high, _suggestion.maxSpeed);
      final low =
          _target == 'single'
              ? high
              : _running && (!manualPace || _target == 'cap')
              ? null
              : speed(_low, _suggestion.minSpeed);
      if (low != null && high != null && high < low && _running) {
        throw const FormatException('invalidRange');
      }
      final amount =
          _goal == widget.step.goal && _amount.text == _originalAmount
              ? widget.step.amount
              : _goal == StepGoal.time
              ? (CardioUnits.parseDuration(_amount.text) ?? 0)
              : double.parse(_amount.text.replaceAll(',', '.')) * _unit;
      final repeat = int.parse(_repeat.text);
      final rest = double.parse(_rest.text.replaceAll(',', '.'));
      final step = widget.step.copyWith(
        name: _name.text.trim(),
        role: widget.paceOnly ? widget.step.role : _role,
        goal: _goal,
        amount: amount,
        clearRoute:
            _goal != widget.step.goal ||
            repeat != widget.step.repeat ||
            amount != widget.step.amount,
        intensity: _intensity,
        movement: _movement,
        repeat: repeat,
        recoverySeconds: rest,
        standingRecovery: _recoveryMovement == 'rest',
        recoveryMovement: _recoveryMovement,
        targetSource: _source,
        targetVariant:
            _intensity == widget.step.intensity
                ? widget.step.targetVariant
                : '',
        clearTargets: true,
        minSpeed: low,
        maxSpeed: high,
        minHeartRate: _minHr.text.isEmpty ? null : int.parse(_minHr.text),
        maxHeartRate: _maxHr.text.isEmpty ? null : int.parse(_maxHr.text),
        primaryTarget: manualPace ? 'pace' : _target,
      );
      step.validate();
      return step;
    } on FormatException catch (error) {
      setState(() {
        _error =
            ['invalidPace', 'invalidRange'].contains(error.message)
                ? context.runEdit(error.message)
                : context.cardio('invalid');
        _cue = null;
      });
      return null;
    }
  }

  Future<void> _save() async {
    if (_sending) return;
    if (widget.onSaveBlock != null && _name.text.trim().isEmpty) {
      setState(() => _error = context.runEdit('nameNeeded'));
      return;
    }
    final step = _readStep();
    if (step == null) return;
    if (widget.onSaveBlock != null) {
      FocusScope.of(context).unfocus();
      setState(() => _sending = _savingBlock = true);
      try {
        await widget.onSaveBlock!(step);
      } catch (_) {
        if (mounted) {
          setState(() {
            _sending = _savingBlock = false;
            _error = context.plan('savingError');
          });
        }
        return;
      }
    }
    if (mounted) Navigator.pop(context, step);
  }

  Future<void> _listen() async {
    if (_sending) return;
    final step = _readStep();
    if (step == null) return;
    final speaker = context.read<CardioProvider?>();
    final siblings = [...widget.siblings];
    final index = widget.index ?? siblings.length;
    if (widget.index == null) {
      siblings.add(step);
    } else {
      siblings[index] = step;
    }
    final draft = CardioWorkout(
      name: _name.text,
      templateCode: widget.workout?.templateCode,
      steps: siblings,
    );
    final profile =
        widget.profile ?? speaker?.profile ?? const AthleteRunningProfile();
    final locale = Localizations.localeOf(context).toLanguageTag();
    final steps = CardioTraining.recordingSteps(
      CardioTraining.effectiveWorkout(draft, profile),
      widget.units,
      context.cardio,
      locale,
    );
    final first = steps.firstWhere((s) => s['id'] == '${step.id}:0');
    final message = first['startCue'] as String;
    setState(() {
      _error = null;
      _cue = message;
      _sending = true;
    });
    _speaker = speaker;
    final played = await speaker?.previewSpeech(message, locale) ?? false;
    if (!mounted) return;
    setState(() {
      _sending = false;
      if (!played) {
        final reason =
            speaker?.active == true
                ? context.runEdit('voiceBusy')
                : speaker?.profile.planning.audio == false
                ? context.runEdit('voiceOff')
                : context.cardio('audioUnavailable');
        _cue = '$message\n$reason';
      }
    });
  }

  Widget _field(
    TextEditingController c,
    String label, {
    bool numeric = true,
    String? paceKey,
  }) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 8),
    child: TextField(
      key: paceKey == null ? null : ValueKey(paceKey),
      controller: c,
      onChanged: (_) {
        setState(() {
          _cue = _error = null;
          if ([_low, _high, _minHr, _maxHr].contains(c)) _source = 'manual';
        });
      },
      keyboardType:
          numeric && paceKey == null
              ? const TextInputType.numberWithOptions(decimal: true)
              : TextInputType.text,
      decoration: InputDecoration(
        labelText: label,
        hintText: paceKey == null ? null : '5:30',
        suffixText:
            paceKey == null
                ? null
                : widget.units == DistanceSystem.metric
                ? 'min/km'
                : 'min/mi',
        border: const OutlineInputBorder(),
      ),
    ),
  );
  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_savingBlock,
    child: AbsorbPointer(absorbing: _savingBlock, child: _editor(context)),
  );

  Widget _editor(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(
        widget.paceOnly ? context.runEdit('pace') : context.cardio('edit'),
      ),
    ),
    bottomNavigationBar: SafeArea(
      minimum: const EdgeInsets.all(16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_error != null)
            Text(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          FilledButton(
            onPressed: _sending ? null : _save,
            child: Text(
              context.runEdit(
                widget.onSaveBlock != null
                    ? 'saveBlock'
                    : widget.paceOnly
                    ? 'applyPace'
                    : 'apply',
              ),
            ),
          ),
        ],
      ),
    ),
    body: ListView(
      padding: const EdgeInsets.all(20),
      children: [
        if (!widget.paceOnly) ...[
          _field(_name, context.cardio('name'), numeric: false),
          if (_running) ...[
            DropdownButtonFormField<CardioStepRole>(
              key: const ValueKey('step-role'),
              isExpanded: true,
              value: _role,
              decoration: InputDecoration(labelText: context.session('phase')),
              items: [
                for (final role in CardioStepRole.values)
                  DropdownMenuItem(
                    value: role,
                    child: Text(
                      role == CardioStepRole.work
                          ? context.session('work')
                          : context.cardio(role.name),
                    ),
                  ),
              ],
              onChanged:
                  (role) => setState(() {
                    _role = role!;
                    _cue = null;
                    if (_role != CardioStepRole.work ||
                        _intensity == CardioIntensity.recovery) {
                      _intensity =
                          _role == CardioStepRole.recovery
                              ? CardioIntensity.recovery
                              : CardioIntensity.easy;
                      if (_movement == 'rest' &&
                          _role != CardioStepRole.recovery) {
                        _movement = 'run';
                      }
                      _suggest();
                    }
                  }),
            ),
            const SizedBox(height: 12),
          ],
          SegmentedButton<StepGoal>(
            segments: [
              for (final g in StepGoal.values)
                ButtonSegment(value: g, label: Text(context.cardio(g.name))),
            ],
            selected: {_goal},
            onSelectionChanged:
                (v) => setState(() {
                  if (_goal == v.single) return;
                  _goal = v.single;
                  _amount.text =
                      _goal == widget.step.goal
                          ? _originalAmount
                          : _goal == StepGoal.time
                          ? '5'
                          : '1';
                  _cue = null;
                }),
          ),
          _field(
            _amount,
            _goal == StepGoal.time
                ? context.cardio('minutes')
                : widget.units == DistanceSystem.metric
                ? 'km'
                : 'mi',
          ),
          DropdownButtonFormField<CardioIntensity>(
            isExpanded: true,
            itemHeight: null,
            value: _intensity,
            decoration: InputDecoration(labelText: context.cardio('intensity')),
            items: [
              for (final i in CardioIntensity.values)
                DropdownMenuItem(value: i, child: Text(context.cardio(i.name))),
            ],
            onChanged:
                (v) => setState(() {
                  _intensity = v!;
                  if (v == CardioIntensity.recovery) {
                    _role = CardioStepRole.recovery;
                  } else if (_role == CardioStepRole.recovery ||
                      v != CardioIntensity.easy) {
                    _role = CardioStepRole.work;
                  }
                  _suggest();
                }),
          ),
          DropdownButtonFormField<String>(
            isExpanded: true,
            itemHeight: null,
            value: _movement,
            decoration: InputDecoration(labelText: context.cardio('movement')),
            items: [
              for (final i in {
                'run',
                'walk',
                'rest',
                if (!_running) widget.sport.name,
                _movement,
              })
                DropdownMenuItem(value: i, child: Text(context.cardio(i))),
            ],
            onChanged:
                (v) => setState(() {
                  _movement = v!;
                  if (v == 'rest') _role = CardioStepRole.recovery;
                  _cue = null;
                  if (_running && _movement != 'run') {
                    _target = 'effort';
                    _source = 'effort';
                  }
                }),
          ),
        ] else ...[
          Text(
            widget.step.name.isEmpty
                ? context.cardio(_intensity.name)
                : widget.step.name,
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 12),
        ],
        const SizedBox(height: 12),
        DropdownButtonFormField<String>(
          key: const ValueKey('guidance-mode'),
          value: _target,
          isExpanded: true,
          itemHeight: null,
          decoration: InputDecoration(labelText: context.cardio('primary')),
          items: [
            for (final i in [
              'effort',
              if (_running) ...[
                'single',
                'range',
                'cap',
                if (_target == 'floor') 'floor',
              ] else
                'pace',
              'heart_rate',
            ])
              DropdownMenuItem(
                value: i,
                child: Text(switch (i) {
                  'heart_rate' => context.cardio('heartRate'),
                  'effort' => context.paceSource('effort'),
                  'pace' => context.cardio('pace'),
                  _ => context.runEdit(i),
                }),
              ),
          ],
          onChanged:
              (v) => setState(() {
                _target = v!;
                _source = 'manual';
                _error = _cue = null;
              }),
        ),
        Wrap(
          spacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(context.paceSource(_source)),
            if (_movement == 'run' || !_running)
              TextButton(
                onPressed: () => setState(() => _suggest(force: true)),
                child: Text(context.refine('resetTarget')),
              ),
          ],
        ),
        if (_target == 'heart_rate')
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(context.cardio('pulseLater')),
          ),
        if (_running) ...[
          if (['single', 'range', 'cap'].contains(_target))
            _field(
              _high,
              context.runEdit(_target == 'range' ? 'fast' : _target),
              paceKey: 'pace-fast',
            ),
          if (['range', 'floor'].contains(_target))
            _field(
              _low,
              context.runEdit(_target == 'range' ? 'slow' : 'floor'),
              paceKey: 'pace-slow',
            ),
        ] else ...[
          _field(
            _low,
            '${context.cardio('minSpeed')} (${_cycling ? (widget.units == DistanceSystem.metric ? 'km/h' : 'mph') : 'min:${widget.units == DistanceSystem.metric ? 'sec/km' : 'sec/mi'}'})',
            numeric: _cycling,
          ),
          _field(
            _high,
            '${context.cardio('maxSpeed')} (${_cycling ? (widget.units == DistanceSystem.metric ? 'km/h' : 'mph') : 'min:${widget.units == DistanceSystem.metric ? 'sec/km' : 'sec/mi'}'})',
            numeric: _cycling,
          ),
        ],
        if (!_running || _target == 'heart_rate') ...[
          _field(_minHr, '${context.cardio('minPulse')} (bpm)'),
          _field(_maxHr, '${context.cardio('maxPulse')} (bpm)'),
        ],
        if (!widget.paceOnly) ...[
          _field(_repeat, context.cardio('repeat')),
          _field(
            _rest,
            '${context.cardio('recovery')} (${context.cardio('seconds')})',
          ),
          if ((double.tryParse(_rest.text.replaceAll(',', '.')) ?? 0) > 0)
            DropdownButtonFormField<String>(
              value: _recoveryMovement,
              decoration: InputDecoration(
                labelText: context.refine('recoveryMovement'),
              ),
              items: [
                for (final value in ['walk', 'run', 'rest'])
                  DropdownMenuItem(
                    value: value,
                    child: Text(context.refine(value)),
                  ),
              ],
              onChanged:
                  (v) => setState(() {
                    _recoveryMovement = v!;
                    _cue = null;
                  }),
            ),
        ],
        if (_running) ...[
          TextButton.icon(
            onPressed: _sending ? null : _listen,
            icon: const Icon(Icons.volume_up_rounded),
            label: Text(context.session('listen')),
          ),
          if (_cue != null) Text(_cue!),
        ],
      ],
    ),
  );
}

class CardioRoutineEditor extends StatefulWidget {
  const CardioRoutineEditor({
    super.key,
    required this.steps,
    required this.cooling,
  });
  final List<RoutineStep> steps;
  final bool cooling;
  @override
  State<CardioRoutineEditor> createState() => _RoutineEditorState();
}

class _RoutineEditorState extends State<CardioRoutineEditor> {
  final _routineForm = GlobalKey<FormState>();
  late List<RoutineStep> _steps = [...widget.steps];
  Future<void> _edit([int? index]) async {
    final choices =
        {
          ...CardioTraining.warmups.values.expand((v) => v),
          ...CardioTraining.cooldowns.values.expand((v) => v),
          'custom',
        }.toList();
    var exercise = index == null ? choices.first : _steps[index].exercise;
    var duration = '${index == null ? 30 : _steps[index].seconds}';
    var customName = index == null ? '' : _steps[index].customName;
    var instructions = index == null ? '' : _steps[index].instructions;
    final step = await showDialog<RoutineStep>(
      context: context,
      builder:
          (ctx) => StatefulBuilder(
            builder:
                (ctx, set) => AlertDialog(
                  title: Text(ctx.cardio('edit')),
                  content: Form(
                    key: _routineForm,
                    child: SingleChildScrollView(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          DropdownButtonFormField<String>(
                            isExpanded: true,
                            value: exercise,
                            items: [
                              for (final e in {...choices, exercise})
                                DropdownMenuItem(
                                  value: e,
                                  child: Text(ctx.cardio(e)),
                                ),
                            ],
                            onChanged: (v) => set(() => exercise = v!),
                          ),
                          if (exercise == 'custom') ...[
                            TextFormField(
                              key: const ValueKey('routineName'),
                              initialValue: customName,
                              onChanged: (v) => customName = v,
                              validator:
                                  (v) =>
                                      v == null || v.trim().isEmpty
                                          ? ctx.cardio('invalid')
                                          : null,
                              decoration: InputDecoration(
                                labelText: ctx.cardio('name'),
                              ),
                            ),
                            TextFormField(
                              key: const ValueKey('routineInstructions'),
                              initialValue: instructions,
                              onChanged: (v) => instructions = v,
                              maxLines: 3,
                              decoration: InputDecoration(
                                labelText: ctx.cardio('instructions'),
                              ),
                            ),
                          ],
                          TextFormField(
                            key: const ValueKey('routineDuration'),
                            initialValue: duration,
                            onChanged: (value) => duration = value,
                            validator: (v) {
                              final seconds = int.tryParse(v ?? '');
                              return seconds == null ||
                                      seconds <= 0 ||
                                      seconds > 3600
                                  ? ctx.cardio('invalid')
                                  : null;
                            },
                            keyboardType: TextInputType.number,
                            decoration: InputDecoration(
                              labelText: ctx.cardio('seconds'),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(ctx),
                      child: Text(ctx.cardio('cancel')),
                    ),
                    FilledButton(
                      onPressed: () {
                        if (_routineForm.currentState?.validate() != true) {
                          return;
                        }
                        final seconds = int.tryParse(duration);
                        if (seconds != null &&
                            seconds > 0 &&
                            seconds <= 3600 &&
                            (exercise != 'custom' ||
                                customName.trim().isNotEmpty)) {
                          Navigator.pop(
                            ctx,
                            RoutineStep(
                              exercise,
                              seconds: seconds,
                              customName:
                                  exercise == 'custom' ? customName.trim() : '',
                              instructions:
                                  exercise == 'custom'
                                      ? instructions.trim()
                                      : '',
                            ),
                          );
                        }
                      },
                      child: Text(ctx.cardio('save')),
                    ),
                  ],
                ),
          ),
    );
    if (step != null && mounted) {
      setState(() {
        if (index == null) {
          _steps.add(step);
        } else {
          _steps[index] = step;
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(context.cardio(widget.cooling ? 'cooldown' : 'warmup')),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, _steps),
          child: Text(context.cardio('save')),
        ),
      ],
    ),
    body: ListView(
      padding: const EdgeInsets.all(20),
      children: [
        Text(context.cardio('routineInfo')),
        Wrap(
          spacing: 8,
          children: [
            for (final key
                in (widget.cooling
                        ? CardioTraining.cooldowns
                        : CardioTraining.warmups)
                    .keys)
              ActionChip(
                label: Text(context.cardio(key)),
                onPressed:
                    () => setState(
                      () =>
                          _steps = CardioTraining.routine(
                            key,
                            cooling: widget.cooling,
                          ),
                    ),
              ),
          ],
        ),
        ReorderableListView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          itemCount: _steps.length,
          onReorder:
              (a, b) => setState(() {
                if (b > a) b--;
                _steps.insert(b, _steps.removeAt(a));
              }),
          itemBuilder:
              (ctx, i) => ListTile(
                key: ValueKey(i),
                title: Text(
                  _steps[i].customName.isNotEmpty
                      ? _steps[i].customName
                      : ctx.cardio(_steps[i].exercise),
                ),
                subtitle: Text(CardioUnits.clock(_steps[i].seconds)),
                onTap: () => _edit(i),
                trailing: IconButton(
                  tooltip: ctx.cardio('delete'),
                  icon: const Icon(Icons.delete_outline),
                  onPressed: () => setState(() => _steps.removeAt(i)),
                ),
              ),
        ),
        OutlinedButton.icon(
          onPressed: () => _edit(),
          icon: const Icon(Icons.add),
          label: Text(context.cardio('add')),
        ),
      ],
    ),
  );
}
