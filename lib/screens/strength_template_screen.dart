import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show setEquals;
import 'package:provider/provider.dart';
import '../l10n/plan_l10n.dart';
import '../l10n/planning_l10n.dart';
import '../models/training_profile.dart';
import '../models/workout_planning.dart';
import '../providers/exercise_provider.dart';
import '../providers/workout_provider.dart';
import '../repositories/training_profile_repository.dart';
import '../providers/training_profile_provider.dart';
import '../utils/uuid_v4.dart';
import '../services/catalog_repository.dart';
import '../services/strength_templates.dart';
import '../widgets/strength_prescription_editor.dart';
import 'user_training_profile_screen.dart';

class StrengthTemplateScreen extends StatefulWidget {
  const StrengthTemplateScreen({super.key, required this.code});
  final String code;
  @override
  State<StrengthTemplateScreen> createState() => _StrengthTemplateState();
}

class _StrengthTemplateState extends State<StrengthTemplateScreen> {
  final _catalog = CatalogRepository.instance;
  final _creationId = UuidV4.generate();
  List<TrainingProfileRecord> _profiles = [];
  TrainingProfileRecord? _profile;
  final _selected = <String>{};
  final _choices = <String, StrengthAlternative>{};
  final _targets = <String, StrengthPrescription>{};
  bool _busy = false, _ready = false;
  String? _error;
  List<StrengthTemplateExercise> get _exercises =>
      StrengthTemplates.exercises(widget.code);
  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      if (!await _catalog.load()) throw StateError('Catalog unavailable');
      if (!mounted) return;
      final TrainingProfileStore repo =
          context.read<TrainingProfileProvider?>() ??
          TrainingProfileRepository();
      final profiles = await repo.profiles(),
          preferred = await repo.selectedProfileId();
      if (!mounted) return;
      setState(() {
        _error = null;
        _profiles = profiles;
        _ready = true;
        final next =
            profiles.where((p) => p.id == _profile?.id).firstOrNull ??
            profiles.where((p) => p.id == preferred).firstOrNull ??
            profiles.firstOrNull;
        if (_profile == null ||
            next?.id != _profile?.id ||
            !setEquals(_profile?.equipmentCodes, next?.equipmentCodes)) {
          _selectProfile(next);
        } else {
          _profile = next;
        }
      });
    } catch (_) {
      if (mounted) setState(() => _error = 'error');
    }
  }

  void _selectProfile(TrainingProfileRecord? p) {
    _profile = p;
    _selected.clear();
    _choices.clear();
    if (p == null) return;
    for (final e in _exercises) {
      final choice = e.forEquipment(p.equipmentCodes);
      if (choice != null) {
        _choices[e.key] = choice;
        if (!e.extra) _selected.add(e.key);
      }
      _targets.putIfAbsent(e.key, () => e.prescription);
    }
  }

  Future<void> _save() async {
    if (_busy || _profile == null || _selected.isEmpty) return;
    setState(() => _busy = true);
    try {
      final provider = context.read<ExerciseProvider>();
      final locale = Localizations.localeOf(context).languageCode;
      final ids = <String>[], targets = <String, StrengthPrescription>{};
      for (final e in _exercises.where((e) => _selected.contains(e.key))) {
        final item = _catalog.localized(_choices[e.key]!.catalogId, locale)!;
        final id = await provider.addCatalogExercise(item);
        if (!ids.contains(id)) {
          ids.add(id);
          targets[id] = _targets[e.key]!;
        }
      }
      if (!mounted) return;
      final workout = await context.read<WorkoutProvider>().createFromDraft(
        WorkoutEditorDraft(
          creationId: _creationId,
          name: context.plan(widget.code),
          primaryGoal: WorkoutPrimaryGoal.strength,
          setupName: _profile!.name,
          profileId: _profile!.id,
          exerciseIds: ids,
          prescriptions: targets,
        ),
      );
      if (mounted) Navigator.pop(context, workout);
    } catch (_) {
      if (mounted) setState(() => _error = 'savingError');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _row(StrengthTemplateExercise e) {
    final choice = _choices[e.key] ?? e.alternatives.first;
    final name =
        _catalog
            .content(
              choice.catalogId,
              Localizations.localeOf(context).languageCode,
            )
            ?.name ??
        choice.catalogId;
    if (_profile == null) {
      return Card(child: ListTile(title: Text(name)));
    }
    final available = _choices.containsKey(e.key);
    return Card(
      child: ListTile(
        leading: Checkbox(
          value: _selected.contains(e.key),
          onChanged:
              !available || _busy
                  ? null
                  : (v) => setState(() {
                    v == true ? _selected.add(e.key) : _selected.remove(e.key);
                  }),
        ),
        title: Text(name),
        subtitle: Text(
          available ? _targets[e.key]!.label : context.plan('missingEquipment'),
        ),
        trailing:
            available
                ? IconButton(
                  tooltip: context.plan('edit'),
                  icon: const Icon(Icons.tune),
                  onPressed: () async {
                    final p = await editStrengthPrescription(
                      context,
                      _targets[e.key]!,
                    );
                    if (p != null && mounted) {
                      setState(() => _targets[e.key] = p);
                    }
                  },
                )
                : const Icon(Icons.warning_amber_rounded),
        onTap: () async {
          final choices =
              e.alternatives
                  .where((a) => a.available(_profile?.equipmentCodes ?? {}))
                  .toList();
          if (choices.length < 2) {
            if (available) {
              setState(() {
                _selected.contains(e.key)
                    ? _selected.remove(e.key)
                    : _selected.add(e.key);
              });
            }
            return;
          }
          final alt = await showModalBottomSheet<StrengthAlternative>(
            context: context,
            showDragHandle: true,
            builder:
                (c) => SafeArea(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (final a in choices)
                        ListTile(
                          title: Text(
                            _catalog
                                .content(
                                  a.catalogId,
                                  Localizations.localeOf(c).languageCode,
                                )!
                                .name,
                          ),
                          onTap: () => Navigator.pop(c, a),
                        ),
                    ],
                  ),
                ),
          );
          if (alt != null && mounted) setState(() => _choices[e.key] = alt);
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_busy,
    child: AbsorbPointer(absorbing: _busy, child: _editor(context)),
  );

  Widget _editor(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(context.plan(widget.code))),
    bottomNavigationBar: SafeArea(
      minimum: const EdgeInsets.all(20),
      child: FilledButton(
        onPressed: !_ready || _busy || _selected.isEmpty ? null : _save,
        child:
            _busy
                ? const SizedBox.square(
                  dimension: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
                : Text(context.plan('save')),
      ),
    ),
    body: ListView(
      padding: const EdgeInsets.all(20),
      children: [
        if (_ready)
          Card(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 16, 12, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_profiles.isNotEmpty) ...[
                    DropdownButtonFormField<String>(
                      key: ValueKey(_profile?.id),
                      value: _profile?.id,
                      isExpanded: true,
                      decoration: InputDecoration(
                        labelText: context.planning('location'),
                        prefixIcon: const Icon(Icons.place_outlined),
                      ),
                      items: [
                        for (final p in _profiles)
                          DropdownMenuItem(
                            value: p.id,
                            child: Text(
                              p.name,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                      ],
                      onChanged:
                          _busy
                              ? null
                              : (id) {
                                if (id == null || id == _profile?.id) return;
                                setState(
                                  () => _selectProfile(
                                    _profiles.firstWhere((p) => p.id == id),
                                  ),
                                );
                              },
                    ),
                    const SizedBox(height: 4),
                  ] else ...[
                    Text(
                      context.plan('templateNeedsPlace'),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 8),
                  ],
                  TextButton.icon(
                    icon: Icon(
                      _profiles.isEmpty
                          ? Icons.add_rounded
                          : Icons.edit_outlined,
                    ),
                    label: Text(
                      context.planning(
                        _profiles.isEmpty ? 'addPlace' : 'managePlaces',
                      ),
                    ),
                    onPressed:
                        _busy
                            ? null
                            : () async {
                              await Navigator.push(
                                context,
                                MaterialPageRoute(
                                  builder:
                                      (_) => const UserTrainingProfileScreen(
                                        strengthOnly: true,
                                      ),
                                ),
                              );
                              if (mounted) await _load();
                            },
                  ),
                ],
              ),
            ),
          ),
        if (!_ready && _error == null) const LinearProgressIndicator(),
        if (_ready) ...[
          const SizedBox(height: 12),
          for (final e in _exercises.where((e) => !e.extra))
            Padding(padding: const EdgeInsets.only(bottom: 8), child: _row(e)),
          ExpansionTile(
            title: Text(context.plan('extras')),
            children: [
              for (final e in _exercises.where((e) => e.extra))
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: _row(e),
                ),
            ],
          ),
        ],
        if (_error != null)
          Card(
            child: ListTile(
              leading: const Icon(Icons.error_outline_rounded),
              title: Text(context.plan(_error!)),
              trailing: IconButton(
                tooltip: context.plan('retry'),
                icon: const Icon(Icons.refresh_rounded),
                onPressed:
                    _busy
                        ? null
                        : _error == 'savingError'
                        ? _save
                        : _load,
              ),
            ),
          ),
      ],
    ),
  );
}
