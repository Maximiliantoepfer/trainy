import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../l10n/data_operation_l10n.dart';
import '../l10n/l10n.dart';
import '../l10n/planning_l10n.dart';
import '../providers/active_workout_provider.dart';
import '../providers/cardio_provider.dart';
import '../providers/cloud_sync_provider.dart';
import '../providers/data_lifecycle_provider.dart';
import '../providers/locale_provider.dart';
import '../providers/theme_provider.dart';
import '../services/data_operation.dart';

enum _Scope { profile, device, cloud, account }

typedef _Options = ({bool cloud, bool keepAppearance});

/// A local reset never implies permission to delete the cloud backup or account.
class DataPrivacyCard extends StatefulWidget {
  const DataPrivacyCard({super.key, required this.checkingBackup});
  final bool checkingBackup;

  @override
  State<DataPrivacyCard> createState() => _DataPrivacyCardState();
}

class _DataPrivacyCardState extends State<DataPrivacyCard> {
  bool _confirming = false;

  bool get _inTraining {
    final cardio = context.read<CardioProvider>();
    return context.read<ActiveWorkoutProvider>().isActive ||
        cardio.active ||
        cardio.saving ||
        cardio.saveFailed;
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final sync = context.watch<CloudSyncProvider>();
    final busy =
        context.watch<DataLifecycleProvider>().isBusy ||
        widget.checkingBackup ||
        sync.isBusy ||
        _confirming;
    Widget row(_Scope action, IconData icon, String title, String subtitle) {
      final color =
          action == _Scope.account ? Theme.of(context).colorScheme.error : null;
      return ListTile(
        key: ValueKey('privacy-${action.name}'),
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        leading: Icon(icon, color: color),
        title: Text(title, style: TextStyle(color: color)),
        subtitle: Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text(subtitle),
        ),
        enabled: !busy,
        onTap: () => _start(action),
      );
    }

    const divider = Divider(height: 1, indent: 56, endIndent: 16);
    return Card(
      child: Column(
        children: [
          row(
            _Scope.profile,
            Icons.person_outline_rounded,
            l.resetProfile,
            l.resetProfileDescription,
          ),
          divider,
          row(
            _Scope.device,
            Icons.restart_alt_rounded,
            l.resetDevice,
            l.resetDeviceDescription,
          ),
          if (sync.isSignedIn) ...[
            divider,
            row(
              _Scope.cloud,
              Icons.cloud_off_rounded,
              l.deleteCloudData,
              l.deleteCloudDataDescription,
            ),
          ],
          if (sync.isSignedIn || sync.pendingLocalDeletion) ...[
            divider,
            row(
              _Scope.account,
              Icons.person_remove_outlined,
              l.deleteAccountAndData,
              l.deleteAccountAndDataDescription,
            ),
          ],
        ],
      ),
    );
  }

  void _message(String text) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _start(_Scope scope) async {
    if (_confirming || widget.checkingBackup) return;
    final sync = context.read<CloudSyncProvider>();
    final lifecycle = context.read<DataLifecycleProvider>();
    final locale = context.read<LocaleProvider>();
    final theme = context.read<ThemeProvider>();
    final account = sync.user;
    final wasBackingUp = sync.syncEnabled;
    final l = context.l10n;
    if (sync.isBusy || lifecycle.isBusy) return;
    if (scope != _Scope.cloud && _inTraining) {
      _message(l.resetBlocked);
      return;
    }
    setState(() => _confirming = true);
    bool removedCloud = false;
    bool combined = false;
    try {
      final options = await _confirm(
        scope,
        signedIn: account != null,
        email: account?.email,
      );
      if (options == null || !mounted || widget.checkingBackup) return;
      if (scope != _Scope.cloud && _inTraining) {
        _message(l.resetBlocked);
        return;
      }
      void checkAccount() {
        if (sync.user?.uid != account?.uid) {
          throw const DataOperationFailure('confirm', 'user-mismatch');
        }
      }

      checkAccount();
      combined = scope == _Scope.device && options.cloud;
      await DataOperation.instance.run('reset', () async {
        switch (scope) {
          case _Scope.profile:
            await lifecycle.resetTrainingProfile();
          case _Scope.device:
            if (options.cloud) {
              await sync.deleteCloudData();
              removedCloud = true;
              checkAccount();
            }
            if (options.keepAppearance) {
              await lifecycle.resetLocalTrainingData();
            } else {
              await lifecycle.deleteAllLocalData();
            }
          case _Scope.cloud:
            await sync.deleteCloudData();
          case _Scope.account:
            await sync.deleteAccountAndAllData();
            lifecycle.notifyDataWasReplaced();
        }
      });
      if (scope == _Scope.account ||
          (scope == _Scope.device && !options.keepAppearance)) {
        await Future.wait([locale.init(), theme.reload()]);
      }
      if (mounted && scope == _Scope.cloud) _message(l.cloudDataDeleted);
    } catch (error) {
      if (!mounted) return;
      final failure = [
        dataOperationMessage(context, error),
        if (wasBackingUp && !sync.syncEnabled && sync.user?.uid == account?.uid)
          context.planning('backupOff'),
      ].join('\n');
      _message(
        removedCloud
            ? l.resetCloudPartial
            : combined
            ? '${l.resetCloudFailed}\n$failure'
            : failure,
      );
    } finally {
      if (mounted) setState(() => _confirming = false);
    }
  }

  Future<_Options?> _confirm(
    _Scope scope, {
    required bool signedIn,
    String? email,
  }) async {
    final l = context.l10n;
    var cloud = false;
    var keep = false;
    final (title, body) = switch (scope) {
      _Scope.profile => (l.resetProfile, l.resetProfileConfirm),
      _Scope.device => (l.resetDevice, l.resetDeviceConfirm),
      _Scope.cloud => (l.deleteCloudData, l.deleteCloudDataConfirm),
      _Scope.account => (l.deleteAccountAndData, l.deleteAccountAndDataConfirm),
    };
    final first = await showDialog<bool>(
      context: context,
      builder:
          (c) => StatefulBuilder(
            builder:
                (c, update) => AlertDialog(
                  scrollable: true,
                  title: Text(title),
                  content: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(body),
                      if (scope == _Scope.profile) ...[
                        const SizedBox(height: 12),
                        Text(l.resetProfileKeep),
                      ],
                      if (scope == _Scope.device) ...[
                        const SizedBox(height: 12),
                        CheckboxListTile(
                          value: keep,
                          contentPadding: EdgeInsets.zero,
                          controlAffinity: ListTileControlAffinity.leading,
                          title: Text(l.resetDeviceKeepLook),
                          onChanged: (v) => update(() => keep = v == true),
                        ),
                        if (signedIn)
                          CheckboxListTile(
                            key: const ValueKey('reset-with-cloud'),
                            value: cloud,
                            contentPadding: EdgeInsets.zero,
                            controlAffinity: ListTileControlAffinity.leading,
                            title: Text(l.resetWithCloud),
                            subtitle: email == null ? null : Text(email),
                            onChanged: (v) => update(() => cloud = v == true),
                          ),
                      ] else if (scope != _Scope.profile && email != null) ...[
                        const SizedBox(height: 12),
                        Text(email, style: Theme.of(c).textTheme.titleSmall),
                      ],
                    ],
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(c, false),
                      child: Text(l.cancel),
                    ),
                    FilledButton(
                      key: const ValueKey('privacy-next'),
                      onPressed: () => Navigator.pop(c, true),
                      child: Text(
                        scope == _Scope.profile ? l.resetNow : l.continueLabel,
                      ),
                    ),
                  ],
                ),
          ),
    );
    if (first != true || !mounted) return null;
    final options = (keepAppearance: keep, cloud: cloud);
    if (scope == _Scope.profile) return options;
    final (secondTitle, details) = switch (scope) {
      _Scope.cloud => (
        l.confirmCloudDeleteAgain,
        l.confirmCloudDeleteAgainDescription,
      ),
      _Scope.account => (
        l.confirmAccountDeleteAgain,
        l.confirmAccountDeleteAgainDescription,
      ),
      _ => (
        cloud ? l.resetWithCloudTitle : l.resetLocalOnly,
        [
          cloud ? l.resetWithCloudBody : l.resetCloudUnchanged,
          if (!keep) l.resetLookOff,
          l.confirmAccountDeleteAgainDescription,
        ].join('\n\n'),
      ),
    };
    final finalStep = await showDialog<bool>(
      context: context,
      builder:
          (c) => AlertDialog(
            scrollable: true,
            title: Text(secondTitle),
            content: Text(
              [
                if (email != null && (scope != _Scope.device || cloud)) email,
                details,
              ].join('\n\n'),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(c, false),
                child: Text(l.cancel),
              ),
              FilledButton(
                key: const ValueKey('privacy-confirm'),
                style: FilledButton.styleFrom(
                  backgroundColor: Theme.of(c).colorScheme.error,
                  foregroundColor: Theme.of(c).colorScheme.onError,
                ),
                onPressed: () => Navigator.pop(c, true),
                child: Text(
                  scope == _Scope.device ? l.resetNow : l.deletePermanently,
                ),
              ),
            ],
          ),
    );
    return finalStep == true ? options : null;
  }
}
