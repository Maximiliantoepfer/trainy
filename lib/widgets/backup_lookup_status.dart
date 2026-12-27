import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../l10n/l10n.dart';
import '../providers/cloud_sync_provider.dart';

/// Keep Google sign-in and the subsequent backup lookup local to their card.
class BackupLookupStatus extends StatelessWidget {
  const BackupLookupStatus({
    super.key,
    required this.pending,
    this.uploading = false,
    this.message,
  });

  final bool pending;
  final bool uploading;
  final String? message;

  @override
  Widget build(BuildContext context) {
    final String label;
    if (uploading) {
      label = context.l10n.savingBackupStatus;
    } else if (pending) {
      final signedIn = context.select<CloudSyncProvider, bool>(
        (cloud) => cloud.isSignedIn,
      );
      label =
          signedIn
              ? context.l10n.checkingBackupStatus
              : context.l10n.choosingAccountStatus;
    } else if (message != null) {
      label = message!;
    } else {
      return const SizedBox.shrink();
    }
    return Semantics(
      liveRegion: true,
      child: Padding(
        padding: const EdgeInsets.only(top: 12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (pending || uploading)
              const SizedBox.square(
                dimension: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            else
              const Icon(Icons.info_outline_rounded, size: 20),
            const SizedBox(width: 10),
            Expanded(
              child: Text(label, style: Theme.of(context).textTheme.bodyMedium),
            ),
          ],
        ),
      ),
    );
  }
}
