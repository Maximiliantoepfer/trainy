import 'package:flutter/widgets.dart';

extension RunningEditorL10n on BuildContext {
  String runEdit(String key) =>
      _labels[key]![Localizations.localeOf(this).languageCode == 'de' ? 0 : 1];
}

const _labels = <String, List<String>>{
  'new': ['Neuer Lauf', 'New run'],
  'newStep': ['Neuer Abschnitt', 'New section'],
  'add': ['Lauf hinzufügen', 'Add a run'],
  'saveWorkout': ['Workout speichern', 'Save workout'],
  'saveAsWorkout': ['Als eigenes Workout speichern', 'Save as my workout'],
  'apply': ['Abschnitt übernehmen', 'Apply section'],
  'applyPace': ['Pace übernehmen', 'Apply pace'],
  'pace': ['Pace ändern', 'Edit pace'],
  'single': ['Zielpace', 'Target pace'],
  'range': ['Pace-Bereich', 'Pace range'],
  'cap': ['Nicht schneller als', 'No faster than'],
  'floor': ['Nicht langsamer als', 'No slower than'],
  'fast': ['Schnellste Pace', 'Fastest pace'],
  'slow': ['Langsamste Pace', 'Slowest pace'],
  'invalidPace': [
    'Gib Minuten und Sekunden ein, z. B. 5:30.',
    'Enter minutes and seconds, e.g. 5:30.',
  ],
  'invalidRange': [
    'Die schnellere Pace steht zuerst, z. B. 5:00 bis 5:30.',
    'Enter the faster pace first, e.g. 5:00 to 5:30.',
  ],
  'nameNeeded': ['Gib einen Namen ein.', 'Enter a name.'],
  'stepNeeded': ['Füge einen Abschnitt hinzu.', 'Add a section.'],
  'newBlock': ['Neuer Baustein', 'New block'],
  'saveBlock': ['Baustein speichern', 'Save block'],
  'addBlock': ['Aus Bausteinen wählen', 'Choose a saved block'],
  'insert': ['In Workout einfügen', 'Add to workout'],
  'saved': ['Baustein gespeichert', 'Block saved'],
  'deleteBlock': [
    'Baustein löschen? Eingefügte Kopien bleiben erhalten.',
    'Delete this block? Copies in workouts will stay in place.',
  ],
  'detachRoute': [
    'Die Abschnitte ändern sich. Soll die feste Gesamtstrecke entfallen?',
    'The sections have changed. Remove the fixed total distance?',
  ],
  'detach': ['Ohne Streckenziel fortfahren', 'Continue without route target'],
  'voiceOff': [
    'Aktiviere die Ansagen im Profil für eine Hörprobe.',
    'Turn on spoken cues in your profile to play a sample.',
  ],
  'voiceBusy': [
    'Die Hörprobe ist während einer Aufzeichnung pausiert.',
    'Samples are paused during a recording.',
  ],
};
