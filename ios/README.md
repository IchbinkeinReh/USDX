# UltraStar für iPhone und CarPlay

Eine kleine iOS-App zur Weboberfläche (`--web`, siehe `../WEB.md`):

- **Am iPhone** die Weboberfläche, wie sie ist, in einer WebView – Liedauswahl,
  Singen mit Mikrofon und Wertung, Lobbys. Nichts davon ist nachgebaut.
- **Im Auto (CarPlay)** Lieder auswählen, suchen und singen: Das Lied läuft
  über das Auto, der Liedtext läuft mit.

## Aufbau

| Ort | Aufgabe |
| --- | --- |
| `Kern/` | Swift-Paket ohne UIKit: ChaCha20, Liedformat, Server, Liederliste. Lässt sich ohne Mac prüfen (siehe Tests) |
| `App/WebAnsicht.swift` | iPhone: WebView, Anmeldung, Mikrofon |
| `App/CarPlaySzene.swift` | Auto: Listen, „Wird gespielt“, Liedtext |
| `App/Saenger.swift` | Lied laden, entschlüsseln, abspielen, Text mitlaufen lassen |
| `App/SiriSuche.swift` | Suchen per Sprache |
| `App/Umgebung.swift` | Serveradresse, Zugangsdaten (Schlüsselbund), Liederliste, Verlauf |
| `project.yml` | Xcode-Projekt (XcodeGen) |

## Bauen

Auf dem Mac mit Xcode 16 oder neuer:

```
brew install xcodegen
cd ios
xcodegen
open UltraStar.xcodeproj
```

Unter *Signing & Capabilities* das eigene Team wählen (oder `DEVELOPMENT_TEAM`
in `project.yml` eintragen), dann aufs iPhone spielen. Die Serveradresse
steht in `project.yml` (`USDX_SERVER`, dazu passend `USDX_DOMAIN`).

### CarPlay freischalten

CarPlay-Apps brauchen eine Berechtigung von Apple:
`com.apple.developer.carplay-audio`. Beantragen unter
<https://developer.apple.com/contact/carplay/> (Kategorie „Audio“). Bis sie
erteilt ist, lässt sich die App nicht mit dieser Berechtigung signieren –
dann für den Anfang die Zeile in `App/UltraStar.entitlements` herausnehmen,
das iPhone-Teil läuft auch so.

Im **Simulator** geht CarPlay ohne Freischaltung: *I/O → External Displays →
CarPlay*. Fürs Auto ohne Auto gibt es außerdem den „CarPlay Simulator“ aus den
*Additional Tools for Xcode*.

Siri braucht die Fähigkeit *Siri* am App-Identifier; die Datei
`UltraStar.entitlements` bringt sie mit, Xcode legt sie beim ersten
Signieren an.

### Prüfen ohne Mac

Der Kern ist reines Swift und läuft auch unter Linux:

```
cd ios/Kern
docker run --rm -v "$PWD":/kern -w /kern swift:6.0 swift test
```

Mit `USDX_SERVER=http://127.0.0.1:8942` (und `--network host`) prüft ein
Test zusätzlich gegen den laufenden Dienst: Liste, ganze Liederliste,
Lieddatei und Tondatei – die Tondatei muss nach dem Entschlüsseln mit der
Kennung von m4a oder mp3 beginnen. Hinter der Anmeldung dazu
`USDX_BENUTZER` und `USDX_PASSWORT`.

GitHub baut bei jeder Änderung unter `ios/` Kern und App
(`.github/workflows/ios.yml`, auch von Hand startbar) und legt die App als
**unsignierte IPA** beim Lauf ab (Artefakt `UltraStar-ios-unsigned-…`).
Installieren lässt sie sich nur nach dem Neusignieren mit einer eigenen
Apple-ID, etwa mit Sideloadly oder AltStore. Die CarPlay-Berechtigung geht
dabei verloren, solange Apple sie nicht erteilt hat; das iPhone-Teil läuft
trotzdem.

## Am iPhone

Beim ersten Start fragt die App nach Benutzer und Passwort des
Vorschalt-Servers – dieselben wie im Browser. Sie werden geprüft und im
Schlüsselbund abgelegt; CarPlay braucht sie auch, und zwar auch bei
gesperrtem iPhone. Ändern: Stimmen sie nicht mehr, fragt die App von selbst
neu.

Drei Dinge, ohne die es in einer WebView nicht ginge:

- **App-gebundene Domain.** Dienstarbeiter gibt es in einer `WKWebView` nur
  für Domains in `WKAppBoundDomains` (Info.plist) und nur mit
  `limitsNavigationsToAppBoundDomains`. Ohne Dienstarbeiter kein Ton, denn
  Lieddateien kommen nur verschlüsselt (WEB.md, „Warum ein Dienstarbeiter“).
  Folge: Links auf andere Seiten öffnet die App in Safari.
- **Anmeldung.** Die Basic-Anmeldung beantwortet die App selbst
  (`didReceive challenge`). Der Dienstarbeiter selbst steht ohnehin ohne
  Anmeldung (WEB.md, „Der Dienstarbeiter darf nicht hinter der Anmeldung
  stehen“).
- **Mikrofon.** iOS fragt einmal (Info.plist); die Seite bekommt es danach
  ohne zweite Rückfrage. Solange es an ist, geht das Display nicht aus.

## Im Auto

CarPlay gibt Audio-Apps keine eigene Zeichenfläche, nur Vorlagen – Listen,
Reiter und „Wird gespielt“. Ein Suchfeld gibt es für Audio-Apps nicht
(`CPSearchTemplate` ist Navigations-Apps vorbehalten). Daraus folgt der
Aufbau:

**Auswählen** über drei Reiter:

- *Interpreten* – A bis Z, dann die Interpreten, dann ihre Lieder. Sind es
  unter einem Buchstaben mehr, als CarPlay in einer Liste zeigt, wird nach
  den ersten zwei Buchstaben unterteilt.
- *Entdecken* – Zufallslied, Duette, Genres, Sprachen, Jahrzehnte.
- *Zuletzt* – die im Auto gesungenen Lieder.

**Suchen** per Siri: „Hey Siri, spiele *Waterloo* in UltraStar“, „… *Udo
Jürgens* in UltraStar“. Gesucht wird in der Liederliste auf dem Gerät, ohne
Akzente und Großschreibung, Titel und Interpret zusammen; das beste Lied
startet sofort.

**Singen**: Das Lied läuft, gesungen wird dazu. Von Haus aus die Spur ohne
Gesang, sofern es eine gibt (Knopf mit dem Mikrofon wechselt zwischen
Karaoke und Original, an derselben Stelle). Der Text steht in „Wird
gespielt“: oben die Zeile, die jetzt dran ist, darunter die nächste; beim
Duett je Stimme eine Zeile. Dieselbe Anzeige hat der Sperrbildschirm.
„Liedtext“ zeigt den ganzen Text als Liste, die laufende Zeile markiert;
Antippen springt dorthin. Vor/Zurück am Lenkrad springt zeilenweise.

Gewertet wird im Auto nicht – das braucht die Notenbahn, und die lässt
CarPlay nicht zu.

### Die Liederliste

Die App holt die ganze Liste einmal (rund 29.000 Lieder, 200 je Anfrage, ein
paar Sekunden) und hält sie auf dem Gerät. Neu geholt wird nur, wenn sich am
Server etwas geändert hat (`/api/status`). So geht Stöbern und Suchen im Auto
ohne Wartezeit, auch bei schlechtem Netz.

Liednummern gelten nur für einen Serverstand (WEB.md, „Reihenfolge und
Nachladen“). Der Verlauf schlägt deshalb über Interpret und Titel nach, nicht
über die Nummer.

### Ton und Text

Wie im Browser, nur ohne Dienstarbeiter: `POST /api/session` gibt Sitzung
und Schlüssel, die Dateien kommen stückweise per `Range` (höchstens 8 MB je
Antwort) und werden mit ChaCha20 entschlüsselt – Einmalwert aus Liednummer und
Dateiart, wie `NonceForFile` in `UWebCrypto.pas`. Läuft die Sitzung ab (403),
holt die App einmal eine neue.

Die Tondatei liegt danach entschlüsselt im Zwischenspeicher der App (die
letzten zehn Lieder), damit Springen und Wiederholen nichts neu laden. Der
Text richtet sich nach der Abspielstelle – `#GAP`, `#BPM` mal vier, `#START`
mit drei Sekunden Vorlauf, `#END` wie im Spiel (`Kern/…/Lied.swift`, eine
Übertragung von `web/js/song.js`).

Gezählt wird wie im Browser: ein Abruf mit `lauf=` je Aufführung.
