import 'package:flutter/material.dart';

extension CompletionLabels on BuildContext {
  String completion(String key) {
    final de = Localizations.localeOf(this).languageCode == 'de';
    final labels = switch (key) {
      'confirm' => ('Als absolviert markieren', 'Mark as completed'),
      'partial' => ('Teilweise absolviert', 'Partially completed'),
      'free' => ('Freies Training', 'Free workout'),
      'assigned' => ('Dem Plan zugeordnet', 'Linked to plan'),
      'failed' => (
        'Zuordnung nicht mehr möglich. Deine Aufzeichnung bleibt erhalten.',
        'Could not link this session. Your recording is safe.',
      ),
      'link' => ('Zuordnen', 'Link to plan'),
      'skip' => ('Frei lassen', 'Keep separate'),
      'prompt' => ('Dem Trainingsplan zuordnen?', 'Link to your plan?'),
      'confirmHint' => (
        'Nur der Planstatus ändert sich. Die aufgezeichnete Leistung bleibt erhalten.',
        'Only the plan status changes. Your recorded performance stays the same.',
      ),
      _ => (key, key),
    };
    return de ? labels.$1 : labels.$2;
  }
}
