import 'package:provider/provider.dart';
import '../providers/training_program_provider.dart';
import '../providers/cardio_provider.dart';
import '../providers/active_workout_provider.dart';
import 'package:flutter/material.dart';
import '../services/settings_database.dart';
import '../screens/welcome_setup_screen.dart';
import '../l10n/plan_l10n.dart';

/// Presentation gate only. Completion is written by the successful setup flow.
class OnboardingGate extends StatefulWidget {
  const OnboardingGate({super.key, required this.builder});
  final Widget Function(bool startInTraining) builder;
  @override
  State<OnboardingGate> createState() => _OnboardingGateState();
}

class _OnboardingGateState extends State<OnboardingGate> {
  bool _checked = false;
  bool _ready = false, _startInTraining = false;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _check());
  }

  Future<void> _check() async {
    if (_checked || !mounted) return;
    _checked = true;
    try {
      final plans = context.read<TrainingProgramProvider>();
      final active = context.read<ActiveWorkoutProvider>();
      final cardio = context.read<CardioProvider>();
      await Future.wait([
        plans.load(),
        active.restorePersistedWorkout(),
        cardio.initialize(deferHistory: true),
      ]);
      if (!mounted) return;
      bool needsWelcome() =>
          !active.isActive &&
          !cardio.active &&
          plans.active == null &&
          plans.plans.every((plan) => plan.status == 'archived') &&
          plans.error == null;
      if (needsWelcome() &&
          !await SettingsDatabase.instance.getOnboardingDone() &&
          mounted &&
          needsWelcome()) {
        // Mount the shell once, at the selected tab. No duplicate library route
        // and no flash of the empty home screen while choosing a first action.
        _startInTraining =
            await Navigator.push<bool>(
              context,
              MaterialPageRoute(builder: (_) => const WelcomeSetupScreen()),
            ) ==
            true;
      }
      if (mounted) setState(() => _ready = true);
    } catch (_) {
      _checked = false;
      if (mounted) {
        setState(() => _ready = true);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(context.plan('error')),
            action: SnackBarAction(
              label: context.plan('retry'),
              onPressed: _check,
            ),
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) =>
      _ready
          ? widget.builder(_startInTraining)
          : const Scaffold(body: Center(child: CircularProgressIndicator()));
}
