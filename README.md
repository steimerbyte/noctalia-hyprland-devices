# Hyprland Devices

Ein Noctalia-Panel, das Maus und Touchpad **getrennt** konfiguriert — statt
`hl.device({ ... })`-Blöcke von Hand in Hyprlands Lua-Config zu schreiben.

## Warum

Hyprland erlaubt pro Eingabegerät eigene Werte (`sensitivity`,
`accel_profile`, `scroll_factor`, `natural_scroll`, Tap-to-Click, …). Die
Werte gelten aber nur beim Config-Load; zur Laufzeit gibt es keinen
Lese-/Schreibweg. Ein GUI muss deshalb eine Lua-Datei erzeugen, die beim
Reload geladen wird. Genau das macht dieses Plugin: Es schreibt eine
separate Datei, die einmal per `require(...)` eingebunden wird, und lässt
Hyprlands eigene globale Einstellungen als Fallback stehen.

## Geplant

- Geräteliste aus `hyprctl devices -j` (Mäuse, Touchpads; auch gerade
  nicht angeschlossene Geräte bleiben konfigurierbar).
- Pro Gerät alle pointer-relevanten Felder aus `HL.DeviceSpec`:
  `enabled`, `sensitivity`, `accel_profile`, `scroll_factor`,
  `natural_scroll`, `scroll_method`, `scroll_button`,
  `scroll_button_lock`, `scroll_points`, `left_handed`,
  `middle_button_emulation`, `tap_to_click`, `tap_and_drag`,
  `tap_button_map`, `drag_lock`, `drag_3fg`, `clickfinger_behavior`,
  `disable_while_typing`, `flip_x`, `flip_y`, `rotation`, `tags`.
- Jede Zeile ist standardmäßig „global erben“; erst ein Override landet in
  der erzeugten Datei.
- Sicheres Anwenden: atomar schreiben, `luac -p`, `hyprctl reload`,
  Revision per `hyprctl repl` prüfen, bei Fehlern automatisch zurückrollen.
- Einmalige Einrichtung: `require("noctalia-device-settings")` wird mit
  Backup und Syntaxprüfung an `hyprland.lua` angehängt.
- Deutsch/Englisch.

## Voraussetzungen

- Hyprland mit **Lua-Config** (nicht `hyprland.conf`), getestet mit 0.57.2.
- Noctalia Shell 5.6.0 / `plugin_api = 43`.
- `lua`/`luac` (Lua 5.5), `hyprctl`, `flock` (util-linux).

## Installation

Noch nicht veröffentlicht. Lokal:

```sh
ln -s /path/to/noctalia-hyprland-devices \
  "${XDG_DATA_HOME:-$HOME/.local/share}/noctalia/plugins/hyprland-devices"
```

Danach in Noctalia aktivieren, das Panel einmal öffnen und **Set up**
drücken. Das Plugin hängt `require("noctalia-device-settings")` an
`~/.config/hypr/hyprland.lua` an (Backup unter dem Plugin-Datenverzeichnis)
und lädt Hyprland neu.

## Grenzen

- Nur Pointer-Geräte; Tastatur- und Tablet-spezifische Felder sind nicht
  enthalten.
- Pro Gerät gibt es in Hyprland **keinen Readback**. Das Panel zeigt
  deshalb den zuletzt von ihm gespeicherten Wert; von Hand gesetzte
  `hl.device`-Blöcke kann es nicht importieren. Solche Blöcke werden
  erkannt und gemeldet; die hier verwalteten Felder überschreiben sie beim
  Reload.
- Globale Input-Optionen bleiben Sache des Plugins `hyprland-settings`.

## Lizenz

MIT — siehe [LICENSE](LICENSE).
