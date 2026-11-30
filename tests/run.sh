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
assert m["version"] == "0.1.0", m["version"]
assert m["plugin_api"] == 43, m["plugin_api"]
assert m["icon"] == "mouse", m["icon"]
assert [s["key"] for s in m["setting"]] == ["settings_path", "config_path"]
assert m["service"][0]["entry"] == "service.luau"
assert m["panel"][0]["entry"] == "panel.luau"
assert m["panel"][0]["width"] > 0 and m["panel"][0]["height"] > 0
assert m["widget"][0]["entry"] == "widget.luau"
for s in m["setting"]:
    assert s["extensions"] == [".lua"], s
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

echo "== service =="
lua tests/service_test.lua

echo "== setup =="
bash tests/setup_test.sh

echo "ALL TESTS PASSED"
