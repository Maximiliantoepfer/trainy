# Trainy – Fitness & Workout Tracker

Eine native Flutter-App für Android und iOS zum Erstellen, Durchführen und Auswerten von Krafttraining und Läufen. Offline-first, mit optionalem Cloud-Backup über Firebase.

---

## Features

- **Workout-Management** – Workouts erstellen, Übungen per Drag & Drop sortieren
- **Direkte Einrichtung** – kompakter Drei-Schritt-Assistent mit Profilerstellung und eigenen Übungen direkt aus der Auswahl
- **Live-Session** – Timer und lokales Set-by-Set-Autosave mit Wiederherstellung nach einem Prozessabbruch
- **Übungsbibliothek** – 904 mitgelieferte Offline-Übungen, eigene Übungen, gemeinsame Suche und Ziel-/Profil-/Quellenfilter
- **Fortschritts-Auswertung** – Charts, Wochenziel, Trainingskalender, Session-Details
- **Cloud-Backup** – Google Sign-In → geprüftes v2-ZIP in Firebase Storage
- **Individuelles Theme** – Light/Dark/System + freie Akzentfarbenauswahl

---

## Tech-Stack

| Bereich | Technologie |
|---|---|
| Framework | Flutter 3 / Dart 3.7+ |
| Design System | Material 3 |
| State Management | Provider 6 (ChangeNotifier) |
| Lokale Datenbank | SQLite via sqflite |
| Cloud | Firebase Auth + Firebase Storage |
| Charts | Flutter CustomPainter |
| Sonstiges | shared_preferences, flutter_colorpicker, intl |

---

## Architektur

Trainy speichert Trainingsdaten in `trainy_v2.db`. Die UI nutzt Provider,
die ihre Daten aus Repositories und lokalen Diensten beziehen.

```
┌─────────────────────────────────────┐
│           Screens & Widgets         │  ← UI-Schicht (StatelessWidget / Consumer)
└──────────────┬──────────────────────┘
               │ context.watch / context.read
┌──────────────▼──────────────────────┐
│         Provider-Schicht            │  ← State & Business Logic (ChangeNotifier)
│  Exercise · Workout · Progress      │
│  ActiveWorkout · CloudSync · Theme  │
└──────────────┬──────────────────────┘
               │ async/await
┌──────────────▼──────────────────────┐
│       Repository-/Service-Schicht   │  ← Transaktionen & Persistence
│ Exercise · Workout · Activity       │
│ TrainingProgram · Database · Backup │
└──────────────┬──────────────────────┘
               │
┌──────────────▼──────────────────────┐
│ SQLite (trainy_v2.db) ←→ Firebase   │  ← Persistenz
└─────────────────────────────────────┘
```

**Ziel-Pattern:** Models → Repositories → Providers → Screens/Widgets

### Datenfluss

1. App-Start: Der Lifecycle-Koordinator prüft Datenepoche und Integrität
2. UI reagiert reaktiv via `Consumer<T>` / `context.watch<T>()`
3. Neue Schreiboperationen laufen transaktional über Repositories nach SQLite
4. Optional: CloudSyncProvider sichert einen lokalen Stand als versioniertes ZIP in Firebase Storage

SQLite ist dabei stets die operative Quelle. Die Cloud wird niemals zum
Starten eines Workouts, Speichern eines Satzes oder Anzeigen lokaler Daten
benötigt.

---

## Projektstruktur

```
lib/
├── main.dart                               # App-Bootstrap, Firebase-Init, MultiProvider
├── firebase_options.dart                   # Auto-generiert (FlutterFire CLI)
│
├── models/
│   ├── exercise.dart                       # Übung (Tracking-Flags, Default/Last-Values, Einheiten)
│   ├── workout.dart                        # Workout-Template (Name, geordnete Exercise-IDs)
│   └── workout_entry.dart                  # Aufgezeichnete Session (Metriken als JSON-Map)
│
├── providers/                              # State Management (ChangeNotifier)
│   ├── exercise_provider.dart              # Exercise CRUD & Cache
│   ├── workout_provider.dart               # Workout CRUD & Cache
│   ├── progress_provider.dart              # Fortschritt, Wochenziel, Aggregation
│   ├── active_workout_provider.dart        # Laufende Session (In-Memory + Ticker-Timer)
│   ├── cloud_sync_provider.dart            # Firebase Auth, Backup/Restore
│   ├── theme_provider.dart                 # ThemeMode + Akzentfarbe (SharedPreferences)
│   └── locale_provider.dart               # Sprachauswahl (SharedPreferences)
│
├── repositories/                           # Fachliche Transaktionen auf Datenepoche 2
│   ├── training_profile_repository.dart    # Trainingsorte und Ausrüstung
│   ├── workout_planning_repository.dart    # Workout-Vorlagen, Varianten und Übungen
│   ├── training_program_repository.dart    # Aktiver Plan, Entwürfe und Termine
│   ├── cardio_repository.dart              # Läufe, Aufzeichnungen und Laufprofil
│   └── activity_repository.dart            # Sessions, Efforts und typisierte Messwerte
│
├── screens/
│   ├── plan_home_screen.dart               # Heute und Wochenübersicht
│   ├── training_plan_screen.dart           # Trainingskalender
│   ├── training_plan_setup_screen.dart     # Plan erstellen und anpassen
│   ├── training_library_screen.dart        # Workouts und Übungen
│   ├── exercise_screen.dart                # Übungsbibliothek mit Suche
│   ├── workout_detail_screen.dart          # Workout-Details und Editor
│   ├── workout_run_screen.dart             # Live-Session: Timer, Set-Eingabe
│   ├── workout_entry_detail_screen.dart    # Session-Detailansicht
│   ├── progress_screen.dart                # Fortschritts-Übersicht & Charts
│   └── settings_screen.dart               # Einstellungen, Theme, Cloud-Sync
│
├── widgets/
│   ├── onboarding_gate.dart                # Onboarding-Flow / Auth-Gate
│   ├── active_workout_banner.dart          # Schwebender Banner für laufende Session
│   ├── week_activity_card.dart             # Wochenübersicht
│   ├── trainings_calendar.dart             # Kalenderansicht
│   ├── weekly_activity_chart.dart          # Wöchentlicher Aktivitäts-Balkendiagramm
│   ├── filtered_exercise_progress_chart.dart # Übungs-Fortschritts-Liniendiagramm (Custom Painter)
│   └── page_heading.dart                   # Seitentitel und Info
│
├── services/
│   ├── app_database.dart                   # Verbindung, FK- und Integritätsprüfung
│   ├── database_schema_v2.dart             # Kanonisches Epoch-2-Schema
│   ├── data_lifecycle_coordinator.dart      # Start, Wiederherstellung und lokale Löschung
│   ├── exercise_database.dart              # Exercise CRUD
│   ├── workout_entry_database.dart         # Session-Einträge CRUD
│   ├── settings_database.dart              # User-Settings Persistence
│   └── local_backup_service.dart           # Geprüftes, versioniertes ZIP-Backup
│
├── navigation/
│   └── main_navigation.dart               # Bottom Nav (4 Tabs, PageView-basiert)
│
├── themes/
│   └── app_theme.dart                     # Material 3 Theme (Light & Dark)
│
└── utils/
    ├── duration_utils.dart                 # Dauer-Formatierung
    └── utils.dart                          # Allgemeine Hilfsfunktionen
```

---

## Datenbank-Schema (Datenepoche 2)

SQLite verwendet Schema 13 innerhalb der Datenepoche 2. Die Schemaversion
steht in [DatabaseSchemaV2](lib/services/database_schema_v2.dart). Der
[Backup-Service](lib/services/local_backup_service.dart) prüft beim Import
zusätzlich die zugehörige Revision. ZIP-Format, Datenepoche und SQLite-Schema
werden unabhängig voneinander versioniert.

### Tabellen

| Gruppe | Zentrale Tabellen | Zweck |
|---|---|---|
| Referenzen | `app_meta`, `tag_definitions`, `metric_definitions` | Epoch-/Schema-Metadaten und stabile Codes |
| Übungen | `exercises`, `exercise_items`, `exercise_tags`, `exercise_images` | Editierbare Übungsdaten, Referenzen in Trainingsplänen und eigene Bilder |
| Profile | `training_profiles_v2`, `training_profile_equipment` | Normalisierte verfügbare Ausstattung |
| Workouts | `workout_templates`, `workout_variants_v2`, `workout_groups_v2`, `workout_slots_v2` | Dauerhafte Vorlagen und Profil-/Variantenlogik |
| Pläne | `training_plans`, `training_programs`, `active_training_plan`, `setup_drafts` | Trainingsprogramme, aktiver Plan und Entwürfe |
| Aktivitäten | `activity_sessions`, `activity_items`, `activity_efforts`, `activity_metric_values` | Unveränderliche Ausführungssnapshots und typisierte Messwerte |
| Integration | `health_record_links` | Stabile Verweise für spätere Health-Connect-/HealthKit-Synchronisierung |
| Deduplizierung | `duplicate_suggestions`, `exercise_redirects` | Persistente Vorschläge und reversible Weiterleitungen |

### Welche Daten werden noch gebraucht?

- `workout_templates` und die zugehörigen Varianten, Gruppen und Slots sind die
  einzige Quelle für Kraft-Workouts. `workout_entries.workoutId` verweist direkt
  auf `workout_templates.id`. Übungen in Plänen und im Verlauf teilen sich denselben Textschlüssel.
- `exercises` enthält die editierbaren Übungsdaten, darunter Einheiten und letzte
  Werte. `exercise_items` verknüpft diese Übungen mit dem Trainingsplan.
- `activity_sessions` und die zugehörigen Detailtabellen speichern die ausgeführte
  Einheit. `workout_entries` enthält die bearbeitbaren Kraftwerte im Verlauf.
- `workout_weekly_schedule` hält die Wochentage von Vorlagen fest. Ein konkretes
  Trainingsprogramm mit Ausnahmen und Entwürfen liegt in den Programmtabellen.

### Start und Wechsel auf Schema 13

Neue Installationen legen direkt Schema 13 an. Trainingsdaten verwenden
stabile Text-IDs. Übungen, Vorlagen, Gruppen, Varianten und Übungsplätze
behalten diese IDs beim Start einer Einheit und beim Wiederaufnehmen.
Eine gespeicherte Einheit verknüpft ihre Ergebnisse über die Session-ID.
Auch zwei Einheiten derselben Vorlage zum gleichen Zeitpunkt bleiben getrennt.
Einzelne Einstellungszeilen verwenden weiterhin den festen Schlüssel `0`.

Trainy prüft Datenepoche, Schemaversion und Revision in SQLite. Unterstützt
werden Updates von Schema 11 und 12. Die alten lokalen Nummern werden einmalig
den vorhandenen Text-IDs zugeordnet. Dazu zählen auch Verweise in gespeicherten
Trainingsständen, Diagrammen und Übungszusammenführungen. Die Übernahme
der SQLite-Daten und der ZIP-Sicherungen verwendet dieselbe Zuordnungslogik.
Bei Schema 11 prüft die App zudem, ob die 20 veralteten Tabellen entfernt
werden können. Die Umstellung und die Prüfung der Fremdschlüssel laufen
in einer Transaktion. Danach ist die Fremdschlüsselprüfung für jede
App-Verbindung aktiv.

Bei unbekannter Version, unvollständiger Struktur oder nicht zuordenbaren Daten
bleibt die bisherige Datenbank erhalten. Die Wiederherstellungsansicht bietet
einen erneuten Versuch, Rohdatenexport und einen separat bestätigten lokalen
Reset.

---

## Design System

### Material 3

Die App nutzt Material 3 mit bewussten Abweichungen für mehr Kontrolle über die visuelle Ausgabe:

- **Kein `ColorScheme.fromSeed()`** – stattdessen manuelle Überschreibung von primary/secondary mit der exakten Akzentfarbe, um sicherzustellen, dass UI-Elemente exakt der Nutzerauswahl entsprechen (kein tonales Rauschen)
- **Keine Elevation-Overlays im Dark Mode** (`applyElevationOverlayColor: false`) für cleane, flache Oberflächen
- **Surface Tint deaktiviert** auf Cards und Dialogen

### Farben

| | Light | Dark |
|---|---|---|
| Scaffold | `#FFFFFF` | `#0B0B0D` |
| Card-Hintergrund | `#F7F7F8` | `#121316` |
| Akzentfarbe (Standard) | `#4776F8` | `#4776F8` |
| Akzentfarbe | Frei wählbar via Color Picker | Frei wählbar via Color Picker |

### Typografie

| Style | Größe | Gewicht | Tracking |
|---|---|---|---|
| titleLarge | 22px | w700 | −0.2 |
| titleMedium | 18px | w600 | — |
| bodyLarge | 16px | — | — |
| bodyMedium | 15px | — | — |
| labelMedium | 13px | — | — |

### Komponenten-Entscheidungen

- **Cards & Dialoge:** 20px Border-Radius, Elevation 0, kein Surface Tint
- **Buttons:** 14px Border-Radius, volle Akzentfarbe, keine Elevation
- **Input-Felder:** surfaceVariant-Fill, Primärfarbe bei Fokus
- **Chips:** 999px Border-Radius (Pill-Form), neutrale Farbe
- **Bottom Navigation:** Icons 26px (normal) / 32px (aktiv), kein Ripple, kein Indicator-Hintergrund, Labels ausgeblendet

---

## Navigation

```
MainNavigation (PageView)
├── Heute         – Wochenübersicht, Training starten, Profil öffnen
├── Plan          – Kalender und Planbearbeitung
├── Training      – Workouts und Übungsbibliothek
└── Fortschritt   – Verlauf und Auswertungen
```

Benachbarte Tabs wechseln in 240 ms mit `easeOutCubic`. Bei deaktivierten
Animationen oder größeren Sprüngen wechselt die Ansicht sofort.

---

## Workout-Session Flow

```
PlanHomeScreen / TrainingLibraryScreen
  └─► WorkoutDetailScreen (Workout auswählen / bearbeiten)
        └─► WorkoutRunScreen (Live-Session starten)
              │
              ├─ ActivityRepository.startSession()
              │    └─ persistente lokale Session mit Übungs-Snapshots
              ├─ ActiveWorkoutProvider.start()
              │    ├─ Timer (1s-Ticker, screen-unabhängig)
              │    └─ serialisiertes Autosave jeder Satzänderung
              │
              ├─ Nutzer gibt Sets ein (Reps/Gewicht/Dauer)
              │
              └─ Fertig → sofortiger Erfolgsbildschirm
                   ├─ lokaler Sessionstatus wird abgeschlossen
                   └─ danach: Progress-Projektion und optionales Cloud-Backup
```

**Session-Persistenz:** Jeder neue Satz wird sofort in
`activity_sessions → activity_items → activity_efforts → activity_metric_values`
gespeichert. Schreibvorgänge werden serialisiert. Eine aktive Session kann nach
einem Prozessende aus SQLite rekonstruiert werden; ein Cloud-Ausfall beeinflusst
diese lokale Speicherung nicht.

---

## Offline-Übungskatalog

- Quelle: Free Exercise DB, fest auf Commit
  `a859101d633a01c4a1a920d6a8ce41dabba0705f` gepinnt (Unlicense)
- Inhalt: 876 Free-DB-Einträge plus 28 kuratierte Trainy-Einträge. Kraft,
  Cardio, Ausdauer und Mobilität erscheinen in einer gemeinsamen Bibliothek.
- Medien: Elf eigene Kategorienbilder liegen in `assets/catalog/covers/`.
  Die App lädt keine Bilder zur Laufzeit aus der Free Exercise DB.
- Sprache: englische Originaltexte sind vollständig. Der Release-Import
  erzeugt den vollständigen deutschen Katalog über DeepL mit versioniertem
  Fitnessglossar, Quell-Hash-Cache und struktureller Validierung.
- Datenhaltung: Assets bleiben unveränderliche Standarddaten. Erst beim
  Hinzufügen zu einem Workout wird eine Katalogübung lokal materialisiert.
  Eigene Übungen liegen daneben in SQLite und werden nie automatisch gemergt.

Die Bibliothek zeigt Standard- und eigene Übungen gemeinsam. Die gewichtete
DE/EN-Suche normalisiert Bindestriche, Leerzeichen, Umlaute und häufige
Pluralformen. Label, Trainingsprofil und Quelle sind unabhängige Filter; die
Auswahl eines Bibliotheksprofils ändert niemals das Standardprofil in den
Einstellungen.

Der DeepL-Schlüssel bleibt ausschließlich in der lokalen Umgebung:

```powershell
$env:DEEPL_AUTH_KEY = '<lokaler Schlüssel>'
dart run tool/translate_catalog_de.dart
dart run tool/apply_catalog_release.dart
```

Das Tool prüft das Zeichenkontingent vor der ersten Übersetzung, cached nach
Quell-Hash und ersetzt `catalog_de.json` samt Manifest erst nach vollständiger
Validierung. `tool/apply_catalog_release.dart` wendet anschließend Essentials,
Bewegungsfamilien und das lizenzsichere Medienmanifest reproduzierbar an.

---

## Cloud-Backup

### Backup-Struktur (Firebase Storage)
```
users/{uid}/backups/v2/
  ├─ latest.zip         # Aktuellstes vollständiges v2-Backup
  └─ {timestamp}.zip    # Versionierte Kopien
```

### Sync-Logik
| Trigger | Verhalten |
|---|---|
| App-Start / Resume | Auto-Backup nur bei ausdrücklich aktivierter Synchronisierung |
| Lokale Änderung | Debounced Backup nach relevanten Änderungen |
| Periodisch | Check alle 2 Stunden, solange Sync aktiviert ist |
| Manuell | Vollständiges Backup oder validierter Vollrestore |

Cloud-Sync ist optional und standardmäßig kein Bestandteil einer lokalen
Schreibtransaktion. Fehler wie fehlende Berechtigungen blockieren weder
Onboarding noch lokale Nutzung; sie werden als eigener, wiederholbarer
Cloud-Status angezeigt.

### Restore-Verhalten

Neue Sicherungen verwenden ZIP-Format 3. Sie enthalten Manifest, Datenepoche,
Schema- und Katalogversion, befüllte Tabellen, persönliche Bilder und Prüfsummen.
Sensordaten werden nur nach Einwilligung in `sensors.ndjson` geschrieben.
Der Import akzeptiert Format 3 mit den geprüften Revisionen von Schema 11, 12
und 13. Ältere Archive werden abgewiesen. Vor einem Restore werden Pfade,
Größenlimits, Checksummen und Fremdschlüssel in einer temporären Datenbank
geprüft. Erst dann ersetzt das Backup die lokale Datenbank als Ganzes. Ein
zeilenweises Zusammenführen sowie v1-/JSON-Backups werden bewusst nicht mehr
unterstützt.

---

## Lokale Provider-Übersicht

| Provider | Verantwortlichkeit |
|---|---|
| `ExerciseProvider` | Exercise CRUD, alphabetische Sortierung, lastValues-Update |
| `WorkoutProvider` | Workout CRUD, Exercise-Zuordnungen, Sortierung |
| `ProgressProvider` | Session-Aggregation, Wochenziel, Eintrags-History |
| `ActiveWorkoutProvider` | Live-Session, Timer, serialisiertes lokales Satz-Autosave und Restore |
| `CloudSyncProvider` | Firebase Auth (Google), Backup/Restore, Auto-Sync |
| `ThemeProvider` | ThemeMode (System/Light/Dark), Akzentfarbe |
| `LocaleProvider` | Sprachauswahl |

---

## Plattformen

| Plattform | Status |
|---|---|
| Android | Primär unterstützt |
| iOS | Unterstützt |
| Web | Konfiguriert (experimentell) |
| Windows / macOS / Linux | Minimal konfiguriert |

---

## Hinweise zum Projekt

- **Offline-first:** Die App funktioniert vollständig ohne Cloud-Verbindung
- **Sprache:** Deutsch und Englisch über lokale ARB-Dateien und Flutter `gen-l10n`; die Auswahl kann dem System folgen
- **IDs** – Trainingsprogramme und Vorlagen verwenden UUIDs. Lokale IDs verbinden Übungen und Verlaufsdaten mit den Vorlagen.
- **Tests:** Unit- und Widget-Tests für Lokalisierung, Katalog-/Zielregeln, Icons und kritische Modal-Flows
- [GitHub Actions](.github/workflows/trainy.yml) prüft Flutter, Golden-Tests und den isolierten Android-Build.

---

## Setup

```bash
# Abhängigkeiten installieren
flutter pub get

# Lokalisierungscode erzeugen
flutter gen-l10n

# Statische Analyse und vollständige Tests
flutter analyze
flutter test

# App starten (bei genau einem angeschlossenen Zielgerät)
flutter run

# App auf einem konkreten Gerät starten
flutter devices
flutter run -d <device-id>

# Debug-Build als lokales Abschluss-Gate
flutter build apk --debug

# Release-Build (Android)
flutter build apk --release

# Release-Build (iOS)
flutter build ipa --release
```

### Android-Debug-Gerät

Formularabläufe, Regressionstests und die nicht-destruktive Prüfung deutscher
Emulator-Tastaturlayouts sind unter [Workout-Einrichtung v6](docs/workout-setup-v6.md)
dokumentiert.

Trainy ist nicht an ein bestimmtes Emulator- oder Pixel-Modell gebunden. In
Android Studio wird das gewünschte laufende Gerät im Geräte-Dropdown gewählt.
Wenn mehrere Ziele verbunden sind, sollte im Terminal eine konkrete Geräte-ID
angegeben werden. Emulator-Ports können sich nach einem Neustart ändern:

```powershell
adb devices -l
adb -s <device-id> shell getprop ro.boot.qemu.avd_name
C:\flutter\bin\flutter.bat run -d <device-id>
```

Bei Android-Startproblemen kann die optionale Smoke-Prüfung zusätzlich APK-
Paket, Launcher-Activity und DEX-Klasse validieren, das APK installieren und
die Activity direkt starten. `ExpectedAvdName` ist dabei eine gezielte
Diagnosehilfe und keine Produktbeschränkung:

```powershell
.\tool\verify_android_launch.ps1 -DeviceId <device-id> -ExpectedAvdName <avd-name>
```

Wenn Flutter nach `DevFS: Deleted filesystem` bei `am force-stop` das Gerät
nicht mehr findet, zuerst mit `adb devices -l` prüfen, welche Geräte noch
verbunden sind. Diese Meldung stammt aus dem Abbau der Debug-Sitzung.
Für einen unabhängigen Starttest Trainy über das App-Symbol öffnen.
Die mit `flutter build apk --profile` erstellte Testversion ist vorkompiliert
und benötigt keine laufende Flutter-Sitzung.

### Was beim Zurücksetzen erhalten bleibt

Unter **Profil → Daten & Datenschutz** stehen je nach Konto und Plan folgende
Wege zur Verfügung.

| Aktion | Ergebnis |
|---|---|
| Nur einen neuen Trainingsplan erstellen | Vorhandene Pläne, Sportprofile und Verlauf bleiben verfügbar. Der aktive Plan wechselt erst beim Aktivieren des neuen Plans. |
| Sportprofile neu einrichten | Der aktive Plan pausiert. Antworten und Entwürfe werden gelöscht. Workouts und Verlauf bleiben. Beim nächsten Kraftplan werden Ort und Ausstattung erneut abgefragt. |
| Trainy lokal zurücksetzen | Trainingsdaten auf diesem Gerät werden gelöscht. Das Konto bleibt erhalten. Sprache und Design können behalten werden. Das Löschen der Cloud-Backups ist eine separate, standardmäßig ausgeschaltete Option. |
| Nur Cloud-Backups löschen | Das angemeldete Konto und lokale Daten bleiben erhalten. Die automatische Sicherung auf diesem Gerät wird abgeschaltet. |
| Trainy-Konto löschen | Nach erneuter Authentifizierung werden die Cloud-Backups, das Trainy-Konto und die lokalen Daten auf diesem Gerät gelöscht. Das Google-Konto bleibt bestehen. |

Beim Profil- oder Gerätereset wird die automatische Sicherung auf diesem Gerät
pausiert. So überschreibt ein leerer Stand keine bisherige Sicherung.

### Firebase-Datenschutzkonfiguration

Bei `backup-check/unauthorized` (Android `-13021`, HTTP 403) wurde der Zugriff
verweigert. Ein fehlendes Archiv meldet der Client nur bei `object-not-found`.
Bei einer Zugriffsverweigerung die veröffentlichten Regeln des konfigurierten
Buckets mit `storage.rules` vergleichen, die angemeldete UID sowie
[App Check](https://firebase.google.com/docs/app-check/enable-enforcement)
und [Verfügbarkeit des Storage-Tarifs](https://firebase.google.com/docs/storage/faqs-storage-changes-announced-sept-2024)
prüfen. Ein erfolgreicher lokaler Regeltest bestätigt keine Produktionsfreigabe.

Die aktuelle App liest und schreibt ZIP-Backups unter
`users/{uid}/backups/v2/`. Die Regeln erlauben dem angemeldeten Besitzer
`latest.zip` und numerisch benannte Versionen unter 100 MiB mit dem
Inhaltstyp `application/zip`. Der frühere Pfad `users/{uid}/backup/` ist
geschlossen. Alte Clients können dort keine JSON-Sicherungen mehr ablegen,
lesen oder löschen. Für „Nur Cloud-Backups löschen“ darf der Besitzer die
drei Ordner `users/{uid}`, `users/{uid}/backups` und `users/{uid}/backups/v2`
auflisten. Die App prüft nach dem Löschen, ob weitere Daten vorhanden sind.

Vor der Veröffentlichung die Regeln aus dem Repository mit Firebase CLI,
Java und Node.js im lokalen Auth- und Storage-Emulator prüfen. Das Skript
akzeptiert ausschließlich den angegebenen Demo-Projektnamen und lokale Hosts.

```powershell
firebase emulators:exec --project demo-trainy-qa --only "auth,storage" "node tool/test_storage_rules.mjs"
```

Ein App-Update oder Git-Push veröffentlicht keine Firebase-Regeln. Bei einer
reinen Regeländerung nur `firebase deploy --only storage --project trainy-39fd1`
verwenden. Für eine gemeinsame Veröffentlichung von Regeln und der deklarierten
Delete-User-Data-Extension gilt folgender Aufruf.

```powershell
firebase deploy --only storage,extensions --project trainy-39fd1
```

Die Extension löscht nach einem Auth-Delete als zusätzliche Absicherung
`{DEFAULT}/users/{UID}`. Die App versucht diese Löschung bereits vorher und
kann einen unterbrochenen lokalen Abschluss über einen persistenten Marker
fortsetzen. Die versionierte Datei `extensions/delete-user-data.env` enthält
nur nicht-geheime Extension-Parameter; persönliche `.env`-Dateien bleiben
weiterhin ignoriert.

### Versionskontrolle

- ARB-Dateien, `lib/l10n/generated`, `pubspec.lock`, Flutter-
  Plugin-Registranten und benötigte Tool-Assets werden versioniert.
- Build-, Cache-, Recovery- und temporäre Importausgaben bleiben ignoriert.
- Neue oder lokal geänderte Schlüssel, `.env`-Dateien und Signing-Dateien
  dürfen nicht committed werden.
- Zeilenenden werden über `.gitattributes` festgelegt; bestehende Dateien
  werden nicht massenhaft renormalisiert.

Firebase-Konfiguration: `google-services.json` (Android) und
`GoogleService-Info.plist` (iOS) müssen im jeweiligen Plattformordner liegen.
Private Signing-Schlüssel und lokale Umgebungsdateien werden nicht versioniert.
