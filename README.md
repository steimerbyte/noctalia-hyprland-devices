# Hyprland Devices

Ein Noctalia-Panel, das Maus und Touchpad **getrennt** konfiguriert – statt
`hl.device({ ... })`-Blöcke von Hand in Hyprlands Lua-Config zu pflegen.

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

## Installation

Noch nicht veröffentlicht. Lokal als Symlink:

```sh
ln -s /pfad/zu/noctalia-devices \
  "${XDG_DATA_HOME:-$HOME/.local/share}/noctalia/plugins/hyprland-devices"
```

Danach das Plugin in Noctalia aktivieren und das Panel einmal öffnen.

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

## Sicherheit und Grenzen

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
neuem Config-Fehler, Revert, Setup, Custom-Pfad, Refresh) und `lib/setup.lua`
gegen echte temporäre Configs. Stand 2026-11-30: 405 Prüfungen, 0 Fehler.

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
