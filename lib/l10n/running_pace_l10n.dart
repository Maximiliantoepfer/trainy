import 'package:flutter/widgets.dart';

extension RunningPaceL10n on BuildContext {
  String paceCopy(String key) =>
      _copy[key]![Localizations.localeOf(this).languageCode == 'de' ? 0 : 1];
}

const _copy = <String, List<String>>{
  'fiveKm': ['Deine 5-km-Zeit', 'Your 5 km time'],
  'optional': ['5-km-Zeit eintragen (optional)', 'Add a 5 km time (optional)'],
  'other': ['Deine Laufzeit', 'Your running time'],
  'unknown': [
    'Ohne Referenzzeit trainierst du nach Gefühl. Auch andere Strecken sind möglich.',
    'Without a reference time, train by feel. Other distances work too.',
  ],
  'normal': ['Trainingslauf', 'Training run'],
  'test': ['Bestzeit', 'Best effort'],
  'walk': ['Mit Gehpausen', 'With walk breaks'],
  'byEffort': ['Laufen und Gehen nach Gefühl', 'Run and walk by feel'],
  'noTarget': [
    'Nach Gefühl, ohne Tempovorgabe',
    'By feel, without a pace target',
  ],
  'outdated': [
    'Die Bestzeit ist für eine aktuelle Pace-Schätzung zu alt.',
    'This result is too old for a current pace estimate.',
  ],
  'easyEstimate': ['Locker · geschätzt', 'Easy · estimated'],
  'easyTest': ['Locker · aus Bestzeit', 'Easy · from best effort'],
  'easyHistory': [
    'Locker · aus Trainingsdaten',
    'Easy · from training history',
  ],
  'slower': ['oder langsamer', 'or slower'],
  'duration': ['Gelaufene Zeit', 'Recorded time'],
  'save': ['Im Laufprofil speichern', 'Save to running profile'],
  'remove': ['Referenzzeit entfernen', 'Remove reference time'],
  'invalidPace': [
    'Prüfe Strecke und Zeit. Für 30 Minuten und 15 Sekunden gib 30:15 ein.',
    'Check distance and time. For 30 minutes and 15 seconds, enter 30:15.',
  ],
  'newBlock': [
    'Dein Laufblock ist beendet. Die Vorschau zeigt neue Wochen ab deinem aktuellen Startdatum.',
    'Your running block has ended. The preview will show new weeks from your current start date.',
  ],
  'expiredTarget': [
    'Das bisherige Ziel liegt vor oder am Starttag. Wähle ein neues Datum oder plane ohne Zieldatum weiter.',
    'Your previous goal is on or before the start date. Pick a new date or continue without one.',
  ],
};
