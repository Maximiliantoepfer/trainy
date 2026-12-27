import 'package:flutter/widgets.dart';
import 'l10n.dart';

extension CardioL10n on BuildContext {
  String session(String key) =>
      _session[key]![Localizations.localeOf(this).languageCode == 'de' ? 0 : 1];
  String recording(String key) => l10n.recordingText('k_$key');
  String forecast(String key) => l10n.forecastText('k_$key');
  String running(String key) => l10n.runningText('k_$key');
  String cardio(String key) =>
      ['goalReached', 'continueEasy', 'holdFinish'].contains(key)
          ? recording(key)
          : key == 'qualityScheduleConflict'
          ? forecast(key)
          : [
            'restrictedTraining',
            'walkPreparation',
            'hills',
            'routeBudget',
          ].contains(key)
          ? running(
            key == 'walkPreparation'
                ? 'walkPreparationWorkout'
                : key == 'hills'
                ? 'hillsWorkout'
                : key,
          )
          : ['notFaster', 'notSlower', 'effort'].contains(key)
          ? l10n.refinementText('k_$key')
          : l10n.cardioText('k_$key');
}

const _session = <String, List<String>>{
  'distanceNeedsTime': [
    'Für diesen Abschnitt fehlt eine Pace. Wähle im Workout eine Dauer oder gib eine eigene Pace an.',
    'This section has no pace. Edit the workout to set a duration or enter your own pace.',
  ],
  'routineAudio': ['Ansagen für die Übungen', 'Spoken exercise cues'],
  'listen': ['Hörprobe', 'Play sample'],
  'checkVoice': ['Offline-Stimme prüfen', 'Check offline voice'],
  'checkingVoice': ['Prüfe Stimme …', 'Checking voice…'],
  'voiceReady': [
    'Deutsche Offline-Stimme verfügbar',
    'English offline voice available',
  ],
  'voiceSetup': [
    'Für Ansagen wähle in Android eine deutsche Offline-Stimme.',
    'For spoken cues, select an English offline voice in Android.',
  ],
  'voiceManual': [
    'Suche in den Android-Einstellungen nach „Sprachausgabe“ und installiere die deutschen Sprachdaten.',
    'Search Android settings for “Text-to-speech” and install English voice data.',
  ],
  'silentStart': [
    'Du kannst auch ohne Ansagen starten.',
    'You can also start without spoken cues.',
  ],
  'installVoice': ['Stimme installieren', 'Install voice'],
  'recheckVoice': ['Erneut prüfen', 'Check again'],
  'gpsStart': ['Auf GPS warten', 'Wait for GPS'],
  'gpsHint': [
    'Der Countdown beginnt, sobald GPS bereit ist.',
    'The countdown starts when GPS is ready.',
  ],
  'startNow': ['Sofort nach Zeit starten', 'Start by time now'],
  'noFix': [
    'Ohne Signal zählt nur die Zeit. Strecke und Tempo werden ab dem ersten GPS-Signal erfasst.',
    'Until GPS is available, only time is recorded. Distance and pace start with the first fix.',
  ],
  'cancelStart': ['Start abbrechen', 'Cancel start'],
  'indoorPermission': [
    'Für Indoor-Training im Hintergrund benötigt Trainy Zugriff auf deine körperliche Aktivität.',
    'Trainy needs physical activity permission to record indoor workouts in the background.',
  ],
  'indoorHealth': [
    'Für Indoor-Training im Hintergrund benötigt Trainy die Erlaubnis, Trainings in Health zu sichern.',
    'Trainy needs permission to save workouts in Health to record indoor workouts in the background.',
  ],
  'autoPaused': ['Automatisch pausiert', 'Auto-paused'],
  'finishSave': ['Beenden und speichern', 'Finish and save'],
  'saving': ['Aufzeichnung wird gespeichert …', 'Saving recording…'],
  'saveFailed': [
    'Aufzeichnung noch nicht gespeichert',
    'Recording not saved yet',
  ],
  'goalMet': ['Trainingsziel erreicht', 'Workout goal reached'],
  'partial': ['Teilweise absolviert', 'Partially completed'],
  'phase': ['Abschnitt', 'Phase'],
  'work': ['Belastung', 'Work'],
  'extraRoutine': ['Optional', 'Optional'],
  'uncertainDistance': [
    'Strecke nicht zuverlässig erfasst',
    'Distance not reliably recorded',
  ],
  'extra': ['Zusatz', 'Extra'],
  'planCoverage': ['GPS im Planteil', 'Planned GPS coverage'],
  'plannedSteps': [
    'Planabschnitte vom Telefon',
    'Planned sections from the phone',
  ],
  'optional': ['Freiwillige Rückmeldung', 'Optional feedback'],
  'feedbackHint': [
    'Beantworte nur, was du einschätzen kannst. Die Erholung kannst du später im Verlauf ergänzen.',
    'Only answer what you know. You can add recovery later in your history.',
  ],
  'later': ['Erholung ergänzen', 'Add recovery'],
  'saveFeedback': ['Rückmeldung speichern', 'Save feedback'],
  'feedbackSaved': ['Rückmeldung gespeichert', 'Feedback saved'],
};
