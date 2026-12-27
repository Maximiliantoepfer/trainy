# Trainy prüfen und für Android freigeben

**Freigabe offen.** Der [Workflow](../.github/workflows/trainy.yml) baut eine isolierte Debug-APK und führt Tests aus. Er veröffentlicht keine App. Vor der ersten Auslieferung müssen Paket-ID, Signatur, Versionscode und Updatepfad geklärt sein.

## Änderungen integrieren

1. Den jeweiligen Arbeitszweig mit dem aktuellen `origin/main` vergleichen. [Sportprofile und Einzeltermine](trainy-update-v9.md) beschreibt die Abnahme ab dem Stand `ca7e6ed`. Der [Bestandsaufnahme](trainy-bestandsaufnahme.md) lag `codex/workout-flow-v7` bei `5e15fec` zugrunde. Die dort genannten Commit-Abstände sind eine Momentaufnahme.
2. Den abweichenden Übungskatalog aus `codex/exercise-tracking-translations` separat prüfen. Bei der Übernahme insbesondere Zusatzgewicht, deutsche Namen und bestehende Trainingshistorie testen.
3. Beide Jobs auf GitHub prüfen und die Geräteabnahme dokumentieren. Die Prüfungen starten bei Pull Requests und bei Pushes auf `codex/**` und `main`. Liegt `main` vollständig im geprüften Zweig, kann der getestete Commit per Fast-Forward integriert werden. Bei abweichender Historie die Unterschiede vorab im Pull Request prüfen.

## Automatische Prüfungen

Beide Jobs verwenden Flutter 3.29.2 und `flutter pub get --enforce-lockfile`. Das eingecheckte `pubspec.lock`, alle benötigten Assets und die Referenzbilder müssen im Pull Request enthalten sein.

- **Windows** führt `flutter analyze --no-pub` und `flutter test --no-pub --reporter expanded` aus. Die Bildvergleiche beruhen auf Windows und den Schriften aus dem Flutter-SDK. Abweichungen visuell prüfen. Referenzbilder nur bei beabsichtigten Änderungen auf derselben Plattform aktualisieren.
- **Ubuntu** nutzt Java 17, Android SDK 36, Build Tools 35.0.0 und NDK 27.0.12077973. Zuerst erzeugt `flutter build apk --debug --no-pub --dart-define=TRAINY_ISOLATED_ACCEPTANCE=true` die Abnahme-APK. Flutter ergänzt dabei die ignorierten Wrapper-Dateien und `android/local.properties`. Die Gradle-Version kommt aus `android/gradle/wrapper/gradle-wrapper.properties`. Nach der Prüfung der Paket-ID läuft `./gradlew :app:testDebugUnitTest` im Ordner `android`.

Die Jobs benötigen Netzwerkzugriff für SDKs und Abhängigkeiten. Ein lokaler Test belegt noch keinen erfolgreichen GitHub-Lauf. Die CI prüft weder eine Release-Signatur noch die App auf einem Gerät.

## Geräteabnahme

Nach dem ersten lokalen Flutter-Android-Build unter Windows im Projektordner ausführen. Die Integrationstests lassen ausschließlich einen explizit gewählten Emulator zu. Die Kennung an den laufenden Emulator anpassen.

```powershell
.\tool\build_android_acceptance.ps1
.\tool\test_android_integration.ps1 -DeviceId emulator-5554 -Test plan_onboarding_test
.\tool\test_android_integration.ps1 -DeviceId emulator-5554 -Test cardio_native_test
```

Für den zusätzlichen Sprachtest im Emulator beide Offline-Stimmen installieren und den Flugmodus einschalten. Dann `.\tool\test_android_integration.ps1 -DeviceId emulator-5554 -Test offline_coach_test` starten. Bei `COACH_START de` und `COACH_START en` jeweils den Bildschirm sperren und nach `COACH_DONE` wieder entsperren. Einen Testemulator mit bekanntem Entsperrverfahren verwenden. Jeweils Warm-up, zwei Belastungen mit einer Gehpause und Cool-down anhören. Der automatische Test prüft die Phasen und die Verfügbarkeit der Stimmen. Die tatsächliche Wiedergabe muss zusätzlich am Gerät oder anhand des Emulator-Tons überprüft werden.

Die manuelle Abnahme verwendet `build/app/outputs/acceptance/trainy-acceptance.apk` mit `com.example.trainy.acceptance`. Das Skript baut anschließend die normale Debug-APK erneut. Automatisierte Gerätetests verwenden `com.example.trainy.integration`. Beide isolierten Ziele behalten ihre Debug-Signatur.

- Onboarding für Kraft, Laufen und beides prüfen. Änderungen bestätigen und nach einem Kaltstart die tatsächlich startbare Einheit mit der Vorschau vergleichen. Konflikte, Terminverschiebung, Abbruch und Neustart mit ausgewählten Terminen durchspielen.
- GPS, Pause, Sperrbildschirm, Audioansagen, Bluetooth und TalkBack auf einem echten Android-Gerät prüfen. Für iOS die native Ausführung und VoiceOver separat abnehmen.

## Regulären Release vorbereiten

1. Die vorhandene ID `com.example.trainy` mit der bisherigen Verteilung und der Play Console abgleichen. Eine bereits verteilte App braucht einen kompatiblen Signaturpfad. Eine mit dem Debug-Schlüssel installierte App lässt sich mit einem anderen Schlüssel normalerweise nicht direkt aktualisieren. Vor jeder Neuinstallation die Daten sichern und den Migrationsweg mit Testdaten prüfen.
2. Den freigegebenen Upload-Schlüssel und das zugehörige Zertifikat verifizieren. Bei Play App Signing Upload-Schlüssel und App-Signaturschlüssel auseinanderhalten. Für den lokalen Build die folgenden Variablen aus einem geschützten Speicher nur im Build-Prozess bereitstellen. Schlüsseldateien außerhalb des Repositories halten und keine Werte in Logs schreiben.

| Variable | Bedeutung |
| --- | --- |
| `TRAINY_UPLOAD_STORE_FILE` | Pfad zum Keystore, vorzugsweise absolut, sonst relativ zu `android/` |
| `TRAINY_UPLOAD_STORE_PASSWORD` | Passwort des Keystores |
| `TRAINY_UPLOAD_KEY_ALIAS` | Alias des Upload-Schlüssels |
| `TRAINY_UPLOAD_KEY_PASSWORD` | Passwort des Upload-Schlüssels |

3. In `pubspec.yaml` einen höheren Build-Zähler als bei allen bisherigen Auslieferungen wählen. Die geltenden Ziel-SDK-Vorgaben vor dem Upload prüfen. Zum Erstellen des Bundles `flutter build appbundle --release` ohne Test-Flags ausführen. Bei fehlenden Angaben stoppt der reguläre Release-Build. Gradle prüft Datei und Zugangsdaten beim Signieren.
4. Den Fingerabdruck des Signaturzertifikats im Bundle mit dem des erwarteten Upload-Zertifikats vergleichen. Vor der allgemeinen Freigabe über den internen Testkanal ein Update über die bisher ausgelieferte Version prüfen. Anmeldung, Trainingshistorie, aktive Pläne und Kalender müssen erhalten bleiben.

Siehe [Android-App-Signierung](https://developer.android.com/studio/publish/app-signing) und [Flutter für Android veröffentlichen](https://docs.flutter.dev/deployment/android).
