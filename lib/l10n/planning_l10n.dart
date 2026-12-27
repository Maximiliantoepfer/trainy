import 'package:flutter/widgets.dart';
import 'plan_l10n.dart';

/// Copy for the serial profile flow and shared training calendar.
extension PlanningL10n on BuildContext {
  String planning(String key) {
    final values = _copy[key];
    return values == null
        ? plan(key)
        : values[Localizations.localeOf(this).languageCode == 'de' ? 0 : 1];
  }
}

const _copy = <String, List<String>>{
  'previewPlan': ['Vorschau', 'Preview'],
  'activatePlan': ['Plan aktivieren', 'Activate plan'],
  'draftSaved': ['Entwurf gesichert', 'Draft saved'],
  'discardPlanDraft': ['Entwurf verwerfen', 'Discard draft'],
  'currentState': ['Aktueller Stand', 'Current ability'],
  'myGoal': ['Mein Ziel', 'My goal'],
  'planSchedule': ['Zeit und Trainingstage', 'Time and training days'],
  'profilesInPreview': ['Mit dem Plan übernehmen', 'Apply with this plan'],
  'editOne': ['Für diesen Termin übernehmen', 'Apply to this session'],
  'draftApply': ['Zur Vorschau hinzufügen', 'Add to preview'],
  'applySession': ['In Vorschau übernehmen', 'Apply to preview'],
  'activateSaved': ['Gespeicherten Plan aktivieren?', 'Activate saved plan?'],
  'profile': ['Profil', 'Profile'],
  'fromTemplate': ['Vorlage', 'Template'],
  'inActivePlan': ['Im aktuellen Plan', 'In current plan'],
  'managePlaces': ['Trainingsorte bearbeiten', 'Edit training locations'],
  'addPlace': ['Trainingsort einrichten', 'Set up training location'],
  'location': ['Trainingsort', 'Training location'],
  'homeHelp': [
    'Wähle einen Wochentag, um deine Einheiten zu sehen. Hier kannst du ein Training starten, den Plan öffnen oder frei trainieren.',
    'Select a day to see your sessions. Start a workout, open your plan or train freely from here.',
  ],
  'calendarHelp': [
    'Wechsle mit den Pfeilen die Woche oder tippe auf den Monat, um ein Datum zu wählen. Im Menü einer Einheit kannst du sie verschieben oder tauschen. Über „Plan anpassen“ änderst du deine Ziele oder beginnst neu.',
    'Use the arrows to change weeks or tap the month to pick a day. Open a session menu to move or swap it. Use “Adjust plan” to change your goals or start over.',
  ],
  'libraryHelp': [
    'Suche unter „Workouts“ nach eigenen Trainings und Vorlagen. Unter „Übungen“ findest du einzelne Übungen, Laufbausteine und Filter für deine Ausstattung.',
    'Search your saved workouts and templates under Workouts. Open Exercises for individual movements, running blocks and equipment filters.',
  ],
  'assignmentHelp': [
    'Wähle ein gespeichertes Workout oder erstelle ein neues für diesen Termin.',
    'Choose a saved workout or create one for this session.',
  ],
  'searchWorkouts': [
    'Workouts und Vorlagen suchen',
    'Search workouts and templates',
  ],
  'clearSearch': ['Suche löschen', 'Clear search'],
  'shortCardio': ['Ausdauer', 'Cardio'],
  'noResults': [
    'Keine Treffer für diese Auswahl.',
    'No matches for this selection.',
  ],
  'resetSearch': ['Suche zurücksetzen', 'Reset search'],
  'planEnded': [
    'Dein Trainingsplan ist beendet',
    'Your training plan has ended',
  ],
  'runsEnded': [
    'Deine geplanten Läufe sind vorbei',
    'Your running schedule has ended',
  ],
  'planNext': ['Nächste Wochen planen', 'Plan the next weeks'],
  'showToday': ['Zur aktuellen Woche', 'Go to this week'],
  'refreshPreview': ['Vorschau aktualisieren', 'Refresh preview'],
  'freeSession': ['Frei trainieren', 'Train freely'],
  'welcomePlan': ['Willkommen bei Trainy', 'Welcome to Trainy'],
  'removedSport': [
    'Die regulären Einheiten entfallen ab dem Stichtag. Deine bisherigen Trainings bleiben erhalten.',
    'Regular sessions end on the selected date. Your training history is preserved.',
  ],
  'invalidPlanRange': [
    'Wähle ein Enddatum ab dem ersten Trainingstag.',
    'Choose an end date on or after the first training day.',
  ],
  'strengthBaseline': [
    'Nach einer Pause oder Training außerhalb von Trainy kannst du dein Kraftniveau und deine Ausstattung neu angeben.',
    'After time off or training elsewhere, review your strength level and equipment.',
  ],
  'localTraining': [
    'Kraft, Laufen oder beides. Du kannst direkt ohne Konto starten.',
    'Strength, running or both. Get started without an account.',
  ],
  'restoreCloud': ['Sicherung wiederherstellen', 'Restore backup'],
  'backupUnavailable': [
    'Sicherung derzeit nicht erreichbar. Prüfe Verbindung und Anmeldung. Deine lokalen Daten bleiben erhalten.',
    'Backup unavailable. Check your connection and account. Your local data is unchanged.',
  ],
  'backupMissing': [
    'Für dieses Konto wurde keine Sicherung gefunden.',
    'No backup was found for this account.',
  ],
  'backupOff': ['Automatische Sicherung ist aus.', 'Automatic backup is off.'],
  'finishFirst': [
    'Beende zuerst das laufende Training.',
    'Finish your active workout first.',
  ],
  'planTab': ['Plan', 'Plan'],
  'moveOne': ['Nur diesen Termin verschieben', 'Move only this session'],
  'seriesFrom': ['Serie ab hier ändern', 'Change series from here'],
  'planActions': ['Termin bearbeiten', 'Edit session'],
  'addAlongside': ['Zusätzlich einplanen', 'Schedule alongside'],
  'swapWith': ['Tauschen mit', 'Swap with'],
  'moveConflict': [
    'An diesem Tag trainierst du bereits. Prüfe Zeit und Erholung.',
    'You already train on this day. Check time and recovery.',
  ],
  'noSeries': [
    'Die Serie passt nicht vollständig in den Plan. Verschiebe nur diesen Termin.',
    'The series does not fit in the plan. Move only this session.',
  ],
  'pinGraph': ['Diagramm anheften', 'Pin chart'],
  'unpinGraph': ['Diagramm lösen', 'Unpin chart'],
  'emptyProgressHint': [
    'Deine Läufe und Krafttrainings erscheinen hier, sobald du sie speicherst.',
    'Your runs and strength workouts will appear here as soon as you save them.',
  ],
  'partialRun': ['Teilweise absolviert', 'Partially completed'],
  'seeNext': ['Nächste Einheit', 'Next session'],
  'firstWeek': ['Zur ersten Woche', 'Back to first week'],
  'changeProgram': ['Plan anpassen', 'Adjust plan'],
  'bothSports': ['Gesamte Woche', 'Whole week'],
  'allSports': ['Alle', 'All'],
  'otherSession': ['Weitere Einheit', 'Another session'],
  'weekAvailability': ['Wann hast du Zeit?', 'When are you available?'],
  'sessionsWeekly': ['Einheiten pro Woche', 'Sessions per week'],
  'dailyLimit': ['Zeit pro Trainingstag', 'Time per training day'],
  'sessionLength': ['Pro Einheit', 'Per session'],
  'generatePlan': ['Vorschlag', 'Suggested'],
  'planManually': ['Selbst planen', 'Plan manually'],
  'manualRuns': ['Einzelne Läufe', 'Individual runs'],
  'timeTooLong': [
    'Wähle eine kürzere Einheit oder passe die Zeit in „Gesamte Woche“ an.',
    'Choose a shorter session or adjust the time in the weekly plan.',
  ],
  'choosePlanningMode': [
    'Wie möchtest du planen?',
    'How would you like to plan?',
  ],
  'profileSaved': ['Profil gespeichert', 'Profile saved'],
  'reviewPlan': ['Plan prüfen', 'Review plan'],
  'draftOutdated': [
    'Dein Plan oder Profil hat sich geändert. Wir gleichen deine Eingaben mit den aktuellen Terminen ab. Bei Konflikten bleiben die neueren Daten erhalten. Prüfe danach die neue Vorschau.',
    'Your plan or profile changed. We’ll compare your entries with the current schedule and keep the latest data where they conflict. Review the new preview before applying.',
  ],
  'editCurrentPlan': ['Aktuellen Stand öffnen', 'Open latest version'],
  'reviewDraft': ['Entwurf abgleichen', 'Review draft'],
  'mixByLocation': [
    'Je nach Trainingsort überschreitest du dein Tageslimit. Wähle zum Start eine kürzere Variante.',
    'Some locations exceed your daily time limit. Choose a shorter option when starting your workout.',
  ],
  'keepShortOption': [
    'Beide Termine behalten und kürzer trainieren',
    'Keep both sessions and choose a shorter workout',
  ],
  'mixTooLong': [
    'Das Tageslimit wird überschritten.',
    'This exceeds your daily time limit.',
  ],
  'mixHeavy': [
    'Laufen und schweres Beintraining fallen auf denselben Tag.',
    'A run and a heavy leg workout fall on the same day.',
  ],
  'checkSession': ['Termine prüfen', 'Review sessions'],
  'reviewChoices': ['Auswahl ändern', 'Change selection'],
  'pickMoveDate': ['Datum wählen', 'Pick a date'],
  'keepBothFixed': ['Feste Termine beibehalten', 'Keep fixed sessions'],
  'resolveMix': [
    'Verschiebe eine Einheit oder ändere deine Auswahl im vorherigen Schritt.',
    'Move one session or review your choices in the previous step.',
  ],
  'addRun': ['Lauf hinzufügen', 'Add run'],
  'addRunFirst': [
    'Füge einen Lauf hinzu oder wähle einen festen Lauftermin zur Übernahme aus.',
    'Add a run or keep an existing running appointment.',
  ],
  'fixedRunDay': [
    'Für diesen Zeitraum ist keiner deiner Lauftage verfügbar. Ändere die Tage oder das Planende.',
    'No running day is available in this period. Change your days or the end date.',
  ],
  'weekConflict': ['Welche Woche passt besser?', 'Which week works better?'],
  'weekConflictHint': [
    'Deine Wünsche überschneiden sich. Wähle eine Kombination, die in deine Woche passt.',
    'Your choices overlap. Pick an option that fits your week.',
  ],
  'recommendedWeek': ['Empfohlen', 'Recommended'],
  'doubleDay': ['Beide Sportarten am', 'Both sports on'],
  'lessTraining': [
    'Weniger Einheiten, mehr Erholung',
    'Fewer sessions, more recovery',
  ],
  'noWeekFits': [
    'Passe die Tage, Dauer oder Häufigkeit an. Die Einheiten passen noch nicht in deine Woche.',
    'Adjust days, duration or frequency. These sessions do not yet fit your week.',
  ],
  'stalePlan': [
    'Der Plan hat sich geändert. Öffne die Bearbeitung erneut und prüfe die Änderungen.',
    'The plan changed. Reopen the editor and review your changes.',
  ],
  'savedReload': [
    'Dein Plan ist gespeichert. Die Ansicht konnte nicht aktualisiert werden.',
    'Your plan is saved. The view could not be refreshed.',
  ],
  'saveAndClose': ['Entwurf sichern und schließen', 'Save draft and close'],
  'applyChanges': ['Änderungen übernehmen', 'Apply changes'],
  'effectiveFrom': ['Ändern ab', 'Change from'],
  'currentWeekPlan': ['Deine Woche', 'Your week'],
  'newProgram': ['Neu beginnen', 'Start over'],
  'resumeProgram': ['Entwurf fortsetzen', 'Resume draft'],
  'carryOver': [
    'Welche Termine möchtest du übernehmen?',
    'Which sessions would you like to keep?',
  ],
  'carryHint': [
    'Die Auswahl bleibt fest im Kalender. Deine bisherigen Trainings und eigenen Workouts bleiben erhalten.',
    'Selected sessions stay on the calendar. Your history and saved workouts are always kept.',
  ],
  'allEntries': ['Alle auswählen', 'Select all'],
  'noneEntries': ['Keine übernehmen', 'Keep none'],
  'keepConflict': [
    'Prüfe den Zeitraum und die Sportart der gewählten Termine.',
    'Check the date range and sport of the selected sessions.',
  ],
  'protectedEntries': ['Geschützte Einheiten', 'Protected sessions'],
  'samePlan': ['Dein Plan passt bereits.', 'Your plan already fits.'],
  'previousWeekPlan': ['Bisher', 'Before'],
  'reviewPause': [
    'Hast du pausiert oder anderswo weitertrainiert?',
    'Did you take a break or train elsewhere?',
  ],
  'updateBaseline': ['Trainingsstand aktualisieren', 'Update current level'],
  'inputgoal': ['Ziel', 'Goal'],
  'inputcomplaints': ['Beschwerden', 'Discomfort'],
  'inputlevel': ['Deine Selbsteinschätzung', 'Your self-assessment'],
  'recommendedRunningLevel': [
    'Empfohlenes Startniveau',
    'Suggested starting level',
  ],
  'inputexperience': ['Erfahrung', 'Experience'],
  'inputcontinuous': ['Locker durchlaufen', 'Comfortable running'],
  'inputfrequency': ['Jüngste Laufhäufigkeit', 'Recent running frequency'],
  'inputvolume': ['Wochenumfang', 'Weekly volume'],
  'inputlongest': ['Längster jüngster Lauf', 'Recent longest run'],
  'inputdesiredDays': ['Einheiten pro Woche', 'Sessions per week'],
  'inputavailableDays': ['Verfügbare Tage', 'Available days'],
  'inputminutesPerSession': ['Zeit pro Einheit', 'Time per session'],
  'inputcustomDayBudgets': ['Zeit je Tag', 'Time by day'],
  'inputhardTrainingDays': ['Weitere Belastungen', 'Other demanding training'],
  'inputreference': ['Referenzzeit', 'Reference time'],
  'inputrestPulse': ['Ruhepuls', 'Resting heart rate'],
  'inputmaxPulse': ['Maximalpuls', 'Maximum heart rate'],
  'inputzoneMethod': ['Pulszonen', 'Heart-rate zones'],
  'inputroutes': ['Lieblingsstrecken', 'Favorite routes'],
  'months': ['Monate', 'months'],
  'restDay': ['Ruhetag', 'Rest day'],
  'runningProfile': ['Laufprofil', 'Running profile'],
  'strengthProfile': ['Kraftprofil', 'Strength profile'],
  'paceLimit': ['Nicht schneller als', 'No faster than'],
  'referenceOtherQuestion': [
    'Wie lange brauchst du für diese Strecke?',
    'How long does this distance take you?',
  ],
  'advancedReason': [
    'Deine bestätigte Laufpraxis erlaubt gezielte Reize mit überwiegend lockeren Einheiten.',
    'Your established training supports targeted sessions alongside mostly easy running.',
  ],
  'chooseTraining': [
    'Was möchtest du in deinen Trainingsplan aufnehmen?',
    'What would you like in your training plan?',
  ],
  'answerRequired': ['Bitte wähle eine Antwort.', 'Please choose an answer.'],
  'profileRequired': [
    'Vervollständige zuerst dein Sportprofil.',
    'Complete your sport profile first.',
  ],
  'confirmProfile': ['Profil bestätigen', 'Confirm profile'],
  'experienceQuestion': [
    'Seit wann läufst du regelmäßig?',
    'How long have you been running regularly?',
  ],
  'newRunner': ['Ich fange gerade an', 'I am just starting'],
  'twoMonths': ['Weniger als 6 Monate', 'Less than 6 months'],
  'sixMonths': ['6 Monate bis 2 Jahre', '6 months to 2 years'],
  'twoYears': ['Mindestens 2 Jahre', 'At least 2 years'],
  'returning': [
    'Wiedereinstieg nach langer Pause',
    'Returning after a long break',
  ],
  'continuousQuestion': [
    'Wie lange kannst du locker am Stück laufen?',
    'How long can you run comfortably without stopping?',
  ],
  'continuousHelp': [
    'Ohne Gehpausen, in einem Tempo, in dem du dich unterhalten kannst. Auch 0 ist möglich.',
    'Without walking, at a pace where you can hold a conversation. Zero is fine.',
  ],
  'frequencyQuestion': [
    'Wie oft bist du zuletzt pro Woche gelaufen?',
    'How often have you been running each week?',
  ],
  'volumeQuestion': [
    'Wie viel bist du zuletzt pro Woche gelaufen?',
    'How far have you been running each week?',
  ],
  'volumeHelp': [
    'Grob geschätzt genügt. Gemeint ist dein bisheriger Umfang, nicht dein Ziel.',
    'An estimate is enough. This is your recent training, not your goal.',
  ],
  'volume0': ['Noch nicht regelmäßig', 'Not regularly yet'],
  'volume5': ['Unter 10 km', 'Under 10 km'],
  'volume15': ['10–19 km', '10–19 km'],
  'volume30': ['20–39 km', '20–39 km'],
  'volume50': ['40–59 km', '40–59 km'],
  'volume70': ['60 km oder mehr', '60 km or more'],
  'referenceQuestion': [
    'Wie lange brauchst du für 5 km?',
    'How long does 5 km take you?',
  ],
  'referenceHelp': [
    'Minuten reichen, z. B. 45 oder 45:30. Gehpausen zählen mit.',
    'Enter minutes, e.g. 45 or 45:30. Include walking breaks.',
  ],
  'otherDistance': ['Andere Strecke', 'Different distance'],
  'referenceKindQuestion': [
    'Was beschreibt diese Zeit?',
    'What kind of effort was this?',
  ],
  'normalReference': ['Normaler Trainingslauf', 'Normal training run'],
  'walkReference': ['Lauf mit Gehpausen', 'Run with walking breaks'],
  'maximalReference': ['Schnellstmöglicher Lauf', 'Best possible effort'],
  'estimatedHelp': [
    'Tempo-Orientierung, keine Wettkampfprognose. Locker bedeutet: entspannt sprechen können.',
    'Pace guidance, not a race prediction. Easy means you can talk comfortably.',
  ],
  'longestQuestion': [
    'Dein längster Lauf in den letzten vier Wochen?',
    'Your longest run in the last four weeks?',
  ],
  'longestHelp': [
    'Optional. Damit steigern wir den längeren Lauf nicht allein anhand deiner Geschwindigkeit.',
    'Optional. This keeps long runs based on recent training, not just speed.',
  ],
  'restPulseQuestion': [
    'Kennst du deinen Ruhepuls?',
    'Do you know your resting heart rate?',
  ],
  'maxPulseQuestion': [
    'Kennst du deinen Maximalpuls?',
    'Do you know your maximum heart rate?',
  ],
  'pulseOptional': [
    'Optional · leer lassen, wenn unbekannt.',
    'Optional · leave empty if unknown.',
  ],
  'profileReview': ['Dein Laufprofil', 'Your running profile'],
  'baseReason': [
    'Wir beginnen locker, damit sich auch Sehnen und Gelenke schrittweise an die Belastung gewöhnen können.',
    'We start gently so tendons and joints can gradually adapt to running.',
  ],
  'beginnerReason': [
    'Du kannst bereits durchlaufen. Dein Plan enthält von Anfang an leichte Abwechslung.',
    'You can already run continuously. Your plan includes gentle variety from the start.',
  ],
  'levelMismatch': [
    'Deine Angaben passen noch nicht zum gewählten Level. Prüfe Erfahrung, durchlaufbare Zeit und bisherigen Umfang.',
    'Your answers do not yet match the selected level. Check experience, continuous running time and recent training.',
  ],
  'useSuggestedLevel': ['Passendes Level verwenden', 'Use suggested level'],
  'trainingPlace': ['Wo trainierst du?', 'Where do you train?'],
  'equipmentQuestion': [
    'Welche Geräte stehen dir zur Verfügung?',
    'What equipment is available?',
  ],
  'homeSuggestion': [
    'Vorschlag · bitte bestätigen',
    'Suggested · please confirm',
  ],
  'equipmentConfirm': ['Geräte bestätigen', 'Confirm equipment'],
  'strengthOverlap': [
    'Ähnlicher Kraftfokus am selben Tag. Prüfe, ob du beide Einheiten möchtest.',
    'Similar strength focus on the same day. Check whether you want both sessions.',
  ],
  'weekTitle': ['Woche', 'Week'],
  'currentWeek': ['Diese Woche', 'This week'],
  'startStreak': ['Starte deine Serie', 'Start your streak'],
  'streakSuffix': ['Trainingstage in Folge', 'training days in a row'],
  'previousWeek': ['Vorherige Woche', 'Previous week'],
  'nextWeek': ['Nächste Woche', 'Next week'],
  'moreWeeks': ['Weitere Wochen', 'More weeks'],
  'earlierWeeks': ['Frühere Wochen', 'Earlier weeks'],
  'profiles': ['Sportprofile', 'Sport profiles'],
  'historySuggestion': [
    'Aus deinem Verlauf vorgeschlagen',
    'Suggested from your history',
  ],
  'normalDurationError': [
    'Gib eine Zeit über 0 ein, z. B. 45 oder 45:30.',
    'Enter a time above 0, e.g. 45 or 45:30.',
  ],
  'nonNegativeError': [
    'Gib eine ganze Zahl ab 0 ein.',
    'Enter a whole number of 0 or more.',
  ],
  'bestOptional': ['Zusätzliche Bestzeit', 'Additional best effort'],
};
