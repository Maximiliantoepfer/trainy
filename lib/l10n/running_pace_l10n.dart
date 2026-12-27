import 'package:flutter/widgets.dart';

extension RunningPaceL10n on BuildContext {
  String paceSource(String source) => paceCopy('source-$source');
  String paceCopy(String key) =>
      _copy[key]![Localizations.localeOf(this).languageCode == 'de' ? 0 : 1];
}

const _copy = <String, List<String>>{
  'source-easyReported': ['Gesprächslauf', 'Conversational run'],
  'source-easyHistory': ['Trainingsdaten', 'Training history'],
  'source-manual': ['Eigene Vorgabe', 'Custom target'],
  'source-estimated': ['Geschätzt', 'Estimated'],
  'source-benchmark': ['Aus Testzeit geschätzt', 'Estimated from test'],
  'source-effort': ['Nach Gefühl', 'By effort'],
  'time5k': ['Zeit für 5 km', '5 km time'],
  'times': ['Deine Laufzeiten', 'Your running times'],
  'easyQuestion': ['Locker im Gesprächstempo', 'Easy conversational pace'],
  'bestQuestion': ['Wettkampf oder Test', 'Race or time trial'],
  'easyHint': [
    'Beim lockeren Lauf konntest du dich gut unterhalten.',
    'Use a relaxed run where you could talk comfortably.',
  ],
  'bestHint': [
    'Eine schnelle Zeit hilft bei Intervallen. Du brauchst keinen neuen Test.',
    'A recent hard effort helps us estimate interval targets. No new test needed.',
  ],
  'none': ['Weiß ich nicht', 'I don’t know'],
  'effortHelp': [
    'Ohne aktuelle Testzeit läufst du intensive Abschnitte nach Gefühl. Eine eigene Pace kannst du immer festlegen.',
    'Without a recent race or test, run hard sections by effort. You can always set your own pace.',
  ],
  'date': ['Laufdatum wählen', 'Choose run date'],
  'dateRequired': ['Wähle das Datum des Laufs.', 'Choose the date of the run.'],
  'distance': ['Strecke', 'Distance'],
  'different': ['Andere Strecke', 'Other distance'],
  'use5': ['5 km wählen', 'Use 5 km'],
  'stale': [
    'Älter als 90 Tage. Für neue Paces zählt nur ein aktueller Lauf.',
    'Over 90 days old. Only recent runs inform new targets.',
  ],
  'legacy': [
    'Bisheriger Trainingslauf. Wenn du dich dabei gut unterhalten konntest, ergänze das Datum.',
    'Previous training run. Add its date if you could talk comfortably throughout.',
  ],
  'compare': [
    'Prüfe die Zeiten. Umgerechnet ist dein Test nicht schneller als dein lockerer Lauf. Du kannst die Testzeit auch entfernen.',
    'Check both times. After adjusting for distance, your test is no faster than your easy run. You can also remove the test time.',
  ],
  'otherLegacy': [
    'Der Lauf mit Gehpausen bleibt ohne Tempovorgabe.',
    'The run with walk breaks has no pace target.',
  ],
  'easyReported': [
    'Locker · aus Gesprächslauf',
    'Easy · from conversational run',
  ],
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
