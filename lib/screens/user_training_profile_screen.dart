import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../models/training_program.dart';
import '../l10n/plan_l10n.dart';
import '../l10n/cardio_l10n.dart';
import '../providers/cardio_provider.dart';
import '../providers/training_profile_provider.dart';
import '../providers/training_program_provider.dart';
import '../widgets/training_profile_settings_card.dart';
import '../widgets/plan_controls.dart';
import 'cardio_profile_screen.dart';
import 'cardio_health_screen.dart';
import '../widgets/health_connection_status.dart';
import '../widgets/offline_voice_setup.dart';
import 'strength_profile_screen.dart';
import 'training_plan_screen.dart';
import 'running_replan_screen.dart';
import '../l10n/planning_l10n.dart';

class UserTrainingProfileScreen extends StatefulWidget {
  const UserTrainingProfileScreen({
    super.key,
    this.strengthOnly = false,
    this.setup = false,
  });
  final bool strengthOnly;
  final bool setup;
  @override
  State<UserTrainingProfileScreen> createState() =>
      _UserTrainingProfileScreenState();
}

class _UserTrainingProfileScreenState extends State<UserTrainingProfileScreen> {
  UserTrainingProfile? _profile;
  bool _busy = false;
  String? _error;
  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final p =
          await context
              .read<TrainingProgramProvider>()
              .repository
              .userProfile();
      if (mounted) setState(() => _profile = p);
    } catch (_) {
      if (mounted) setState(() => _error = 'error');
    }
  }

  Future<void> _update(Map<String, dynamic> changes) async {
    setState(() => _busy = true);
    try {
      final repo = context.read<TrainingProgramProvider>().repository;
      final latest = await repo.userProfile();
      final p = UserTrainingProfile.fromJson({...latest.toJson(), ...changes});
      await repo.saveUserProfile(p);
      if (!mounted) return;
      await context.read<CardioProvider>().load();
      if (mounted) {
        setState(() {
          _profile = p;
          _error = null;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _error = 'savingError');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _editSport(String sport) async {
    final running = sport == 'running';
    final saved = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder:
            (c) =>
                running
                    ? CardioProfileScreen(
                      provider: c.read<CardioProvider>(),
                      offerReplan: false,
                    )
                    : const StrengthProfileScreen(),
      ),
    );
    if (saved != true || !mounted) return;
    await _load();
    if (!mounted) return;
    final plan = context.read<TrainingProgramProvider>().active;
    final relevant =
        plan != null &&
        (running ? plan.hasRunning : plan.strengthSeries.isNotEmpty);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(context.planning('profileSaved')),
        action:
            !relevant
                ? null
                : SnackBarAction(
                  label: context.planning('reviewPlan'),
                  onPressed: () {
                    if (!mounted) return;
                    if (running &&
                        plan.strengthSettings['manualRunning'] != true) {
                      Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => RunningReplanScreen(plan: plan),
                        ),
                      );
                    } else {
                      openPlanSetup(context, plan: plan, section: sport);
                    }
                  },
                ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.strengthOnly) return const StrengthProfileScreen();
    final p = _profile;
    return Scaffold(
      bottomNavigationBar:
          widget.setup
              ? SafeArea(
                minimum: const EdgeInsets.all(20),
                child: FilledButton(
                  onPressed: _busy ? null : () => Navigator.pop(context),
                  child: Text(context.plan('next')),
                ),
              )
              : null,
      appBar: AppBar(
        title: Text(
          context.plan(widget.strengthOnly ? 'strengthProfile' : 'profile'),
        ),
      ),
      body:
          p == null
              ? Center(
                child: TextButton(
                  onPressed: _load,
                  child: Text(context.plan('retry')),
                ),
              )
              : ListView(
                padding: const EdgeInsets.all(20),
                children: [
                  if (!widget.strengthOnly) ...[
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              context.plan('interests'),
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                            const SizedBox(height: 12),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: [
                                for (final s in [
                                  'strength',
                                  'running',
                                  'mobility',
                                ])
                                  FilterChip(
                                    label: Text(context.plan(s)),
                                    selected:
                                        p.interests.contains(s) ||
                                        (s == 'running' &&
                                            p.interests.contains('cardio')),
                                    onSelected:
                                        _busy
                                            ? null
                                            : (v) {
                                              final values =
                                                  p.interests
                                                      .map(
                                                        (s) =>
                                                            s == 'cardio'
                                                                ? 'running'
                                                                : s,
                                                      )
                                                      .toSet();
                                              v
                                                  ? values.add(s)
                                                  : values.remove(s);
                                              _update({
                                                'interests': values.toList(),
                                                'interestsVersion': 1,
                                              });
                                            },
                                  ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                    Card(
                      child: ListTile(
                        title: Text(context.plan('units')),
                        subtitle: Text(context.plan(p.units.name)),
                        trailing: const Icon(Icons.chevron_right),
                        onTap:
                            _busy
                                ? null
                                : () async {
                                  final v = await choosePlanValue(
                                    context,
                                    'units',
                                    ['metric', 'imperial'],
                                    p.units.name,
                                  );
                                  if (v != null && mounted) {
                                    await _update({'units': v});
                                  }
                                },
                      ),
                    ),
                    const SizedBox(height: 16),
                    Card(
                      child: Column(
                        children: [
                          ListTile(
                            leading: const Icon(Icons.directions_run),
                            title: Text(context.plan('runningProfile')),
                            trailing: const Icon(Icons.chevron_right),
                            onTap: () => _editSport('running'),
                          ),
                          ListTile(
                            leading: const Icon(Icons.fitness_center),
                            title: Text(context.plan('strengthProfile')),
                            trailing: const Icon(Icons.chevron_right),
                            onTap: () => _editSport('strength'),
                          ),
                        ],
                      ),
                    ),
                  ] else ...[
                    Card(
                      child: ListTile(
                        title: Text(context.plan('level')),
                        subtitle: Text(context.plan(p.strengthLevel)),
                        trailing: const Icon(Icons.chevron_right),
                        onTap:
                            _busy
                                ? null
                                : () async {
                                  final v =
                                      await choosePlanValue(context, 'level', [
                                        'starting',
                                        'beginner',
                                        'intermediate',
                                        'experienced',
                                      ], p.strengthLevel);
                                  if (v != null && mounted) {
                                    await _update({'strengthLevel': v});
                                  }
                                },
                      ),
                    ),
                    const SizedBox(height: 24),
                    TrainingProfileSettingsCard(
                      store: context.read<TrainingProfileProvider>(),
                    ),
                  ],
                  if (_error != null) PlanError(_error!),
                ],
              ),
    );
  }
}

class TrainingConnectionsCard extends StatefulWidget {
  const TrainingConnectionsCard({super.key});
  @override
  State<TrainingConnectionsCard> createState() =>
      _TrainingConnectionsCardState();
}

class _TrainingConnectionsCardState extends State<TrainingConnectionsCard> {
  bool _busy = false;
  @override
  Widget build(BuildContext context) {
    final p = context.watch<CardioProvider>();
    return Card(
      child: Column(
        children: [
          ListTile(
            leading: const Icon(Icons.favorite_outline),
            title: Text(context.plan('health')),
            subtitle: const HealthConnectionStatus(),
            trailing: const Icon(Icons.chevron_right),
            onTap:
                () => Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const CardioHealthScreen()),
                ),
          ),
          SwitchListTile(
            title: Text(context.recording('audio')),
            secondary: const Icon(Icons.volume_up_outlined),
            value: p.profile.planning.audio ?? true,
            onChanged:
                _busy
                    ? null
                    : (value) async {
                      setState(() => _busy = true);
                      try {
                        await p.setAudioEnabled(value);
                      } catch (_) {
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(context.plan('savingError')),
                            ),
                          );
                        }
                      } finally {
                        if (mounted) setState(() => _busy = false);
                      }
                    },
          ),
          if (OfflineVoiceSetup.supported &&
              p.profile.planning.audio != false &&
              !p.active)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: OfflineVoiceSetup(
                key: ValueKey(Localizations.localeOf(context)),
                provider: p,
              ),
            ),
          SwitchListTile(
            title: Text(context.plan('sensorBackup')),
            subtitle: Text(context.plan('sensorHint')),
            value: p.profile.backupSensorData,
            onChanged:
                _busy
                    ? null
                    : (v) async {
                      setState(() => _busy = true);
                      try {
                        final repo =
                            context.read<TrainingProgramProvider>().repository;
                        final current = await repo.userProfile();
                        await repo.saveUserProfile(
                          UserTrainingProfile.fromJson({
                            ...current.toJson(),
                            'backupSensorData': v,
                          }),
                        );
                        await p.load();
                      } catch (_) {
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(context.plan('savingError')),
                            ),
                          );
                        }
                      } finally {
                        if (mounted) setState(() => _busy = false);
                      }
                    },
          ),
        ],
      ),
    );
  }
}
