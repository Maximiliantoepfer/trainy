import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:flutter_colorpicker/flutter_colorpicker.dart';
import 'package:provider/provider.dart';

import '../providers/theme_provider.dart';
import '../providers/cloud_sync_provider.dart';
import '../providers/training_program_provider.dart';
import '../widgets/backup_lookup_status.dart';
import '../widgets/backup_restore.dart';
import '../widgets/active_workout_banner.dart';
import '../widgets/page_heading.dart';
import '../l10n/planning_l10n.dart';
import '../providers/active_workout_provider.dart';
import '../providers/locale_provider.dart';
import '../widgets/data_privacy_card.dart';
import '../widgets/language_preference_picker.dart';
import 'training_plan_screen.dart';
import 'user_training_profile_screen.dart';
import '../l10n/l10n.dart';
import '../l10n/data_operation_l10n.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;
  bool _checkingBackup = false;
  bool _uploading = false;
  String? _backupMessage;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final theme = context.watch<ThemeProvider>();
    final scheme = Theme.of(context).colorScheme;
    final active = context.watch<ActiveWorkoutProvider>();
    final locale = context.watch<LocaleProvider>();
    final l10n = context.l10n;
    final hasPlans = context.select<TrainingProgramProvider, bool>(
      (programs) => programs.plans.isNotEmpty,
    );

    return Scaffold(
      appBar: AppBar(
        title: PageHeading(
          context.planning('profile'),
          help: l10n.settingsDescription,
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 40),
        children: [
          const TrainingPlanCard(),
          const SizedBox(height: 12),
          Card(
            child: ListTile(
              leading: const Icon(Icons.person_outline),
              title: Text(context.planning('profiles')),
              trailing: const Icon(Icons.chevron_right),
              onTap:
                  () => Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => const UserTrainingProfileScreen(),
                    ),
                  ),
            ),
          ),
          const SizedBox(height: 24),
          AnimatedSize(
            duration: const Duration(milliseconds: 250),
            curve: Curves.easeOutCubic,
            child:
                active.isActive
                    ? const Padding(
                      padding: EdgeInsets.only(bottom: 16),
                      child: ActiveWorkoutBanner(),
                    )
                    : const SizedBox.shrink(),
          ),

          // --- Appearance ---
          _SectionHeader(title: l10n.appearance),
          const SizedBox(height: 12),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l10n.designMode,
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 12),
                  SegmentedButton<ThemeMode>(
                    direction:
                        MediaQuery.textScalerOf(context).scale(14) > 18 ||
                                MediaQuery.sizeOf(context).width < 360
                            ? Axis.vertical
                            : Axis.horizontal,
                    showSelectedIcon: false,
                    segments: [
                      ButtonSegment(
                        value: ThemeMode.system,
                        label: Text(l10n.system),
                      ),
                      ButtonSegment(
                        value: ThemeMode.light,
                        label: Text(l10n.light),
                      ),
                      ButtonSegment(
                        value: ThemeMode.dark,
                        label: Text(l10n.dark),
                      ),
                    ],
                    selected: {theme.themeMode},
                    onSelectionChanged: (v) {
                      final newMode = v.first;
                      theme.setThemeMode(newMode);
                    },
                  ),
                  const SizedBox(height: 20),
                  Text(
                    l10n.accentColor,
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 4,
                    runSpacing: 4,
                    children: [
                      for (final c in _quickSwatches)
                        _ColorDot(
                          color: c,
                          isSelected: c.toARGB32() == theme.accent.toARGB32(),
                          onTap: () => theme.setAccent(c),
                        ),
                      _ColorDot(
                        color: theme.accent,
                        isSelected: false,
                        isCustom: true,
                        onTap: () => _pickAccent(context, theme),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),

          const SizedBox(height: 16),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l10n.language,
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 12),
                  LanguagePreferencePicker(
                    preference: locale.preference,
                    onChanged: context.read<LocaleProvider>().setPreference,
                  ),
                ],
              ),
            ),
          ),

          const SizedBox(height: 24),

          const TrainingConnectionsCard(),
          const SizedBox(height: 24),

          // --- Cloud ---
          _SectionHeader(title: l10n.cloudBackup),
          const SizedBox(height: 12),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Consumer<CloudSyncProvider>(
                builder: (context, sync, _) {
                  final lookup = BackupLookupStatus(
                    pending: _checkingBackup,
                    uploading: _uploading,
                    message: _backupMessage,
                  );
                  if (!sync.isSignedIn) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          context.l10n.cloudBackupDescription,
                          style: Theme.of(context).textTheme.bodyMedium
                              ?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                        const SizedBox(height: 16),
                        SizedBox(
                          width: double.infinity,
                          child: FilledButton.icon(
                            onPressed:
                                sync.isBusy || _checkingBackup
                                    ? null
                                    : () => _restore(afterLogin: true),
                            icon: const Icon(Icons.login_rounded),
                            label: Text(l10n.signInWithGoogle),
                          ),
                        ),
                        lookup,
                      ],
                    );
                  }

                  final restoring =
                      sync.isBusy || _checkingBackup || _uploading;
                  final email = sync.user?.email ?? context.l10n.signedIn;
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            Icons.account_circle_outlined,
                            size: 20,
                            color: scheme.primary,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              email,
                              style: Theme.of(context).textTheme.bodyMedium,
                            ),
                          ),
                        ],
                      ),
                      lookup,
                      if (sync.lastSyncMillis > 0) ...[
                        const SizedBox(height: 4),
                        Text(
                          context.l10n.lastBackup(
                            _formatSync(context, sync.lastSyncMillis),
                          ),
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
                      const SizedBox(height: 16),
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              l10n.automaticBackup,
                              style: Theme.of(context).textTheme.bodyMedium,
                            ),
                          ),
                          Switch(
                            value: sync.syncEnabled,
                            onChanged:
                                restoring
                                    ? null
                                    : (value) => _cloudAction(
                                      () => sync.setSyncEnabled(value),
                                      uploading: value,
                                    ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      LayoutBuilder(
                        builder: (context, constraints) {
                          final backup = FilledButton.icon(
                            onPressed: restoring ? null : _backup,
                            icon: const Icon(Icons.cloud_upload_outlined),
                            label: Text(l10n.backUp),
                          );
                          final restore = OutlinedButton.icon(
                            onPressed: restoring ? null : _restore,
                            icon: const Icon(Icons.cloud_download_outlined),
                            label: Text(l10n.load),
                          );
                          if (constraints.maxWidth < 300 ||
                              MediaQuery.textScalerOf(context).scale(14) > 16) {
                            return Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                backup,
                                const SizedBox(height: 10),
                                restore,
                              ],
                            );
                          }
                          return Row(
                            children: [
                              Expanded(child: backup),
                              const SizedBox(width: 10),
                              Expanded(child: restore),
                            ],
                          );
                        },
                      ),
                      const SizedBox(height: 8),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: TextButton.icon(
                          onPressed:
                              restoring
                                  ? null
                                  : () => _cloudAction(sync.signOut),
                          icon: const Icon(Icons.logout_rounded, size: 18),
                          label: Text(l10n.signOut),
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),

          const SizedBox(height: 24),
          _SectionHeader(title: l10n.dataAndPrivacy),
          const SizedBox(height: 12),
          if (hasPlans) ...[
            Card(
              child: ListTile(
                leading: const Icon(Icons.event_repeat_rounded),
                title: Text(
                  l10n.newPlanOnly,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                subtitle: Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(l10n.newPlanOnlyHint),
                ),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => openPlanSetup(context),
              ),
            ),
            const SizedBox(height: 12),
          ],
          DataPrivacyCard(checkingBackup: _checkingBackup),
        ],
      ),
    );
  }

  Future<void> _pickAccent(BuildContext context, ThemeProvider theme) async {
    Color temp = theme.accent;
    final brightness = _effectiveBrightness(context, theme.themeMode);
    final colors = <Color>[
      ..._universalColors,
      if (brightness == Brightness.light) ..._lightOnlyColors,
      if (brightness == Brightness.dark) ..._darkOnlyColors,
    ];
    await showDialog(
      context: context,
      builder:
          (ctx) => AlertDialog(
            title: Text(ctx.l10n.accentColor),
            content: SingleChildScrollView(
              child: BlockPicker(
                pickerColor: temp,
                onColorChanged: (c) => temp = c,
                availableColors: colors,
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(ctx.l10n.cancel),
              ),
              FilledButton(
                onPressed: () {
                  Navigator.pop(ctx);
                  theme.setAccent(temp);
                },
                child: Text(ctx.l10n.apply),
              ),
            ],
          ),
    );
  }

  Future<void> _backup() => _cloudAction(
    context.read<CloudSyncProvider>().backupNow,
    uploading: true,
    success: context.l10n.backupUploaded,
  );

  Future<void> _restore({bool afterLogin = false}) async {
    if (_checkingBackup) return;
    final route = ModalRoute.of(context);
    setState(() {
      _checkingBackup = true;
      _backupMessage = null;
    });
    try {
      if (afterLogin) {
        final cloud = context.read<CloudSyncProvider>();
        await cloud.signInWithGoogle();
        if (!mounted || route?.isCurrent == false || !cloud.isSignedIn) return;
      }
      final message = await offerBackupRestore(context, afterLogin: afterLogin);
      if (mounted && route?.isCurrent != false) _backupMessage = message;
    } catch (error) {
      if (mounted && route?.isCurrent != false) {
        _backupMessage = dataOperationMessage(context, error);
      }
    } finally {
      if (mounted) setState(() => _checkingBackup = false);
    }
  }

  Future<void> _cloudAction(
    Future<void> Function() action, {
    bool uploading = false,
    String? success,
  }) async {
    if (_checkingBackup || _uploading) return;
    setState(() {
      _backupMessage = null;
      _uploading = uploading;
    });
    try {
      await action();
      _backupMessage = success;
    } catch (error) {
      if (mounted) _backupMessage = dataOperationMessage(context, error);
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  String _formatSync(BuildContext context, int millis) {
    final d = DateTime.fromMillisecondsSinceEpoch(millis).toLocal();
    return DateFormat.yMMMd(
      Localizations.localeOf(context).toLanguageTag(),
    ).add_Hm().format(d);
  }
}

class _SectionHeader extends StatelessWidget {
  final String title;
  const _SectionHeader({required this.title});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(left: 4),
      child: Text(
        title,
        style: Theme.of(context).textTheme.titleLarge?.copyWith(
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

class _ColorDot extends StatelessWidget {
  final Color color;
  final bool isSelected;
  final bool isCustom;
  final VoidCallback onTap;

  const _ColorDot({
    required this.color,
    required this.isSelected,
    required this.onTap,
    this.isCustom = false,
  });

  @override
  Widget build(BuildContext context) {
    return Semantics(
      selected: isSelected,
      child: IconButton(
        tooltip:
            isCustom
                ? context.l10n.accentColor
                : '${context.l10n.accentColor} #${color.toARGB32().toRadixString(16).substring(2).toUpperCase()}',
        onPressed: onTap,
        padding: const EdgeInsets.all(7),
        icon: AnimatedContainer(
          duration:
              MediaQuery.disableAnimationsOf(context)
                  ? Duration.zero
                  : const Duration(milliseconds: 200),
          width: 34,
          height: 34,
          decoration: BoxDecoration(
            color: isCustom ? null : color,
            gradient:
                isCustom
                    ? LinearGradient(
                      colors: [
                        Colors.red,
                        Colors.orange,
                        Colors.yellow,
                        Colors.green,
                        Colors.blue,
                        Colors.purple,
                      ],
                    )
                    : null,
            shape: BoxShape.circle,
            border:
                isSelected
                    ? Border.all(
                      color: Theme.of(context).colorScheme.onSurface,
                      width: 2.5,
                    )
                    : Border.all(
                      color: Theme.of(
                        context,
                      ).colorScheme.outlineVariant.withValues(alpha: 0.4),
                    ),
          ),
          child:
              isCustom
                  ? const Icon(
                    Icons.palette_rounded,
                    size: 18,
                    color: Colors.white,
                  )
                  : isSelected
                  ? Icon(
                    Icons.check_rounded,
                    size: 18,
                    color:
                        color.computeLuminance() > .18
                            ? Colors.black
                            : Colors.white,
                  )
                  : null,
        ),
      ),
    );
  }
}

const _quickSwatches = <Color>[
  Color(0xFF5285FA),
  Color(0xFF0EC7FF),
  Color(0xFF4CAF50),
  Color(0xFFFF5722),
  Color(0xFFD32F2F),
  Color(0xFFE91E63),
  Color(0xFF9C27B0),
];

const _universalColors = <Color>[
  Colors.red,
  Colors.pink,
  Colors.purple,
  Colors.blue,
  Colors.teal,
  Colors.deepOrange,
  Colors.blueGrey,
];

const _lightOnlyColors = <Color>[
  Colors.deepPurple,
  Colors.indigo,
  Color(0xFF000000),
];

const _darkOnlyColors = <Color>[
  Colors.lightBlue,
  Colors.cyan,
  Colors.green,
  Colors.lightGreen,
  Colors.lime,
  Colors.yellow,
  Colors.amber,
  Colors.orange,
  Color(0xFFFFFFFF),
];

Brightness _effectiveBrightness(BuildContext context, ThemeMode mode) {
  return switch (mode) {
    ThemeMode.light => Brightness.light,
    ThemeMode.dark => Brightness.dark,
    ThemeMode.system => MediaQuery.platformBrightnessOf(context),
  };
}
