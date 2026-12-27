import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../l10n/l10n.dart';
import '../l10n/planning_l10n.dart';
import '../l10n/strength_l10n.dart';
import '../models/strength_equipment.dart';
import '../models/training_program.dart';
import '../models/plan_profile_draft.dart';
import '../models/training_profile.dart';
import '../providers/training_profile_provider.dart';
import '../providers/training_program_provider.dart';
import '../repositories/training_profile_repository.dart';
import '../utils/uuid_v4.dart';
import '../widgets/profile_question.dart';
import '../widgets/training_profile_settings_card.dart' show equipmentLabel;

class StrengthProfileScreen extends StatefulWidget {
  const StrengthProfileScreen({super.key, this.planDraft});
  final PlanProfileDraft? planDraft;
  @override
  State<StrengthProfileScreen> createState() => _StrengthProfileScreenState();
}

class _StrengthProfileScreenState extends State<StrengthProfileScreen> {
  final _form = GlobalKey<FormState>();
  final _name = TextEditingController();
  List<TrainingProfileRecord> _places = [];
  final _selected = <Map<String, dynamic>>[];
  final _answers = <String>{};
  String? _level, _goal, _preference, _error;
  String _preset = 'home';
  int _step = 0;
  bool _ready = false, _busy = false, _failedWrite = false;
  Future<void> _writes = Future.value();
  bool get _novice => ['starting', 'beginner'].contains(_level);
  bool get _gym => _selected.any((p) => p['kind'] == 'gym');
  List<String> get _steps => [
    'level',
    'places',
    for (var i = 0; i < _selected.length; i++) 'equipment:$i',
    if (_gym && !_novice) 'preference',
  ];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _load();
    });
  }

  String _kind(TrainingProfileRecord p) =>
      p.name == context.l10n.gym
          ? 'gym'
          : p.name == context.l10n.homeGym
          ? 'home'
          : 'custom';

  Map<String, dynamic> _record(TrainingProfileRecord p, String kind) => {
    'id': p.id,
    'name': p.name,
    'equipment': p.equipmentCodes.toList(),
    'kind': kind,
    'created': p.createdAtUtc.toIso8601String(),
  };
  Map<String, dynamic> _place(String kind) {
    final name = kind == 'home' ? context.l10n.homeGym : context.l10n.gym;
    final existing = _places.where((p) => p.name == name).firstOrNull;
    return existing == null
        ? {
          'id': UuidV4.generate(),
          'name': name,
          'kind': kind,
          'equipment':
              (kind == 'home'
                      ? TrainingProfileRepository.homeEquipment
                      : TrainingProfileRepository.gymEquipment)
                  .toList(),
          'created': DateTime.now().toUtc().toIso8601String(),
        }
        : _record(existing, kind);
  }

  Future<void> _load() async {
    try {
      final repo = context.read<TrainingProgramProvider>().repository;
      final user = widget.planDraft?.user ?? await repo.userProfile();
      if (!mounted) return;
      _places = await context.read<TrainingProfileProvider>().profiles();
      final session = widget.planDraft;
      final draft =
          session == null
              ? await repo.draft('strength-profile')
              : session.answers('strength-profile');
      if (session != null) _places = session.availablePlaces(_places);
      if (!mounted) return;
      _selected.clear();
      _answers.clear();
      _level =
          draft?['level'] as String? ??
          (user.strengthSetupVersion > 0 ? user.strengthLevel : null);
      _goal =
          draft?['goal'] as String? ??
          (user.strengthGoal.isEmpty ? 'generalFitness' : user.strengthGoal);
      _preference =
          draft?['preference'] as String? ??
          (user.strengthPreference.isEmpty ? null : user.strengthPreference);
      _preset = draft?['preset'] as String? ?? 'home';
      _answers.addAll(
        List<String>.from(draft?['answers'] ?? user.strengthAnswers.toList()),
      );
      // Retain the compatibility field for plans created before profiles and goals were separated.
      _answers.add('goal');
      if (draft?['places'] is List) {
        _selected.addAll([
          for (final p in draft!['places']) Map<String, dynamic>.from(p),
        ]);
      } else if (draft?['equipment'] is List) {
        _selected.add({
          'id': draft?['selected'] ?? UuidV4.generate(),
          'name': draft?['name'] ?? context.l10n.homeGym,
          'kind': _preset,
          'equipment': draft!['equipment'],
          'created': DateTime.now().toUtc().toIso8601String(),
        });
      } else {
        for (final id in user.strengthPlaces) {
          final p = _places.where((p) => p.id == id).firstOrNull;
          if (p != null) {
            _selected.add(_record(p, _kind(p)));
          }
        }
      }
      if (_selected.isEmpty) _selected.add(_place('home'));
      if (_selected.length > 1) {
        _preset = 'both';
      } else {
        final selected = _selected.single;
        final existing =
            _places.where((p) => p.id == selected['id']).firstOrNull;
        if (existing != null) {
          final kind = _kind(existing);
          selected['kind'] = kind;
          _preset = kind == 'custom' ? existing.id : kind;
        } else {
          _preset = selected['kind'] as String? ?? _preset;
        }
      }
      _name.text = _selected.first['name'] as String;
      final step = draft?['step'] as int? ?? 0;
      _step = (draft?['version'] == 2 && step > 0 ? step - 1 : step).clamp(
        0,
        _steps.length - 1,
      );
      setState(() => _ready = true);
    } catch (_) {
      if (mounted) setState(() => _error = 'error');
    }
  }

  void _persist() {
    if (!_ready) return;
    final repo = context.read<TrainingProgramProvider>().repository;
    final data = {
      'version': 3,
      'level': _level,
      'goal': _goal,
      'preference': _preference,
      'places': [
        for (final p in _selected)
          {...p, 'equipment': List<String>.from(p['equipment'])},
      ],
      'preset': _preset,
      'answers': _answers.toList(),
      'step': _step,
    };
    _writes = _writes
        .then((_) async {
          await (widget.planDraft?.remember('strength-profile', data) ??
              repo.saveDraft('strength-profile', data));
          _failedWrite = false;
        })
        .catchError((Object _) {
          _failedWrite = true;
          if (mounted) setState(() => _error = 'savingError');
        });
  }

  void _change(VoidCallback action) {
    setState(() {
      _error = null;
      action();
    });
    _persist();
  }

  Future<void> _later({bool closePlan = false}) async {
    if (_busy) return;
    setState(() => _busy = true);
    _persist();
    await _writes;
    if (!mounted) return;
    if (_failedWrite) {
      setState(() => _busy = false);
      if (!await confirmUnsavedProfileExit(context) || !mounted) return;
    }
    if (closePlan) widget.planDraft?.closeRequested = true;
    Navigator.pop(context, false);
  }

  Future<void> _next() async {
    if (_busy || !_form.currentState!.validate()) return;
    final step = _steps[_step];
    if ((step == 'level' && _level == null) ||
        (step == 'preference' && _preference == null)) {
      _change(() => _error = 'answerRequired');
      return;
    }
    _answers.add(step.startsWith('equipment') ? 'equipment' : step);
    if (_novice || !_gym) {
      _preference ??= 'guided';
      _answers.add('preference');
    }
    if (_step < _steps.length - 1) {
      _change(() => _step++);
      return;
    }
    if (_level == null ||
        _goal == null ||
        !_answers.containsAll({
          'level',
          'goal',
          'places',
          'equipment',
          'preference',
        })) {
      _change(() {
        _step = 0;
        _error = 'answerRequired';
      });
      return;
    }
    setState(() => _busy = true);
    try {
      _persist();
      await _writes;
      if (!mounted) return;
      final places = context.read<TrainingProfileProvider>();
      final repo = context.read<TrainingProgramProvider>().repository;
      final records = [
        for (final p in _selected)
          TrainingProfileRecord(
            id: p['id'] as String,
            name: (p['name'] as String).trim(),
            equipmentCodes: Set<String>.from(p['equipment']),
            createdAtUtc: DateTime.parse(p['created'] as String),
            updatedAtUtc: DateTime.now().toUtc(),
          ),
      ];
      final user = widget.planDraft?.user ?? await repo.userProfile();
      final updated = UserTrainingProfile.fromJson({
        ...user.toJson(),
        'strengthLevel': _level,
        'strengthGoal': _goal,
        'strengthPreference': _novice ? 'guided' : _preference,
        'strengthProfileId': records.first.id,
        'strengthProfileIds': records.map((p) => p.id).toList(),
        'strengthSetupVersion': 2,
        'strengthAnswers': _answers.toList(),
        'interests': {...user.interests, 'strength'}.toList(),
        'interestsVersion': 1,
      });
      if (widget.planDraft case final draft?) {
        await draft.acceptStrength(updated, records);
      } else {
        for (final p in records) {
          await places.save(p);
        }
        await places.completeSetup(
          profiles: records,
          preferredProfileId: records.first.id,
        );
        await repo.saveUserProfile(updated);
        await repo.clearDraft('strength-profile');
      }
      if (mounted) Navigator.pop(context, true);
    } catch (_) {
      if (mounted) setState(() => _error = 'savingError');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _choosePreset(String value) => _change(() {
    final previous = {
      for (final p in _selected)
        if (p['kind'] != 'custom' || _preset == 'custom') p['kind']: p,
    };
    _preset = value;
    _selected.clear();
    for (final kind in value == 'both' ? ['home', 'gym'] : [value]) {
      _selected.add(
        previous[kind] ??
            (kind == 'custom'
                ? {
                  'id': UuidV4.generate(),
                  'name': '',
                  'kind': 'custom',
                  'equipment': ['bodyweight'],
                  'created': DateTime.now().toUtc().toIso8601String(),
                }
                : _place(kind)),
      );
    }
    _name.text = _selected.first['name'] as String;
  });
  @override
  Widget build(BuildContext context) {
    if (!_ready) {
      return Scaffold(
        body: Center(
          child:
              _error == null
                  ? const CircularProgressIndicator()
                  : TextButton(
                    onPressed: _load,
                    child: Text(context.planning(_error ?? 'retry')),
                  ),
        ),
      );
    }
    final step = _steps[_step];
    final equipment =
        step.startsWith('equipment:')
            ? _selected[int.parse(step.split(':').last)]
            : null;
    final codes =
        equipment == null
            ? <String>{}
            : Set<String>.from(equipment['equipment']);
    return ProfileQuestion(
      title: context.planning('strengthProfile'),
      question:
          step == 'level'
              ? context.planning('level')
              : step == 'places'
              ? context.strength('placesQuestion')
              : step == 'preference'
              ? context.strength('preferenceQuestion')
              : context.planning('equipmentQuestion'),
      step: _step,
      count: _steps.length,
      formKey: _form,
      busy: _busy,
      error: _error,
      nextLabel:
          _step == _steps.length - 1 && widget.planDraft != null
              ? context.planning('next')
              : null,
      onNext: _next,
      onLater: _later,
      onClose: widget.planDraft != null ? () => _later(closePlan: true) : null,
      laterLabel: context.strength('skipSport'),
      onBack: () {
        if (_step == 0) {
          _later();
        } else {
          _change(() => _step--);
        }
      },
      children: [
        if (step == 'level')
          for (final value in [
            'starting',
            'beginner',
            'intermediate',
            'experienced',
          ])
            RadioListTile<String>(
              value: value,
              groupValue: _level,
              title: Text(context.planning(value)),
              onChanged: (v) => _change(() => _level = v),
            ),
        if (step == 'places') ...[
          for (final e
              in {
                'home': context.l10n.homeGym,
                'gym': context.l10n.gym,
                'both': context.strength('both'),
                'custom': context.l10n.individualProfile,
              }.entries)
            RadioListTile<String>(
              value: e.key,
              groupValue: _preset,
              title: Text(e.value),
              onChanged: (v) => _choosePreset(v!),
            ),
          for (final place in _places.where((p) => _kind(p) == 'custom'))
            RadioListTile<String>(
              value: place.id,
              groupValue: _preset,
              title: Text(place.name),
              onChanged:
                  (_) => _change(() {
                    _preset = place.id;
                    _selected
                      ..clear()
                      ..add(_record(place, 'custom'));
                  }),
            ),
          if (_preset == 'custom')
            TextFormField(
              controller: _name,
              decoration: InputDecoration(labelText: context.l10n.profileName),
              validator:
                  (v) =>
                      v == null || v.trim().isEmpty
                          ? context.l10n.nameRequired
                          : null,
              onChanged: (v) => _change(() => _selected.first['name'] = v),
            ),
        ],
        if (equipment != null) ...[
          Text(
            equipment['name'] as String,
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 8),
          Text(context.strength('equipmentHint')),
          for (final section in [
            StrengthEquipment.basic,
            StrengthEquipment.machines,
            codes.difference(StrengthEquipment.all),
          ])
            if (section.isNotEmpty) ...[
              const SizedBox(height: 16),
              Text(
                context.strength(
                  section == StrengthEquipment.basic
                      ? 'equipmentBasic'
                      : section == StrengthEquipment.machines
                      ? 'equipmentMachines'
                      : 'equipmentLegacy',
                ),
                style: Theme.of(context).textTheme.titleSmall,
              ),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final code in section)
                    FilterChip(
                      label: Text(equipmentLabel(context, code)),
                      selected: codes.contains(code),
                      onSelected:
                          (v) => _change(() {
                            v ? codes.add(code) : codes.remove(code);
                            equipment['equipment'] = codes.toList();
                          }),
                    ),
                ],
              ),
            ],
        ],
        if (step == 'preference')
          for (final value in ['guided', 'freeWeights'])
            RadioListTile<String>(
              value: value,
              groupValue: _preference,
              title: Text(context.strength(value)),
              onChanged: (v) => _change(() => _preference = v),
            ),
      ],
    );
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }
}
