<h1 align="center"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/banner-dark.png"><img src="docs/images/banner.png" alt="OpenSky, a fast, quiet voice assistant for the Mac"></picture></h1>

<p align="center">
<a href="https://github.com/notsurenaime/OpenSky/actions/workflows/test.yml"><img src="https://github.com/notsurenaime/OpenSky/actions/workflows/test.yml/badge.svg?branch=main" alt="Tests"></a>
<img src="https://img.shields.io/badge/macOS-26%2B-1f6feb" alt="macOS 26 or later">
<img src="https://img.shields.io/badge/Swift-6.2-f05138" alt="Swift 6.2">
<a href="LICENSE"><img src="https://img.shields.io/badge/license-AGPL--3.0--or--later-3a7d44" alt="License: AGPL 3.0 or later"></a>
</p>

<p align="center"><a href="#installieren">Installieren</a> · <a href="docs/PRIVACY.md">Datenschutz</a> · <a href="docs/ARCHITECTURE.md">Architektur</a> · <a href="CHANGELOG.md">Änderungen</a> · <a href="README.md">English</a></p>

OpenSky steuert Zuhause, Musik, Video, Apps und Web per Sprache. Es ist freie Software.

Sag „OpenSky, mach das Wohnzimmer gemütlich und spiel leise Jazz“. OpenSky plant schon, während du sprichst, erledigt beides und zieht sich wieder zurück.

<picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/states-dark.png"><img src="docs/images/states.png" alt="OpenSky beim Zuhören, Planen, Erledigen, Antworten, Nachfragen und bei einem Fehler"></picture>

## Was es kann

| | |
|---|---|
| **Zuhause** | Spricht direkt mit Home Assistant. Licht, Steckdosen, Szenen, Rollläden, Heizung, Saugroboter. „Erledigt“ heißt es erst, wenn das Gerät es bestätigt hat. |
| **Musik und Video** | Jeder MCP-Player kann die Aufgabe „Musik“ oder „Video“ übernehmen. |
| **Web** | Sucht über deine eigene SearXNG-Instanz, liest Seiten und nennt die Quellen. |
| **Apps** | Drückt Tasten und füllt Felder über die Bedienungshilfen, mit eigenem Zeiger, und prüft am Element selbst, ob es geklappt hat. Braucht ein Klick die Maus, kommt sie sofort zurück. „Zeig Nummern“, dann „Klick 7“ hilft bei allem, was schwer zu benennen ist. Lange Aufträge laufen, bis das Ziel auf dem Bildschirm zu sehen ist: über Menüs, mit Warten auf Seiten und auf einem anderen Weg, wenn ein Schritt scheitert. |
| **Mac** | Bluetooth, WLAN, Dunkelmodus, Night Shift, Helligkeit und gekoppelte Kopfhörer direkt, jede Seite der Systemeinstellungen, Apps, Fenster, Lautstärke, Zwischenablage, Timer, Kalender, Erinnerungen, Notizen. |
| **Bilder** | „Was siehst du?“, „Was ist auf dem Bild?“: schaut sich das vordere Fenster, den Bildschirm, ein kopiertes Bild oder eine Datei an. „Mach ein Bildschirmfoto“ geht auch. |
| **Arbeitsbereich** | Ein Fenster für Suche, Analysen im Hintergrund, Notizen und Aktivität (⌃⌥⇧Leertaste). |
| **Alles andere** | Jeder MCP-Dienst, den du verbindest. |

## Gespräch

- **Es wartet auf den Gedanken, nicht auf eine feste Pause.** Bei „Stell den Timer auf …“ hört es weiter zu, bei „Mach das Licht aus“ legt es los.
- **Hört auf „OpenSky“ und auf „Sky“.** Sätze über den Fernsehsender („Sky Sport zeigt …“) lösen nichts aus.
- **Nachfragen ohne Rufnamen.** Nach einer Antwort entscheidet ein Modell auf deinem Mac, ob du OpenSky meinst oder jemanden im Raum.
- **Jederzeit unterbrechen.** Sag „Stopp“, gib einen neuen Auftrag, klick oder drück zweimal Esc.
- **Korrekturen zählen.** „Nein, fünfzehn“ ändert den Timer von eben. Läuft ein Auftrag noch, braucht „Nein, das grüne“ keinen Rufnamen.

## Installieren

Du brauchst macOS 26 oder neuer auf Apple-Chips, Xcode 26 oder neuer und einen [OpenRouter](https://openrouter.ai)-Schlüssel.

```sh
git clone https://github.com/notsurenaime/OpenSky.git
cd OpenSky
zsh scripts/build.sh
cp -R dist/OpenSky.app /Applications/
open /Applications/OpenSky.app
```

Damit macOS die Freigaben nach einem Update behält, leg in Xcode unter Einstellungen → Accounts → Manage Certificates ein kostenloses Zertifikat „Apple Development“ an. `build.sh` nimmt es von selbst. Ohne Apple Account hilft `zsh scripts/identity.sh`, dann fragt aber der Schlüsselbund einmal pro Build.

Danach führt dich das Einrichtungsfenster durch Schlüssel, Mikrofon, Bedienungshilfen und Home Assistant. Messwerte und technische Einzelheiten stehen in der [englischen README](README.md) und in [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

## Lizenz

[GNU AGPL 3.0 oder neuer](LICENSE). Du darfst OpenSky nutzen, ändern und weitergeben. Wer eine geänderte Fassung weitergibt oder andere über ein Netzwerk nutzen lässt, muss ihnen den vollständigen Quelltext unter derselben Lizenz anbieten.
