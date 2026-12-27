import 'package:flutter/widgets.dart';
import '../services/data_operation.dart';

String dataOperationMessage(BuildContext context, Object error) {
  final failure = DataOperationFailure.from('local', error);
  final de = Localizations.localeOf(context).languageCode == 'de';
  // FlutterFire uses unprefixed codes on Android. Web can include the service.
  final code = failure.code.replaceFirst(RegExp(r'^(storage|auth)/'), '');
  if (code == 'offline') {
    return de
        ? 'Du bist offline. Für diese Aktion brauchst du Internet. Du kannst lokal weitertrainieren.'
        : 'You’re offline. This action needs an internet connection. You can keep training locally.';
  }
  final message = switch (code) {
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
    'archive-too-large' when failure.stage == 'restore' =>
      de
          ? 'Diese Sicherung ist zu groß für die Wiederherstellung.'
          : 'This backup is too large to restore.',
    'archive-too-large' =>
      de
          ? 'Die Sicherung ist zu groß. Versuche es ohne GPS- und Sensordaten.'
          : 'Backup too large. Try again without GPS and sensor data.',
    'operation-in-progress' =>
      de
          ? 'Eine Datenaktion läuft bereits. Bitte warte kurz.'
          : 'A data operation is already running. Please wait.',
    'unauthenticated' ||
    'requires-recent-login' ||
    'user-token-expired' ||
    'invalid-user-token' ||
    'sign_in_required' =>
      de
          ? 'Bitte melde dich erneut an und wiederhole die Aktion.'
          : 'Please sign in again and retry.',
    'user-mismatch' =>
      de
          ? 'Bitte bestätige das aktuell angemeldete Google-Konto.'
          : 'Please confirm the Google account currently signed in.',
    'sign_in_failed' ||
    'failed_to_recover_auth' ||
    'invalid-credential' ||
    'operation-not-allowed' ||
    'user-disabled' =>
      de
          ? 'Google-Anmeldung fehlgeschlagen. Prüfe dein Konto und versuche es erneut.'
          : 'Google sign-in failed. Check your account and try again.',
    'cancelled' || 'sign_in_canceled' =>
      de
          ? 'Bestätigung abgebrochen. Es wurde nichts gelöscht.'
          : 'Confirmation cancelled. Nothing was deleted.',
    'unauthorized' || 'permission-denied' =>
      de
          ? 'Zugriff auf den Cloud-Speicher verweigert. Prüfe dein Konto. Bleibt der Fehler bestehen, melde diesen Code.'
          : 'Cloud access was denied. Check your account. If the issue persists, report this code.',
    'bucket-not-found' ||
    'project-not-found' ||
    'no-default-bucket' ||
    'no-bucket' =>
      de
          ? 'Der Cloud-Speicher von Trainy ist nicht eingerichtet oder wurde nicht gefunden. Bitte melde diesen Code.'
          : 'Trainy’s cloud storage is not configured or could not be found. Please report this code.',
    'quota-exceeded' =>
      de
          ? 'Das Cloud-Kontingent ist erschöpft oder gesperrt. Bitte melde diesen Code.'
          : 'The cloud storage quota is exhausted or unavailable. Please report this code.',
    'object-not-found' =>
      de
          ? 'Die Sicherung ist nicht mehr vorhanden. Prüfe erneut, welche Sicherung verfügbar ist.'
          : 'The backup is no longer available. Check for a backup again.',
    'invalid-checksum' || 'invalid-archive' || 'server-file-wrong-size' =>
      de
          ? 'Die Sicherung ist beschädigt oder nicht kompatibel. Versuche die Wiederherstellung erneut.'
          : 'The backup is damaged or incompatible. Try restoring it again.',
    'timeout' || 'retry-limit-exceeded' =>
      de
          ? 'Die Cloud antwortet zu langsam. Prüfe deine Internetverbindung und versuche es erneut.'
          : 'The cloud took too long to respond. Check your internet connection and try again.',
    'network-request-failed' || 'network_error' || 'unavailable' =>
      de
          ? 'Verbindung fehlgeschlagen. Prüfe deine Internetverbindung und versuche es erneut.'
          : 'Could not connect. Check your internet connection and try again.',
    _ when failure.stage == 'sign-in' =>
      de
          ? 'Die Google-Anmeldung konnte nicht abgeschlossen werden. Bitte versuche es erneut.'
          : 'Google sign-in could not finish. Please try again.',
    _ =>
      de
          ? 'Die Aktion konnte nicht abgeschlossen werden. Bitte erneut versuchen und bei wiederholtem Fehler diesen Code melden.'
          : 'The operation could not finish. Please retry and report this code if it persists.',
  };
  return '$message (${failure.stage}/${failure.code})';
}
