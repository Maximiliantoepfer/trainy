import 'package:flutter/widgets.dart';
import '../services/data_operation.dart';

String dataOperationMessage(BuildContext context, Object error) {
  final failure = DataOperationFailure.from('local', error);
  final de = Localizations.localeOf(context).languageCode == 'de';
  final message = switch (failure.code) {
    'active-workout' =>
      de
          ? 'Bitte beende und speichere zuerst dein Training.'
          : 'Finish and save your workout first.',
    'backup-changed' =>
      de
          ? 'Die Cloud-Daten wurden währenddessen geändert. Prüfe, ob ein anderes Gerät sichert, und versuche es erneut.'
          : 'Cloud data changed. Check for backups from other devices and try again.',
    'metadata-too-large' =>
      de
          ? 'Die Trainingsdaten oder Bilder sind zu groß für eine Sicherung. Die bisherige Sicherung bleibt erhalten.'
          : 'Training data or images exceed the backup limits. Your previous backup is unchanged.',
    'archive-too-large' =>
      de
          ? 'Die Sicherung ist zu groß. Versuche es ohne GPS- und Sensordaten.'
          : 'Backup too large. Try again without GPS and sensor data.',
    'operation-in-progress' =>
      de
          ? 'Eine Datenaktion läuft bereits. Bitte warte kurz.'
          : 'A data operation is already running. Please wait.',
    'unauthenticated' || 'requires-recent-login' || 'user-token-expired' =>
      de
          ? 'Bitte melde dich erneut an und wiederhole die Aktion.'
          : 'Please sign in again and retry.',
    'user-mismatch' =>
      de
          ? 'Bitte bestätige das aktuell angemeldete Google-Konto.'
          : 'Please confirm the Google account currently signed in.',
    'cancelled' || 'sign_in_canceled' =>
      de
          ? 'Bestätigung abgebrochen. Es wurde nichts gelöscht.'
          : 'Confirmation cancelled. Nothing was deleted.',
    'unauthorized' || 'permission-denied' =>
      de
          ? 'Keine Berechtigung für die Cloud-Daten. Bitte erneut anmelden; falls es bestehen bleibt, den Fehlercode melden.'
          : 'Cloud access was denied. Sign in again; if it persists, report the error code.',
    'network-request-failed' || 'retry-limit-exceeded' || 'timeout' =>
      de
          ? 'Die Verbindung ist unterbrochen. Bitte erneut versuchen; bereits erledigte Schritte werden berücksichtigt.'
          : 'The connection was interrupted. Please retry; completed steps are retained.',
    _ =>
      de
          ? 'Die Aktion konnte nicht abgeschlossen werden. Bitte erneut versuchen und bei wiederholtem Fehler diesen Code melden.'
          : 'The operation could not finish. Please retry and report this code if it persists.',
  };
  return '$message (${failure.stage}/${failure.code})';
}
