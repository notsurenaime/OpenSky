<p align="center"><img src="docs/images/icon.png" width="128" alt=""></p>
<h1 align="center">OpenSky</h1>
<p align="center">Ein schneller, ruhiger Sprachassistent für den Mac. Er steuert Zuhause, Musik, Video, Apps und Web.<br>Freie Software unter der AGPL. <a href="README.md">English</a></p>

Sag „OpenSky, mach das Wohnzimmer gemütlich und spiel leise Jazz“. OpenSky plant schon, während du sprichst, erledigt beides und zieht sich wieder zurück.

## Was es kann

| | |
|---|---|
| **Zuhause** | Spricht direkt mit Home Assistant. Licht, Steckdosen, Szenen, Rollläden, Heizung, Saugroboter. „Erledigt“ heißt es erst, wenn das Gerät es bestätigt hat. |
| **Musik und Video** | Jeder MCP-Player kann die Aufgabe „Musik“ oder „Video“ übernehmen. |
| **Web** | Sucht über deine eigene SearXNG-Instanz, liest Seiten und nennt die Quellen. |
| **Apps** | Drückt Tasten und füllt Felder über die Bedienungshilfen, mit eigenem Zeiger, und prüft am Element selbst, ob es geklappt hat. Braucht ein Klick die Maus, kommt sie sofort zurück. „Zeig Nummern“, dann „Klick 7“ hilft bei allem, was schwer zu benennen ist. Lange Aufträge laufen, bis das Ziel auf dem Bildschirm zu sehen ist: über Menüs, mit Warten auf Seiten und auf einem anderen Weg, wenn ein Schritt scheitert. |
| **Mac** | Bluetooth, WLAN, Dunkelmodus, Night Shift, Helligkeit und gekoppelte Kopfhörer direkt, jede Seite der Systemeinstellungen, Apps, Fenster, Lautstärke, Zwischenablage, Timer, Kalender, Erinnerungen, Notizen. |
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
git clone <dieses Repository>
cd OpenSky
zsh scripts/build.sh
cp -R dist/OpenSky.app /Applications/
open /Applications/OpenSky.app
```

Damit macOS die Freigaben nach einem Update behält, leg in Xcode unter Einstellungen → Accounts → Manage Certificates ein kostenloses Zertifikat „Apple Development“ an. `build.sh` nimmt es von selbst. Ohne Apple Account hilft `zsh scripts/identity.sh`, dann fragt aber der Schlüsselbund einmal pro Build.

Danach führt dich das Einrichtungsfenster durch Schlüssel, Mikrofon, Bedienungshilfen und Home Assistant. Messwerte und technische Einzelheiten stehen in der [englischen README](README.md) und in [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

## Lizenz

[GNU AGPL 3.0 oder neuer](LICENSE). Du darfst OpenSky nutzen, ändern und weitergeben. Wer eine geänderte Fassung weitergibt oder andere über ein Netzwerk nutzen lässt, muss ihnen den vollständigen Quelltext unter derselben Lizenz anbieten.
