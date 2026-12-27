import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../l10n/l10n.dart';
import '../l10n/plan_l10n.dart';
import '../l10n/planning_l10n.dart';
import '../providers/active_workout_provider.dart';
import '../providers/cardio_provider.dart';
import '../providers/cloud_sync_provider.dart';
import '../providers/data_lifecycle_provider.dart';

/// Both entry points confirm the same archive. Returns an optional localized
/// message if the caller is still on the same screen after the operation.
Future<String?> offerBackupRestore(
  BuildContext context, {
  bool afterLogin = false,
}) async {
  final cloud = context.read<CloudSyncProvider>();
  final active = context.read<ActiveWorkoutProvider>();
  final cardio = context.read<CardioProvider>();
  final lifecycle = context.read<DataLifecycleProvider>();
  final unavailable = context.planning('backupUnavailable');
  final finishFirst = context.planning('finishFirst');
  final wasBackingUp = cloud.syncEnabled;
  final paused = context.planning('backupOff');
  bool inProgress() =>
      active.isActive || cardio.active || cardio.saving || cardio.saveFailed;
  if (inProgress()) return finishFirst;
  try {
    final backup = await cloud.latestBackup();
    if (!context.mounted) return null;
    if (backup == null) {
      return afterLogin
          ? context.l10n.signedInSuccessfully
          : context.planning('backupMissing');
    }
    final choice = await showDialog<bool>(
      context: context,
      builder:
          (c) => AlertDialog(
            title: Text(c.plan('backupFound')),
            scrollable: true,
            content: Text(
              [
                if (backup.email != null) backup.email!,
                if (backup.updated != null)
                  DateFormat.yMMMd(
                    Localizations.localeOf(c).toString(),
                  ).add_jm().format(backup.updated!.toLocal()),
                c.plan('restoreHint'),
                if (!cloud.syncEnabled) c.planning('backupOff'),
              ].join('\n'),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(c, false),
                child: Text(c.plan('keepLocal')),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(c, true),
                child: Text(c.plan('restore')),
              ),
            ],
          ),
    );
    if (!context.mounted || choice != true) return null;
    if (inProgress()) return finishFirst;
    await cloud.restoreNow(backup);
  } catch (_) {
    if (wasBackingUp && !cloud.syncEnabled) return '$unavailable\n$paused';
    return unavailable;
  }
  // Every provider backed by the previous database must be recreated.
  lifecycle.notifyDataWasReplaced();
  return null;
}
