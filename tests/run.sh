#!/usr/bin/env bash
# All checks: Lua syntax, catalog/draft/state, generated file, translations,
# panel rendering, the service against a fake host, the setup patcher.
set -euo pipefail
cd "$(dirname "$0")/.."

echo "== syntax =="
while IFS= read -r file; do
  luac -p "$file"
done < <(find . -path ./tests/.build -prune -o \( -name '*.lua' -o -name '*.luau' \) -print | sort)
echo "ok   all .lua/.luau files parse"

echo "== manifest =="
python3 - <<'PY'
import tomllib
with open("plugin.toml", "rb") as f:
    m = tomllib.load(f)
assert m["id"] == "simon/hyprland-devices", m["id"]
assert m["version"] == "0.2.3", m["version"]
assert m["plugin_api"] == 43, m["plugin_api"]
assert m["icon"] == "mouse", m["icon"]
assert [s["key"] for s in m["setting"]] == [
    "settings_path", "config_path", "keep_seconds", "refresh_seconds", "default_sensitivity",
], m["setting"]
assert m["service"][0]["entry"] == "service.luau"
assert [p["entry"] for p in m["panel"]] == ["panel.luau", "monitors.luau"], m["panel"]
for panel in m["panel"]:
    assert panel["width"] > 0 and panel["height"] > 0
assert [w["entry"] for w in m["widget"]] == ["widget.luau", "widget-monitors.luau"], m["widget"]
assert [(p["prefix"], p["glyph"], p["include_in_global_search"]) for p in m["launcher_provider"]] == [
    ("devices", "mouse", True), ("monitors", "device-desktop", True),
], m["launcher_provider"]
assert [p["entry"] for p in m["launcher_provider"]] == [
    "launcher-devices.luau", "launcher-monitors.luau",
], m["launcher_provider"]
assert [(s["id"], s["entry"]) for s in m["shortcut"]] == [("tile", "tile.luau")], m["shortcut"]
for s in m["setting"]:
    if s["type"] == "file":
        assert s["extensions"] == [".lua"], s
    if s["type"] == "int":
        assert s["min"] <= s["default"] <= s["max"], s
entries = [e["id"] for kind in ("panel", "widget", "shortcut", "launcher_provider") for e in m.get(kind, [])]
assert len(entries) == len(set(entries)), "duplicate entry id: %s" % entries
print("ok   plugin.toml parses and names every entry")
PY

echo "== catalog, draft, state =="
lua tests/schema_test.lua

echo "== generated file =="
lua tests/render_test.lua

echo "== translations =="
lua tests/translations_test.lua

echo "== panel =="
lua tests/panel_test.lua

echo "== monitors =="
lua tests/monitor_test.lua
lua tests/monitors_test.lua

echo "== launcher and tile =="
lua tests/launcher_test.lua

echo "== service =="
lua tests/service_test.lua

echo "== setup =="
bash tests/setup_test.sh

echo "ALL TESTS PASSED"
