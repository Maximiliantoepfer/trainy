import 'package:flutter/material.dart';

import '../l10n/l10n.dart';
import 'screen_info_dialog.dart';

/// Uses the app bar's typography and keeps help next to the relevant title.
class PageHeading extends StatelessWidget {
  const PageHeading(this.title, {super.key, required this.help});

  final String title;
  final String help;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Flexible(
        child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
      ),
      IconButton(
        tooltip: context.l10n.info,
        icon: const Icon(Icons.info_outline_rounded, size: 20),
        color: Theme.of(context).colorScheme.onSurfaceVariant,
        onPressed:
            () =>
                showScreenInfoDialog(context, title: title, description: help),
      ),
    ],
  );
}
