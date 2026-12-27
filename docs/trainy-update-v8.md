# Trainy · Umsetzung und Abnahme

**Arbeitszweig** `codex/trainy-planning-v8` auf `5e15fec` aus `codex/workout-flow-v7`. Beim Abgleich am 26.12.2026 lag GitHub-`main` bei `89f1cc4`. Der Ausgangsstand enthielt alle Main-Commits und 52 weitere. Der separate Katalogzweig mit sechs eigenen Commits blieb unberührt. Für den Vergleich mit dem ursprünglichen Verhalten gibt es die [Bestandsaufnahme samt Quellen](trainy-bestandsaufnahme.md) und die [Ablaufskizze](trainy-ablauf.html). Die Skizze beschreibt den Entwurf vor der Implementierung.

## Was man ausprobieren kann

1. **Einstieg** · Ohne Konto einen Plan anlegen oder frei trainieren. Beim Wiederherstellen vor dem Ersetzen lokaler Daten die angezeigte Sicherung prüfen. Nach einem Neustart eine schon laufende Einheit fortsetzen. Einstellungen liegen unter dem Profil auf „Heute“.
2. **Plan erstellen** · Kraft und Laufen lassen sich unabhängig als Vorschlag oder selbst planen. Bei nur einer Sportart reicht die Zeit je Einheit. Für einen Mischplan kommt das Tageslimit hinzu. Bei drei Krafteinheiten und zwei Läufen an vier Tagen die konkrete Verteilung prüfen. Mit ausreichender Zeit ist ein gemeinsamer Tag möglich, sofern die Belastung passt. Änderungen an Häufigkeit und Dauer brauchen eine Auswahl.
3. **Plan anpassen** · Im Tab „Plan“ einen Bereich auswählen. In der Vorschau Stichtag und Änderungen prüfen, einmal übernehmen und die Einheit öffnen. Für eine andere Dauer oder Ausstattung wird der Kraftvorschlag erneut geprüft. Bei einem Fehler nach dem Schreiben lädt „Erneut versuchen“ den gespeicherten Plan neu.
4. **Kalender** · Das Menü am Termin trennt Einzeltermin und Serie. Auf einem belegten Tag zuerst die beiden betroffenen Termine prüfen. Ein Tausch benötigt Zustimmung. Auch die Vorschau fragt bei einer Kollision. Nach einer einzelnen Verschiebung kann man diese zurücknehmen. Eine inzwischen begonnene Einheit bleibt geschützt.
5. **Neustart** · Beim neuen Plan die aktuellen Angaben je Sport prüfen. Von den festen Einzelterminen und manuell verschobenen Einheiten alle, einzelne oder keine übernehmen. Bis zur Übernahme bleibt das bisherige Programm aktiv. Unbegrenzte Serien werden dabei nicht kopiert.
6. **Training** · Beim Krafttraining Satzstand, Pausen und die letzte vergleichbare Leistung prüfen. Beim Laufen Hörprobe, GPS oder Zeitmodus, Pause und Fortsetzen ausprobieren. Beim vorzeitigen Beenden unterscheidet die App zwischen gespeicherter Aufzeichnung und erreichtem Ziel.

## Fehlerbild und technische Nachweise

Die Planänderungen werden in der lokalen SQLite-Datenbank geschrieben. Eine frühere Vorlagen-ID konnte auf veraltete Übungen verweisen. Neuplanung ab einem historischen Start konnte künftige Termine entfernen. Beide Fehler erklären einzelne Symptome. Die genaue Ursache des berichteten Hängers ist weiter offen. Ein Fehler im entfernten Speicher ist durch diese Befunde nicht belegt.

| Fall | Geprüftes Verhalten | Automatischer Nachweis |
|---|---|---|
| A | Geänderte Übungsreihenfolge und Vorgaben sind im startbaren Workout vorhanden. Die Variante am anderen Ort bleibt erhalten. Nach Stichtag und Serienverschiebung öffnet der Editor die neue Serie. | [Kraftplanung](../test/strength_planning_test.dart) |
| B | Manuelle Änderungen bleiben bei einer neuen Vorschau zugeordnet. Ein ungültiger Verweis bricht die Transaktion ab und erhält den Entwurf. | [Wochenplanung](../test/running_combined_week_test.dart), [Revision](../test/plan_revision_test.dart) |
| C | Zwei gültige Wochen mit drei Läufen ergeben sechs Termine im Zeitraum. | [Revision](../test/plan_revision_test.dart) |
| D | Rücknahme stellt Datum und Sperre wieder her. Ein inzwischen gestarteter Lauf wird nicht zurückgesetzt. | [Revision](../test/plan_revision_test.dart), [Widget-Wechsel](../test/plan_move_undo_test.dart) |
| E | Eine Serie über das Planende hinaus wird vollständig abgelehnt. | [Revision](../test/plan_revision_test.dart) |
| F | Neuplanung ab heute erhält die Zukunft eines alten Plans. | [Revision](../test/plan_revision_test.dart) |
| G | Ein verschobener Montag zählt genau einmal. | [Revision](../test/plan_revision_test.dart) |

Bei einem Hänger in Flutter DevTools die Timeline für `Plan · load`, `Plan · generate`, `Plan · save` und `Plan · refresh` getrennt untersuchen. Ausgangsplan, Bereich, Stichtag und letzte Aktion notieren. Bei einer veralteten Vorschau den aktuellen Plan erneut öffnen, bevor Änderungen übernommen werden. Geschäftsdaten und Antworten gehören nicht in die Messpunkte.

- [Speicherung und Wechsel](../test/program_storage_v8_test.dart) prüfen konkurrierende Änderungen, den Schutz aktiver Sitzungen, manuelle Planung und Terminübernahme. [Sicherung](../test/program_restore_v8_test.dart) prüft ein synthetisches Archiv im alten Format, aktuelle ZIP-Sicherung und erneutes Öffnen einer dateibasierten Datenbank. Das Datenbankschema bleibt bei Version 11.
- [Laufdaten und Anpassungen](../test/running_storage_v8_test.dart) prüfen unter anderem unvollständige Läufe, Uhrdaten, Rückmeldung und Rücknahme. Kleine automatische Änderungen betreffen jeweils einen geeigneten lockeren Lauf. Aus unsicheren Daten folgt keine automatische Steigerung. Die Belastungsregeln stehen in [running_rules.json](../assets/config/running_rules.json).
- [Gewichtsvorschläge](../lib/services/strength_progression.dart) erfordern zwei bestätigte vergleichbare Einheiten mit allen vorgesehenen Sätzen am oberen Ende der Wiederholungsspanne. Das Zeitfenster von 28 Tagen ist eine Produktannahme. Die Gewichtsstufe wählt der Nutzer selbst.
- [Android-Planabläufe](../integration_test/plan_onboarding_test.dart) prüfen unter anderem das Entfernen einer Übung nach Aktivierung, erneutes Lesen über ein frisches Repository und anschließendes Ergänzen von Läufen. Das ist eine isolierte Android-Datenbank innerhalb des Testprozesses. [Native Laufabläufe](../integration_test/cardio_native_test.dart) verwenden simulierte GPS-Daten.

## Zweite Prüfung mit vier unabhängigen Reviews

| Bereich | Reproduzierbarer Fall und Korrektur |
|---|---|
| [Einstieg und Editor](../test/plan_ui_test.dart) | Eine in der Vorschau geänderte Übung verschwand nach „Zurück“ und „Weiter“. Kraftschritt und Wochenvorschau verwenden nun denselben Planentwurf. Aktuelle Entwürfe öffnen direkt. Bei einem veralteten Stand bietet Trainy den aktuellen Kalender an. |
| [Speichern und erneutes Bearbeiten](../test/plan_change_integrity_test.dart) | Verschobene und ersetzte Termine behalten ihre Zuordnung bei einer Serienänderung. Ältere Detailansichten können neuere Änderungen nicht mehr überschreiben. Ein einzelner manuell übernommener Lauf genügt für den Neustart ohne automatisch erzeugte Lauftage. |
| [Tatsächliche Trainingstage](../test/plan_calendar_conflicts_test.dart) | Die Vorschau berücksichtigt auch feste Termine jenseits der zuerst sichtbaren Wochen. Bei einem Konflikt lässt sich ein freier Tag vorschlagen oder ein Datum wählen. Vor einem Tausch werden beide Tage geprüft. Für Kraft gilt die Schätzung der ersten Variante, bei fehlenden Angaben das hinterlegte Zeitbudget. |
| [Training und Aufzeichnung](../test/live_training_review_test.dart) | Abbrechen während des Countdowns, verzögerte Schreibvorgänge und Fehler beim Speichern werden gesondert behandelt. Der Abschluss einer Krafteinheit setzt das erfolgreiche Speichern voraus. Die GPS-Ansage hat Vorrang vor Tempohinweisen. |

Die [Tests zur Wiederherstellung](../test/backup_restore_flow_test.dart) verwenden einen simulierten Anbieter. Sie prüfen Konto und Sicherungsstand erneut vor dem Import sowie Abbruch, fehlende Verbindung und eine inzwischen gestartete Einheit.

**Manueller Android-Durchlauf** · In der deutschsprachigen Abnahme-App wurden vier verfügbare Tage, drei Krafteinheiten und zwei Läufe mit einem Tageslimit von 60 Minuten gewählt. Nach Auswahl der Alternative mit zwei Kraftterminen und zwei Läufen ließ sich der Entwurf nach erzwungenem App-Stopp fortsetzen und aktivieren. Ein Termintausch wurde erst abgebrochen, anschließend bestätigt und das Laufziel von 5 auf 10 km geändert.

Beim anschließenden Neustart mit nur einem übernommenen Dauerlauf verlangte die bisherige Version einen weiteren Lauftag. Nach der Installation per Update ließ sich genau dieser Entwurf ohne Datenreset fortsetzen, aktivieren und erneut bearbeiten. Auch nach einem weiteren Kaltstart erschien der Lauf am 28. Dezember genau einmal. Für reine Laufpläne mit leerer erster Woche führt „Nächste Einheit“ zum Termin. Der Android-Test prüft den Sprung in der Vorschau mit neun Tagen Vorlauf.

Im aktualisierten Kalender führte ein Tipp auf „Nächste Einheit“ direkt zur Woche vom 28. Dezember bis 3. Januar. Das Menü des einmaligen Laufs bot nur „Nur diesen Termin verschieben“ an.

## Bedienung nach dem Design-Review

- **Navigation** · Vier runde, eigene Symbole öffnen Heute, Plan, Training und Fortschritt. Die Beschriftungen stehen als Tooltips und für Screenreader zur Verfügung. Die Hilfe steht neben dem Seitentitel. Der Ruhetag und die nächste Einheit gehören zur Wochenkarte.
- **Bibliothek** · Eine Suche findet eigene Workouts, Vorlagen und Übungsnamen. Sportfilter bleiben beim Suchen aktiv. Übungen und Laufbausteine verwenden dieselbe Bildfläche. Im Verlauf erscheint die Aktivitätsgrafik ab dem ersten Eintrag.
- **Kalender** · Mit den Pfeilen wochenweise blättern oder über den Monat zu einem Datum springen. Bei einem abgelaufenen Plan führt „Nächste Wochen planen“ zur Bearbeitung. Eine Laufserie kann früher enden als eine offene Kraftserie.
- **Lauftempo** · In „Plan anpassen“ unter „Laufen“ eine gelaufene Zeit eintragen oder aktualisieren. Die Referenz wird im Laufprofil gespeichert. Die Termine ändern sich erst nach Übernahme der neuen Vorschau. Die Empfehlung nennt ihre Datenquelle. Ohne geeignete Referenz kann eine Einheit nach Gefühl geführt werden.
- **Ansagen** · Nach dem manuellen Start der Routine werden Übungen angesagt. Bei Intervallen wechseln die Ansagen nach Dauer oder Strecke. Bei längeren Abschnitten kommen Zwischenstände in Kilometern oder Meilen mit aktiver Zeit hinzu. Phasenwechsel haben Vorrang. Die Ansagen folgen der App-Sprache und benötigen eine passende Stimme auf dem Gerät.

Im deutschen Emulator wurde ein bisher manuell geplanter Lauf in einen automatischen Laufplan mit drei Tagen pro Woche übernommen. Die eingegebene Bestzeit von 25 Minuten auf 5 km führte im Testprofil zu 5:00 min/km für den Test und 6:15 min/km oder langsamer für lockere Läufe. Der geschützte Termin am 28. Dezember blieb erhalten. Die neu geplanten Einheiten reichten bis zum 12. Februar.

## Stand vor einer Veröffentlichung

| Lokaler Prüflauf | Ergebnis |
|---|---|
| Flutter-Analyse und `git diff --check` | Ohne Befund |
| Flutter mit Widget- und Bildvergleichen | 378 bestanden |
| Android-Unit-Tests | 37 bestanden |
| Android-Emulator | Fünf Plan- und drei Aufzeichnungsabläufe bestanden |
| Abnahme-APK | Paket-ID geprüft, separat installiert, Kaltstart sowie Sprache und Einstieg auf Deutsch geprüft |
| Normale Debug-APK | Nach den isolierten Builds erneut erfolgreich gebaut |

Gradle meldet veraltete Funktionen für einen späteren Umstieg auf Gradle 9. Die verwendete Version 8.11.1 hat den Build erfolgreich abgeschlossen.

Lokale Prüfungen und Gerätekommandos stehen in der [Freigabeanleitung](trainy-release.md). Der Abnahme-Build trägt die eigene Paket-ID `com.example.trainy.acceptance`. Er greift auf einen eigenen lokalen App-Speicher zu. Die normale Installation bleibt erhalten.

Vor einer Veröffentlichung offen bleiben die Ausführung der Swift-Tests mit Xcode, echte Außenläufe mit GPS-Verlust und Sperrbildschirm, Audio mit Bluetooth und Anrufen, Health Connect und HealthKit mit realen Geräten sowie eine echte Anmeldung mit Wiederherstellung. Ebenfalls offen sind ein Nutzertest ohne Anleitung mit Erstnutzern und Rückkehrern, TalkBack und VoiceOver, der tatsächliche GitHub-Lauf und eine signierte Aktualisierung über eine bestehende Installation. Die automatisierten Tests decken diese Abnahmen nur teilweise ab.
