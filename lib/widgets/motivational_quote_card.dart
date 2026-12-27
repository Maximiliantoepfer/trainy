import 'package:flutter/material.dart';

import '../data/motivational_quotes.dart';
import '../l10n/l10n.dart';

class MotivationalQuoteCard extends StatelessWidget {
  const MotivationalQuoteCard({super.key, this.date});
  final DateTime? date;

  String get _todaysQuoteKey {
    final now = date ?? DateTime.now();
    final index = (now.day + now.month * 31) % motivationalQuoteKeys.length;
    return motivationalQuoteKeys[index];
  }

  @override
  Widget build(BuildContext context) {
    final quote = context.l10n.motivationalQuote(_todaysQuoteKey);
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    return Card(
      color: Color.alphaBlend(
        scheme.primary.withValues(alpha: .055),
        scheme.surfaceContainerLow,
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            RotatedBox(
              quarterTurns: 2,
              child: Icon(
                Icons.format_quote_rounded,
                color: scheme.onPrimaryContainer,
              ),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    context.l10n.quoteOfTheDay,
                    style: textTheme.labelMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    quote,
                    style: textTheme.bodyLarge?.copyWith(height: 1.4),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
