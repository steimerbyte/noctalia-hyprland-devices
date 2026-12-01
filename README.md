# Hyprland Devices

Zwei Noctalia-Panels für Hyprland:

- **Geräte** konfiguriert Maus und Touchpad **getrennt**, statt
  `hl.device({ ... })`-Blöcke von Hand in Hyprlands Lua-Config zu pflegen.
- **Monitore** ordnet die angeschlossenen Bildschirme an und schreibt das
  Ergebnis in das aktive [kanshi](https://github.com/emersion/kanshi)-Profil.

Hyprland kennt für Eingabegeräte keinen Lese-/Schreibweg zur Laufzeit. Das
Plugin schreibt deshalb eine eigene Lua-Datei, die einmalig per `require`
eingebunden wird, und lässt Hyprlands globale Input-Optionen als Fallback
stehen. Jede Zeile ist zunächst „global erben“; nur ein Override landet in
der generierten Datei.

## Wie es funktioniert

1. Das Panel zeigt die Geräte aus `hyprctl devices -j`. Geräte, die nur im
   gespeicherten Zustand stehen, bleiben offline konfigurierbar.
2. Ein Override schreibt genau ein Feld in den Entwurf. „Auf Vererbt
   zurücksetzen“ entfernt es wieder. Nie überschriebene Felder werden nicht
   geschrieben.
3. **Anwenden** rendert die Datei, prüft sie mit `luac -p`, legt ein Backup
   an, ersetzt sie atomar, lädt Hyprland neu und wartet, bis die neue
   Revision per `hyprctl repl` sichtbar ist. Zusätzlich vergleicht es
   `hyprctl configerrors -j` mit dem Stand davor.
4. Schlägt einer dieser Schritte fehl, wird die vorherige Datei
   wiederhergestellt und erneut geladen. Der Zustand wird erst nach
   erfolgreicher Prüfung gespeichert.

### Pfade

| Zweck | Pfad |
| --- | --- |
| Generierte Datei | `~/.config/hypr/noctalia-device-settings.lua` (änderbar) |
| Hyprland-Config | `~/.config/hypr/hyprland.lua` (änderbar) |
| Zustand | `~/.local/state/noctalia/plugins/data/simon/hyprland-devices/state.json` |
| Backups | `…/simon/hyprland-devices/backups/` |
| Lock für die Einrichtung | `…/simon/hyprland-devices/lock` |

Backups eines Apply: `apply-<revision>.lua` (vorherige generierte Datei),
`apply-<revision>.json` (vorherige `state.json`) und `.meta.json`. Die
`.lua`/`.json`-Dateien fehlen, wenn es vorher keine gab; ein Revert schreibt
dann eine leere Datei, damit die `require`-Zeile gültig bleibt. Setup-Backups
heißen `hyprland.lua.before-setup-<YYYYmmdd-HHMMSS>[-N]`.

## Voraussetzungen

- Hyprland mit **Lua-Config** (`hyprland.lua`), nicht nur `hyprland.conf`.
  Getestet mit Hyprland 0.57.2.
- Noctalia Shell 5.6.0, `plugin_api = 43`.
- `lua` und `luac` (Lua 5.5), `hyprctl`, `flock` aus util-linux.
- Für das Monitore-Panel: `kanshi` mit `kanshictl` und eine
  `~/.config/kanshi/config` (oder `$XDG_CONFIG_HOME/kanshi/config`), in der
  `docked`/`mobil`/`intern` die Köpfe über `make model serial` abdecken.

## Installation

Noch nicht veröffentlicht. Lokal als Symlink:

```sh
ln -s /pfad/zu/noctalia-devices \
  "${XDG_DATA_HOME:-$HOME/.local/share}/noctalia/plugins/hyprland-devices"
```

Danach das Plugin in Noctalia aktivieren. Es bringt zwei Leisten-Widgets
mit: **Maus/Touchpad** (`button`) und **Monitore** (`monitors`); jedes öffnet
sein eigenes Panel.

## Einrichtung

Beim ersten Öffnen zeigt das Panel eine Setup-Karte. **Einrichten** führt
unter dem Plugin-Lock aus:

1. Die generierte Datei anlegen, falls sie fehlt.
2. `require("noctalia-device-settings")` ans Ende von `hyprland.lua` hängen –
   nur wenn die Zeile noch nicht vorkommt. Vorher wird ein
   zeitgestempeltes Backup geschrieben.
3. Die gepatchte `hyprland.lua` mit `luac -p` prüfen, dann ersetzen und Hyprland neu laden.
4. Bis zu 6 s prüfen, ob `package.loaded["noctalia-device-settings"]` wahr
   ist.

Die Zeile steht bewusst am Ende: Hyprland führt die Datei der Reihe nach aus,
spätere `hl.device`-Blöcke gewinnen. Ein handschriftlicher Block weiter oben
wird also vom Plugin überschrieben, sobald ein Feld überschrieben ist.

Manuell, wenn die automatische Einrichtung nicht möglich ist:

```sh
touch ~/.config/hypr/noctalia-device-settings.lua
printf '\nrequire("noctalia-device-settings")\n' >> ~/.config/hypr/hyprland.lua
hyprctl reload
```

Die generierte Datei muss **direkt** in `~/.config/hypr` liegen, damit
Hyprland sie per Namen requiren kann. Ein anderer Pfad wird abgelehnt; die
Setup-Karte nennt dann den Pfad und verlangt, die Datei zu verschieben.

## Bedienung

- **Geräteliste links**: online/offline, Adresse, Zahl der Overrides. Der
  Name wird kopiert per Button.
- **Gerätetyp**: Die Touchpad-Erkennung ist eine Heuristik über den Namen.
  „Als Touchpad behandeln“ überschreibt sie pro Gerät; ein ausgeschalteter
  Schalter erzwingt Maus, „Zurück zum automatischen Typ“ entfernt die
  Festlegung. Die beiden Hyprland-Knoten
  eines physischen Geräts (`-mouse`/`-touchpad`) werden **nicht**
  zusammengelegt; das Panel zeigt nur einen Hinweis.
- **Felder**: Jede Zeile zeigt den geerbten globalen Wert (oder
  „Geräte-Standard“). **Überschreiben** startet mit dem geerbten Wert, wenn
  er passt. Der Zurück-Pfeil entfernt den Override.
- **Anwenden** ist aktiv, wenn es Änderungen gibt und das Setup geladen ist.
- **Letztes Anwenden rückgängig** stellt generierte Datei und Zustand vom
  Stand vor dem letzten Apply wieder her; die Setup-Zeile bleibt.
- **Gerät zurücksetzen** und **Alles zurücksetzen** leeren die Overrides.
  Wenn das Setup geladen ist, werden sie sofort angewendet; sonst bleiben
  sie als Entwurf stehen.
- **Verwerfen** setzt den Entwurf auf den gespeicherten Zustand zurück.

## Monitore

Das zweite Panel (`monitors`) schreibt **kein** `hyprctl keyword monitor`.
kanshi bleibt Eigentümer der Outputs; das Panel ändert ausschließlich die
`output`-Zeilen des **aktiven** Profils.

### Wie es funktioniert

1. `hyprctl monitors all -j` liefert alle Köpfe, auch deaktivierte;
   `kanshictl status` nennt das aktive Profil.
2. Der Entwurf bildet die Profilzeilen auf die Köpfe ab. Der Match-String ist
   `make model serial` (`Unknown` für leere Felder) – nie der Portname, denn
   `DP-5` wird nach dem Umstecken zu `DP-7`. Eine `disable`-Zeile gilt als
   „aus“; Köpfe ohne Zeile erben die laufenden Werte.
3. **Anwenden** prüft den Entwurf: jeder angeschlossene Kopf genau einmal,
   Positionen ganzzahlig ab 0, Modus aus `availableModes` (oder `preferred`),
   Skalierung 0,25–4, Rotation 0–7, keine Overlappung, mindestens ein
   aktiver Kopf, `eDP-1` bleibt in `docked` aktiv. Dann: Backup nach
   `backups/kanshi-<id>.conf`, nur die Output-Zeilen des Zielprofils
   ersetzen (Kopfzeile, `exec`, Kommentare und andere Profile bleiben
   byteweise), `kanshictl reload`, Ergebnis gegen `hyprctl monitors all -j`
   vergleichen.
4. Stimmt das Ergebnis, läuft ein 15-Sekunden-Fenster: **Behalten** oder
   **Zurückrollen**. Ein per `setsid` gestarteter `sh`-Watchdog stellt ohne
   Bestätigung das Backup wieder her und lädt kanshi neu – auch wenn das
   Panel oder die Shell nicht mehr offen sind. `KEEP_SECONDS = 15`,
   `WATCH_SLACK = 10` in `service.luau`.

### Bedienung

- **Karten links**: Name, Position, effektive Größe in logischen Pixeln,
  aktiv/aus. Ein Klick wählt den Kopf für die Detailspalte. Ziehen einer
  Karte auf ein Pfeilfeld eines anderen Kopfes dockt sie an dieser Kante an
  (bündig, ohne Overlap) und aktiviert sie.
- **Detailspalte**: Aktiviert, Auflösung/Refresh (`preferred` oder ein Modus
  aus `availableModes`), Skalierung in 0,25-Schritten, Rotation, X/Y als
  ganze Pixel. X/Y beziehen sich auf logische Pixel inklusive Rotation und
  Skalierung.
- **Auto Arrange**: ordnet waagerecht oder senkrecht lückenlos nach der
  aktuellen Reihenfolge an.
- **Fläche**: 20×n Raster der logischen Fläche; ein Klick auf eine Zelle
  wählt den Kopf.
- **Zurücksetzen** verwirft den Entwurf, **Anwenden** ist nur bei gültigem
  Entwurf, geladenem Profil und ohne laufende Transaktion aktiv.

### Grenzen von Drag-and-drop

`plugin_api = 43` hat keine freie Zeichenfläche mit Koordinaten:
`onPointerDown/Move/Up` gibt es nur auf `ui.pixelStream` (ab API 40), und
`ui.dragSource`/`ui.dropZone` liefern beim Drop nur Payload und Value, keine
Position. Ein echter Koordinaten-Drag bräuchte `ui.graph` mit
`onPointerMove` (ab API 29) oder `onDragEnd` (ab API 57). Deshalb sind die
Drop-Ziele feste Kantenfelder, und exakte Positionen kommen aus den
numerischen X/Y-Feldern.

### Profile

Bearbeitet wird nur das aktive Profil und nur, wenn es keine generierte
Blockdatei ist. `display-mode` schreibt Profile zwischen
`# >>> generated by display-mode` und `# <<< generated by display-mode`;
solche Profile (`alle`, `nur_intern`) werden **nie** überschrieben. Ist ein
solcher Block aktiv, zeigt das Panel eine Warnung und bietet an, den Block zu
entfernen: Backup, Block streichen, `kanshictl reload` – die statischen
Profile `docked`/`mobil` übernehmen danach wieder. Bildschirme werden dabei
nicht abgeschaltet.

### Pfade und Rückweg

| Zweck | Pfad |
| --- | --- |
| kanshi-Config | `$XDG_CONFIG_HOME/kanshi/config` bzw. `~/.config/kanshi/config` |
| Backups | `…/simon/hyprland-devices/backups/kanshi-<id>.conf` |
| Watchdog-Marker | `…/backups/kanshi-<id>.keep`, `.revert`, `.done` |

Prüfen:

```sh
kanshictl status                            # muss das bearbeitete Profil nennen
hyprctl monitors all -j | jq -r '.[] | "\(.name) \(.x),\(.y) t\(.transform) s\(.scale)"'
hyprctl configerrors                        # leer
```

Rückweg ohne Panel: `kanshi-<id>.conf` aus dem Backup-Verzeichnis über die
kanshi-Config kopieren, `kanshictl reload`.

## Sicherheit und Grenzen

- Monitore: kanshi besitzt die Outputs. Das Panel schreibt nur `output`-Zeilen
  des aktiven Profils, nie einen generierten Block, und bestätigt das
  Ergebnis über `hyprctl monitors all -j` – nicht über die Ausgabe von
  `kanshictl`. Ein falsches Layout rollt der Watchdog ohne Zutun zurück;
  das Backup bleibt für den manuellen Rückweg liegen.
- Schreibfehler, Syntaxfehler, ein fehlgeschlagenes `hyprctl reload`, eine
  ausbleibende Revision oder ein **neuer** Eintrag in `configerrors` lösen
  einen Rollback aus. Der Fehler steht mit Code im Panel, das Backup bleibt
  bei fehlgeschlagener Wiederherstellung liegen.
- Es gibt **keinen Readback** der effektiven Gerätewerte. Das Panel zeigt
  den zuletzt von ihm gespeicherten Wert; von Hand gesetzte
  `hl.device`-Blöcke kann es nicht importieren. Solche Blöcke werden beim
  Aktualisieren erkannt und gemeldet; verwaltete Felder überschreiben sie
  beim Reload, wenn die `require`-Zeile am Ende steht.
- Nur Pointer-Felder aus `HL.DeviceSpec`: `enabled`, `sensitivity`,
  `accel_profile`, `scroll_factor`, `natural_scroll`, `scroll_method`,
  `scroll_button`, `scroll_button_lock`, `scroll_points`, `left_handed`,
  `middle_button_emulation`, `tap_to_click`, `tap_and_drag`,
  `tap_button_map`, `drag_lock`, `drag_3fg`, `clickfinger_behavior`,
  `disable_while_typing`, `flip_x`, `flip_y`, `rotation`, `tags`.
- `scroll_points` wirkt nur mit `accel_profile = custom`; Format
  `<step> <punkte…>`, durch Leerzeichen getrennt.
- `flip_x`/`flip_y` haben in Hyprland 0.57.2 nur die globale
  Touchpad-Option `input:touchpad:flip_x`/`flip_y`, keine Maus-Option;
  bei einer Maus zeigt das Panel ohne Override „Geräte-Standard“.
  `middle_button_emulation` hat ebenfalls nur für Touchpads einen globalen
  Fallback.
- **Nicht** Teil dieses Plugins sind globale Input-Optionen und
  Tastatur-/Tablet-Felder: `force_no_accel`, `follow_mouse`,
  `follow_mouse_threshold`, `float_switch_override_focus`, `mouse_refocus`,
  `special_fallthrough`, `kb_*`, `tablet_*`. Dafür ist
  [hyprland-settings](https://github.com/michael-retunzew/hyprland-settings)
  zuständig, oder die Handschrift.

## Launcher, Kachel und Einstellungen

Beide Panels hängen in der Noctalia-Oberfläche, nicht mehr in
`.desktop`-Dateien:

- `/devices` und `/monitors` öffnen das jeweilige Panel; die Präfixe stehen
  in der `/`-Übersicht des Launchers. Mit
  `include_in_global_search = true` treffen auch Freitextbegriffe wie
  „maus“, „touchpad“, „sensitivity“, „bildschirm“, „layout“ oder „kanshi“.
  Beim Tippen läuft keine Datei- oder D-Bus-Abfrage, nur ein Score pro
  Suchbegriff.
- Die Control-Center-Kachel `simon/hyprland-devices:tile` zeigt die Zahl der
  erkannten Geräte (bzw. „Keine Geräte“) und öffnet beim Klick das
  Geräte-Panel. Sie liest ausschließlich `noctalia.state`; fehlt der Service,
  steht sie auf „Nicht verfügbar“ und ist deaktiviert. Einmalig hinzufügen
  unter **Einstellungen → Control Center → Home-Shortcuts**.

Drei pluginweite Einstellungen (`[[setting]]`, alle über
`noctalia.getConfig` gelesen):

| Key | Typ | Default | Grenzen | Wirkung |
| --- | --- | --- | --- | --- |
| `keep_seconds` | int | 15 | 5–120 | Bestätigungsfrist für ein angewandtes Monitor-Layout; ohne Keep rollt der Watchdog danach zurück. |
| `refresh_seconds` | int | 60 | 10–600 | Intervall, in dem der Service Geräte und Monitore im Leerlauf neu liest. |
| `default_sensitivity` | int (%) | 0 | −100–100 | Startwert für neu erkannte Geräte im Entwurf; `0` erbt weiter den Hyprland-Standard. |

Änderungen greifen über `onConfigChanged` sofort, ohne Neustart.

## Prüfen und zurückrollen

```sh
# Revision, die Hyprland gerade geladen hat
hyprctl repl 'return NOCTALIA_DEVICE_REVISION'

# Fehler nach dem Apply
hyprctl configerrors -j

# Gespeicherte Revision
jq -r .revision \
  ~/.local/state/noctalia/plugins/data/simon/hyprland-devices/state.json
```

Die Revision aus `state.json` muss der Antwort von `hyprctl repl`
entsprechen; `configerrors` darf keine neuen Einträge haben.

Rückweg:

1. Panel: **Letztes Anwenden rückgängig**.
2. Manuell: `apply-<revision>.lua` aus dem Backup-Verzeichnis über
   `noctalia-device-settings.lua` kopieren, `apply-<revision>.json` über
   `state.json`, dann `hyprctl reload`.
3. Setup rückgängig: neuestes `hyprland.lua.before-setup-*` über
   `hyprland.lua` kopieren (bei einem Symlink das Ziel), dann
   `hyprctl reload`.

## Deinstallation

1. Overrides zurücksetzen oder letztes Apply rückgängig machen.
2. `require("noctalia-device-settings")` aus `hyprland.lua` entfernen
   (oder das Setup-Backup zurückkopieren) und die generierte Datei löschen.
3. Symlink unter `~/.local/share/noctalia/plugins/hyprland-devices` löschen.
4. Optional das Datenverzeichnis
   `~/.local/state/noctalia/plugins/data/simon/hyprland-devices` löschen.
5. `hyprctl reload`.

## Tests

```sh
bash tests/run.sh
```

Der Lauf prüft: alle `.lua`/`.luau`-Dateien mit `luac -p`, das Manifest,
Katalog/Validierung/Migration, die generierte Datei (laden, Werte,
Escaping, Feldfolge), beide Übersetzungsdateien, das Panel gegen eine
Fake-UI, den Service gegen einen Fake-Host (Apply, Rollback bei Timeout und
neuem Config-Fehler, Revert, Setup, Custom-Pfad, Refresh, Settings), die
kanshi-Logik (`lib/monitor.luau`: Modi, Matching, Coverage, Geometrie,
Profil-Umschreiben, Validierung, Verifikation), das Monitore-Panel gegen eine
Fake-UI, den Service mit Monitor-Apply, Keep, Timeout-Rollback und
Watchdog-Fallback, beide Launcher-Provider und die Kachel gegen einen
Fake-Host. `lib/setup.lua` läuft gegen echte temporäre Configs. Stand
2026-12-01: 659 Prüfungen, 0 Fehler.

## Getestet mit

- Hyprland 0.57.2 (Lua-Config)
- Noctalia Shell 5.6.0, `plugin_api = 43`
- Lua 5.5.1, `luac` 5.5.1
- Arch Linux, x86_64

## Lizenz

MIT – siehe [LICENSE](LICENSE).

`lib/setup.lua` ist an `setup.lua` aus dem MIT-lizenzierten
[hyprland-settings](https://github.com/michael-retunzew/hyprland-settings)
von michael-retunzew angelehnt (Backup, Syntaxprüfung, atomarer Ersatz).
Idee und Referenz für das Datei-/Reload-Muster stammen von dort; dieses
Plugin ist eigenständig und nutzt dessen Code nicht zur Laufzeit.
