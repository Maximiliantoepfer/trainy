# Trainy · Sportprofile, Planentwürfe und Einzeltermine

Ausgangspunkt ist [main bei ca7e6ed](https://github.com/Maximiliantoepfer/trainy/commit/ca7e6ed). Der Arbeitszweig heißt `codex/trainy-profiles-v9`.

## Den Ablauf ausprobieren

1. **Heute** öffnen und zwischen den vier Tabs wechseln. Die Füllung, Farbe und Größe des Symbols zeigen den aktiven Tab an. Die Beschriftungen sind weiterhin für Bedienungshilfen verfügbar.
2. **Plan → Plan anpassen** öffnen, eine Sportart wählen und den aktuellen Stand prüfen. Beim Laufen folgen das Ziel und die Verfügbarkeit. Bei einem Mischplan werden gemeinsame Tage und Zeitlimit einmal ausgewählt. Wer selbst plant, kann direkt eigene Workouts verwenden.
3. **Laufzeiten** bei regelmäßigem Laufen im Gespräch und bei einer schnellen Testleistung getrennt eintragen. 5 km sind voreingestellt. Andere Distanzen sind möglich. Jede Zeit hat ein eigenes Datum. Ein Feld darf leer bleiben. „Weiß ich nicht“ ist auch ohne Ergebnis möglich. Eine frühere normale Laufzeit erfordert eine Bestätigung, bevor sie als Gesprächslauf gilt.
4. **Schließen und fortsetzen** mit × ausprobieren. Der Entwurf gehört zum bearbeiteten Bereich. Über „Entwurf verwerfen“ bleibt der aktive Stand erhalten. Erst „Plan aktivieren“ oder „Änderungen übernehmen“ schreibt die bearbeiteten Sportprofile einschließlich ausgewählter Orte und Geräte mit dem Plan zusammen in die lokale Datenbank. Die Anzeige öffnet die Woche des gewählten Stichtags.
5. **Profil → Sportprofile** ist der Weg für eine unabhängige Korrektur. „Plan prüfen“ öffnet eine separate Prüfung des bestehenden Plans. Bei einer zwischenzeitlichen Änderung schützt die Versionsprüfung vor dem Überschreiben des neuen Stands.
6. **Lauftermin** öffnen und die Pace an einem Abschnitt bearbeiten. Bei nur einem Gesprächslauf bleiben intensive Abschnitte nach Gefühl. Eine eigene Pace wie `5:30` hat Vorrang. „Nach Gefühl“ entfernt die Vorgabe. Bei der Übertragung sind weitere Termine zunächst abgewählt.
7. **Eigene Intervalle** über die Workout-Auswahl anlegen. Zum Prüfen sechsmal 400 m, 90 Sekunden Erholung und eine eigene Pace wählen. Die Vorschau und Ansagen enthalten fünf Erholungen. Bei einer reinen Tempoänderung bleiben Strecke und Pausen erhalten.
8. **Krafttermin** öffnen und eine Übung austauschen. Eine Änderung betrifft zuerst den Einzeltermin. Die optionale Auswahl weiterer Termine berücksichtigt die zugrunde liegende Serie und die unveränderte Übung. Die Ausgangsvorlage und andere Serien bleiben erhalten. Die Gewichtswahl bleibt beim Nutzer.

## Technische Prüfpunkte

- Der gemeinsame Entwurf ist in `PlanProfileDraft` gekapselt. `TrainingProgramRepository` prüft die Ausgangsversion und übernimmt Plan und Profiländerungen gemeinsam. Ein veralteter Entwurf muss vor einem Neustart explizit verworfen werden. Bei einer Kalenderänderung werden auch geschützte oder schon gestartete Termine berücksichtigt.
- `CardioTraining` bestimmt die wirksame Vorgabe je Abschnitt. Für die automatischen Vorschläge zählen aktuelle und passende Ergebnisse. Bestzeiten und Gesprächsläufe älter als 90 Tage sind als veraltet gekennzeichnet. Die Regeln liegen in den gebündelten Laufregeln. Eigene Tempovorgaben funktionieren unabhängig vom Vorhandensein einer Testzeit.
- Laufänderungen und der Kraft-Übungstausch prüfen gewählte Termine beim Speichern erneut. Ein Konflikt bricht die gemeinsame Änderung ab. Bei alten Teilkopien ohne eindeutige Herkunft hat der Schutz der Vorlage Vorrang. Beim Aufheben der Teilung kann eine solche Kopie in der Bibliothek verbleiben.

## Abnahme auf Windows und Android

Die [Prüfanleitung](trainy-release.md) beschreibt die lokalen Befehle und die beiden isolierten Android-Pakete. Die Tests umfassen die Flutter-Oberfläche und Vergleichsbilder, SQLite einschließlich erzwungener Schreibfehler, alte Entwürfe, native Android-Tests sowie Android-Integrationstests für die Einrichtung, Terminübernahme und Aufzeichnung mit simulierten GPS-Daten. Deutsch und Englisch werden für Ansagetexte geprüft.

### Ergebnis der Android-Abnahme

Auf dem Emulator liefen die fünf Integrationstests für die Einrichtung und drei für die Aufzeichnung durch. Der native Aufzeichnungstest verwendet eine synthetische Route mit einer 100-Meter- und einer Zeitphase, Pause, Fortsetzung und Abschluss. Alle 38 Android-Unit-Tests bestanden.

In der isolierten Test-App ließ sich ein bestehender Entwurf öffnen und eine vorhandene 5-km-Testzeit von 25:00 um einen lockeren Lauf von 35:00 ergänzen. Nach Schließen und Fortsetzen wurden beide Werte zusammen übernommen. Die Folgewochen zeigten für lockere Abschnitte 7:00 min/km oder langsamer. Für ein Fahrtspiel wurde nur am gewählten Termin eine eigene Pace von 5:30 min/km gesetzt. Der Folgetermin war abgewählt und die lockeren Abschnitte blieben erhalten. Die Hörprobe zeigte den richtigen Intervalltext, meldete aber keine nutzbare deutsche Offline-Stimme.

Ein realer Außenlauf mit wechselndem Empfang, die hörbare Ausgabe über Kopfhörer bei gesperrtem Bildschirm und der iOS-Build samt nativen iOS-Tests benötigen eine separate Geräteabnahme. Die hier erzeugte Android-APK ist eine isolierte Debug-Version für die Abnahme.
