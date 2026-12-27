import 'package:flutter/widgets.dart';
import 'l10n.dart';

extension PlanL10n on BuildContext {
  String plan(String key) {
    if (key == 'myPlan') return l10n.trainingPlan;
    if (key == 'templateNeedsPlace') {
      return Localizations.localeOf(this).languageCode == 'de'
          ? 'Richte zuerst einen Trainingsort ein. Dann passen wir die Übungen an deine Ausstattung an.'
          : 'Set up a training location first. Then we can match the exercises to your equipment.';
    }
    final refined = l10n.refinementText('k_$key');
    return refined == 'k_$key' ? l10n.planText('k_$key') : refined;
  }
}
