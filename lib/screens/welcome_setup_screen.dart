import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../l10n/data_operation_l10n.dart';
import '../l10n/l10n.dart';
import '../l10n/plan_l10n.dart';
import '../providers/cloud_sync_provider.dart';
import '../providers/locale_provider.dart';
import '../providers/training_program_provider.dart';
import '../l10n/planning_l10n.dart';
import '../widgets/backup_restore.dart';
import '../widgets/backup_lookup_status.dart';
import '../services/settings_database.dart';
import '../widgets/language_preference_picker.dart';
import 'training_plan_screen.dart';

class WelcomeSetupScreen extends StatefulWidget {
  const WelcomeSetupScreen({super.key, this.completeSetup});
  final Future<void> Function()? completeSetup;
  @override
  State<WelcomeSetupScreen> createState() => _WelcomeSetupScreenState();
}

class _WelcomeSetupScreenState extends State<WelcomeSetupScreen> {
  bool _busy = false;
  bool _checkingBackup = false;
  String? _backupMessage;
  String? _error;

  Future<void> _finish({bool free = false}) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await (widget.completeSetup?.call() ??
          SettingsDatabase.instance.setOnboardingDone(true));
      if (!mounted) return;
      Navigator.pop(context, free);
    } catch (_) {
      if (mounted) setState(() => _error = context.planning('savingError'));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _plan({bool fresh = false}) async {
    if (_busy) return;
    final state = context.read<TrainingProgramProvider>();
    setState(() {
      _error = null;
      _busy = true;
    });
    try {
      final saved = await openPlanSetup(
        context,
        startFresh: fresh,
        resume: state.pendingDraft != null,
      );
      if (!mounted) return;
      if (saved == true || state.active != null) {
        _busy = false;
        await _finish();
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _savedPlans() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await Navigator.push<void>(
        context,
        MaterialPageRoute(builder: (_) => const TrainingPlanScreen()),
      );
      if (!mounted) return;
      if (context.read<TrainingProgramProvider>().active != null) {
        _busy = false;
        await _finish();
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _backup() async {
    if (_busy || _checkingBackup) return;
    setState(() {
      _checkingBackup = true;
      _backupMessage = null;
      _error = null;
    });
    final route = ModalRoute.of(context);
    final cloud = context.read<CloudSyncProvider>();
    try {
      if (!cloud.isSignedIn) await cloud.signInWithGoogle();
      if (!mounted || _busy || route?.isCurrent == false || !cloud.isSignedIn) {
        return;
      }
      final message = await offerBackupRestore(context);
      if (mounted && !_busy && route?.isCurrent != false) {
        _backupMessage = message;
      }
    } catch (error) {
      if (mounted && !_busy && route?.isCurrent != false) {
        _backupMessage = dataOperationMessage(context, error);
      }
    } finally {
      if (mounted) setState(() => _checkingBackup = false);
    }
  }

  Future<void> _language() async {
    final provider = context.read<LocaleProvider>();
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      useSafeArea: true,
      builder:
          (c) => SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: LanguagePreferencePicker(
                preference: c.watch<LocaleProvider>().preference,
                showAllOptions: true,
                onChanged: (v) async {
                  try {
                    await provider.setPreference(v);
                    if (c.mounted) Navigator.pop(c);
                  } catch (_) {
                    if (mounted) {
                      setState(() => _error = context.planning('savingError'));
                    }
                  }
                },
              ),
            ),
          ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<TrainingProgramProvider>();
    final draft = state.pendingDraft != null;
    final theme = Theme.of(context);
    return PopScope(
      canPop: !_busy,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Trainy'),
          automaticallyImplyLeading: false,
          actions: [
            IconButton(
              onPressed: _busy ? null : _language,
              icon: const Icon(Icons.language),
              tooltip: context.l10n.language,
            ),
          ],
        ),
        body: SafeArea(
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: ListView(
                padding: const EdgeInsets.fromLTRB(24, 36, 24, 24),
                children: [
                  Text(
                    context.planning('welcomePlan'),
                    style: theme.textTheme.headlineMedium,
                  ),
                  const SizedBox(height: 12),
                  Text(
                    state.plans.isNotEmpty && state.active == null
                        ? context.l10n.resetKeepAccess
                        : context.planning('localTraining'),
                    style: theme.textTheme.bodyLarge,
                  ),
                  const SizedBox(height: 32),
                  if (state.active != null) ...[
                    const TrainingPlanCard(),
                    FilledButton(
                      onPressed: _busy ? null : () => _finish(),
                      child: Text(context.plan('next')),
                    ),
                  ] else ...[
                    FilledButton.icon(
                      onPressed: _busy ? null : () => _plan(),
                      icon: const Icon(Icons.calendar_month_outlined),
                      label: Text(
                        draft
                            ? context.planning('resumeProgram')
                            : context.plan('createPlan'),
                      ),
                    ),
                    if (state.plans.isNotEmpty)
                      TextButton.icon(
                        onPressed: _busy ? null : _savedPlans,
                        icon: const Icon(Icons.history_rounded),
                        label: Text(context.plan('savedPlans')),
                      ),
                    if (draft)
                      TextButton(
                        onPressed: _busy ? null : () => _plan(fresh: true),
                        child: Text(context.planning('discardPlanDraft')),
                      ),
                  ],
                  const SizedBox(height: 12),
                  OutlinedButton(
                    onPressed: _busy ? null : () => _finish(free: true),
                    child: Text(context.planning('freeSession')),
                  ),
                  const SizedBox(height: 16),
                  TextButton.icon(
                    onPressed: _busy || _checkingBackup ? null : _backup,
                    icon: const Icon(Icons.cloud_outlined),
                    label: Text(context.planning('restoreCloud')),
                  ),
                  BackupLookupStatus(
                    pending: _checkingBackup,
                    message: _backupMessage,
                  ),
                  if (_busy) const LinearProgressIndicator(),
                  if (_error != null)
                    Text(
                      _error!,
                      style: TextStyle(color: theme.colorScheme.error),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
