import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../l10n/l10n.dart';
import '../l10n/planning_l10n.dart';
import '../models/exercise.dart';
import '../models/training_program.dart';
import '../models/workout_planning.dart';
import '../providers/exercise_provider.dart';
import '../repositories/planned_exercise_swap.dart';
import '../services/catalog_repository.dart';
import '../utils/exercise_localization.dart';
import '../utils/workout_group_localization.dart';
import '../widgets/plan_transfer.dart';
import '../widgets/strength_prescription_editor.dart';
import '../widgets/workout_exercise_picker.dart';

/// Edit a single occurrence without writing to the shared library setup.
class PlannedSessionEditor extends StatefulWidget {
  const PlannedSessionEditor({
    super.key,
    required this.setup,
    required this.plan,
    required this.entry,
  });
  final WorkoutSetup setup;
  final TrainingProgram plan;
  final ProgramEntry entry;

  @override
  State<PlannedSessionEditor> createState() => _PlannedSessionEditorState();
}

enum _Action { edit, swap, up, down, remove }

class _PlannedSessionEditorState extends State<PlannedSessionEditor> {
  late final _draft = PlannedSessionDraft(widget.setup);
  bool _saving = false, _changed = false;
  bool get _de => Localizations.localeOf(context).languageCode == 'de';
  Map<String, Exercise> _exercises = {};

  String _name(PlannedSlot slot) {
    final exercise = _exercises[slot.localId];
    return exercise == null
        ? slot.catalog?.content.name ?? context.l10n.exerciseLabel
        : displayExerciseName(context, exercise);
  }

  void _edit(VoidCallback change) {
    if (_saving) return;
    setState(() {
      change();
      _changed = true;
    });
  }

  Future<void> _pick(WorkoutSetupGroup group, [PlannedSlot? replacing]) async {
    final items = _draft.groups[group]!;
    final locale = Localizations.localeOf(context).languageCode;
    final provider = context.read<ExerciseProvider>();
    final choice = await showModalBottomSheet<ExercisePickerResult>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder:
          (_) => WorkoutExercisePicker(
            single: replacing != null,
            availableEquipment: widget.setup.profile?.equipmentCodes,
            preferredFamily: replacing?.original?.movementFamilyId,
            initialGoal: switch (group.kind) {
              WorkoutGroupKind.warmup ||
              WorkoutGroupKind.cooldown => 'mobility',
              _ => 'strength',
            },
            excludedIds:
                _draft.slots.map((s) => s.localId).whereType<String>().toSet(),
            excludedCatalogIds:
                _draft.slots
                    .map(
                      (s) =>
                          s.catalog?.definition.id ??
                          _exercises[s.localId]?.catalogId,
                    )
                    .whereType<String>()
                    .toSet(),
          ),
    );
    if (!mounted || choice == null || choice.references.isEmpty) return;
    final selected = <PlannedSlot>[];
    for (final ref in choice.references) {
      final local =
          provider.exercises.where((e) => e.id == ref.exerciseId).firstOrNull;
      final catalog =
          local == null
              ? CatalogRepository.instance.localized(ref.catalogId, locale)
              : null;
      if (local == null && catalog == null) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(context.l10n.workoutEditFailed)));
        return;
      }
      selected.add(
        PlannedSlot.picked(
          local: local,
          catalog: catalog,
          replacing: replacing,
        ),
      );
    }
    _edit(() {
      if (replacing == null) {
        items.addAll(selected);
      } else {
        items[items.indexOf(replacing)] = selected.single;
      }
    });
  }

  Future<void> _prescribe(PlannedSlot slot) async {
    final local = _exercises[slot.localId];
    final target =
        slot.prescription ??
        slot.defaultTarget ??
        (local?.trackReps == false && local?.trackDuration == true
            ? const StrengthPrescription(
              sets: 1,
              durationSeconds: 30,
              restSeconds: 0,
            )
            : const StrengthPrescription(sets: 3));
    final changed = await editStrengthPrescription(context, target);
    if (mounted && changed != null) _edit(() => slot.prescription = changed);
  }

  Future<void> _save() async {
    if (_saving || !_changed || !_draft.hasWork) return;
    setState(() => _saving = true);
    try {
      final secs = _draft.estimateSeconds(_exercises);
      final location = widget.setup.profile?.name ?? widget.setup.name;
      final count = _draft.slots.length;
      final applied = await applyStrengthChange(
        context,
        widget.plan,
        widget.entry,
        widget.setup.workoutId,
        editedSeconds: secs,
        changeLabel:
            _de
                ? '$location · $count Übungen · ca. ${(secs / 60).ceil()} min'
                : '$location · $count exercises · about ${(secs / 60).ceil()} min',
        createReplacement: _draft.createReplacement,
      );
      if (applied && mounted) Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      final stale =
          e is StateError &&
          {'stale_setup', 'stale_proposal'}.contains(e.message);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            stale
                ? (_de
                    ? 'Der Termin hat sich geändert. Bitte öffne ihn erneut.'
                    : 'The session changed. Please open it again.')
                : context.l10n.workoutEditFailed,
          ),
        ),
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Widget _group(WorkoutSetupGroup group, List<PlannedSlot> items) {
    final l10n = context.l10n;
    void move(int from, int to) =>
        _edit(() => items.insert(to, items.removeAt(from)));
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
            child: Text(
              workoutGroupLabel(context, group.kind, group.name),
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ),
          ReorderableListView.builder(
            primary: false,
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            buildDefaultDragHandles: false,
            itemCount: items.length,
            onReorder: (from, to) => move(from, to > from ? to - 1 : to),
            itemBuilder: (_, i) {
              final item = items[i];
              final name = _name(item);
              final p = item.prescription;
              return ListTile(
                key: ObjectKey(item),
                contentPadding: EdgeInsets.zero,
                horizontalTitleGap: 4,
                leading: ReorderableDragStartListener(
                  index: i,
                  child: const SizedBox.square(
                    dimension: 48,
                    child: Icon(Icons.drag_handle_rounded),
                  ),
                ),
                title: Text(name),
                subtitle: Text(
                  [
                    if (p != null)
                      '${p.label} · ${p.restSeconds} s'
                    else
                      l10n.edit,
                    if (item.original?.isOptional == true)
                      l10n.optionalExercise,
                  ].join(' · '),
                ),
                onTap: () => _prescribe(item),
                trailing: PopupMenuButton<_Action>(
                  tooltip: _de ? '$name bearbeiten' : 'Edit $name',
                  icon: const Icon(Icons.more_vert_rounded),
                  itemBuilder:
                      (_) => [
                        PopupMenuItem(
                          value: _Action.edit,
                          child: Text(l10n.edit),
                        ),
                        PopupMenuItem(
                          value: _Action.swap,
                          child: Text(_de ? 'Austauschen' : 'Replace'),
                        ),
                        if (i > 0)
                          PopupMenuItem(
                            value: _Action.up,
                            child: Text(l10n.moveUp),
                          ),
                        if (i + 1 < items.length)
                          PopupMenuItem(
                            value: _Action.down,
                            child: Text(l10n.moveDown),
                          ),
                        PopupMenuItem(
                          value: _Action.remove,
                          child: Text(l10n.remove),
                        ),
                      ],
                  onSelected: (action) {
                    switch (action) {
                      case _Action.edit:
                        _prescribe(item);
                      case _Action.swap:
                        _pick(group, item);
                      case _Action.up:
                        move(i, i - 1);
                      case _Action.down:
                        move(i, i + 1);
                      case _Action.remove:
                        _edit(() => items.remove(item));
                    }
                  },
                ),
              );
            },
          ),
          TextButton.icon(
            onPressed: () => _pick(group),
            icon: const Icon(Icons.add_rounded),
            label: Text(l10n.addExercise),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    _exercises = {
      for (final e in context.watch<ExerciseProvider>().exercises) e.id: e,
    };
    final date = DateFormat.yMMMEd(
      Localizations.localeOf(context).toString(),
    ).format(widget.entry.date);
    final location = widget.setup.profile?.name ?? widget.setup.name;
    return PopScope(
      canPop: !_saving,
      child: Scaffold(
        appBar: AppBar(
          title: Text(_de ? 'Einheit bearbeiten' : 'Edit session'),
        ),
        body: AbsorbPointer(
          absorbing: _saving,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
            children: [
              Card(
                margin: const EdgeInsets.only(bottom: 12),
                child: ListTile(
                  leading: const Icon(Icons.event_outlined),
                  title: Text('$date · $location'),
                  subtitle: Text(
                    _de
                        ? 'Deine Vorlage bleibt unverändert.'
                        : 'Your template stays unchanged.',
                  ),
                ),
              ),
              for (final group in _draft.groups.entries)
                _group(group.key, group.value),
            ],
          ),
        ),
        bottomNavigationBar: SafeArea(
          minimum: const EdgeInsets.fromLTRB(16, 8, 16, 8),
          child: FilledButton(
            onPressed: _saving || !_changed || !_draft.hasWork ? null : _save,
            child: Text(
              _draft.hasWork
                  ? context.planning('previewPlan')
                  : (_de ? 'Kernübung hinzufügen' : 'Add a main exercise'),
            ),
          ),
        ),
      ),
    );
  }
}
