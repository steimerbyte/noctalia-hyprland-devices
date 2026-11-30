#!/usr/bin/env bash
# lib/setup.lua against a scratch Hyprland config: add once, present twice,
# backup, conf-only refusal, syntax refusal, symlink kept.
set -euo pipefail
cd "$(dirname "$0")/.."
repo="$PWD"
setup="$repo/lib/setup.lua"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

failures=0
ok() { echo "ok   $*"; }
fail() { echo "FAIL $*"; failures=$((failures + 1)); }
expect() { if [ "$2" = "$3" ]; then ok "$1"; else fail "$1 (got '$2', want '$3')"; fi; }

backup_count() { find "$1" -maxdepth 1 -name 'hyprland.lua.before-setup-*' 2>/dev/null | wc -l; }

run_setup() { # <conf> <settings> <module> <backups>
  set +e
  out="$(flock -w 10 "$tmp/lock" lua "$setup" "$1" "$2" "$3" "$4" 2>"$tmp/stderr")"
  code=$?
  set -e
}

# --- add once ---------------------------------------------------------------
mkdir -p "$tmp/hypr" "$tmp/backups"
conf="$tmp/hypr/hyprland.lua"
printf -- '-- hand written\nhl.device({ name = "old" })\n' > "$conf"
cp "$conf" "$tmp/original.lua"
settings="$tmp/hypr/noctalia-device-settings.lua"

run_setup "$conf" "$settings" noctalia-device-settings "$tmp/backups"
expect "setup exits 0" "$code" "0"
expect "setup prints added" "$out" "added"
expect "one backup" "$(backup_count "$tmp/backups")" "1"
if cmp -s "$tmp/backups"/hyprland.lua.before-setup-* "$tmp/original.lua"; then ok "backup is the original"; else fail "backup is the original"; fi
if grep -qF 'require("noctalia-device-settings")' "$conf"; then ok "require line added"; else fail "require line added"; fi
if grep -qF 'hl.device({ name = "old" })' "$conf"; then ok "old content kept"; else fail "old content kept"; fi
if luac -p "$conf" 2>/dev/null; then ok "new config parses"; else fail "new config parses"; fi
if [ -f "$settings" ]; then ok "generated file created"; else fail "generated file created"; fi
if [ ! -e "$conf.hd-tmp" ]; then ok "no temp file left"; else fail "no temp file left"; fi

# --- second run is a no-op -------------------------------------------------
hash_before="$(sha256sum "$conf" | cut -d' ' -f1)"
run_setup "$conf" "$settings" noctalia-device-settings "$tmp/backups"
expect "second run exits 0" "$code" "0"
expect "second run prints present" "$out" "present"
expect "still one backup" "$(backup_count "$tmp/backups")" "1"
expect "file unchanged" "$(sha256sum "$conf" | cut -d' ' -f1)" "$hash_before"

# --- conf-only refuses -----------------------------------------------------
mkdir -p "$tmp/confonly"
printf 'input { sensitivity = 0.5 }\n' > "$tmp/confonly/hyprland.conf"
run_setup "$tmp/confonly/hyprland.lua" "$tmp/confonly/settings.lua" noctalia-device-settings "$tmp/backups2"
expect "conf-only exits 3" "$code" "3"
if grep -qi "Lua" "$tmp/stderr"; then ok "conf-only message names Lua"; else fail "conf-only message names Lua"; fi
if [ ! -e "$tmp/confonly/settings.lua" ]; then ok "conf-only writes nothing"; else fail "conf-only writes nothing"; fi

# --- broken config is left alone ------------------------------------------
mkdir -p "$tmp/broken"
conf="$tmp/broken/hyprland.lua"
printf 'hl.device({\n' > "$conf"
cp "$conf" "$tmp/broken/original.lua"
run_setup "$conf" "$tmp/broken/settings.lua" noctalia-device-settings "$tmp/backups3"
expect "broken config exits 4" "$code" "4"
if cmp -s "$conf" "$tmp/broken/original.lua"; then ok "broken config unchanged"; else fail "broken config unchanged"; fi
if [ ! -e "$conf.hd-tmp" ]; then ok "broken config leaves no temp"; else fail "broken config leaves no temp"; fi

# --- symlinked config keeps the link --------------------------------------
mkdir -p "$tmp/link" "$tmp/real"
conf="$tmp/link/hyprland.lua"
printf -- '-- real\n' > "$tmp/real/hyprland.lua"
ln -s "$tmp/real/hyprland.lua" "$conf"
run_setup "$conf" "$tmp/real/settings.lua" noctalia-device-settings "$tmp/backups4"
expect "symlink setup exits 0" "$code" "0"
if [ -L "$conf" ]; then ok "symlink kept"; else fail "symlink kept"; fi
if grep -qF 'require("noctalia-device-settings")' "$tmp/real/hyprland.lua"; then ok "symlink target updated"; else fail "symlink target updated"; fi

# --- module names with a dash and an empty config -------------------------
mkdir -p "$tmp/dash"
conf="$tmp/dash/hyprland.lua"
: > "$conf"
run_setup "$conf" "$tmp/dash/my-settings.lua" my-module "$tmp/backups5"
expect "dash module exits 0" "$code" "0"
if grep -qF 'require("my-module")' "$conf"; then ok "dash module required"; else fail "dash module required"; fi
if [ -z "$(sed -n '1p' "$conf")" ] && sed -n '2p' "$conf" | grep -qF "Added by Hyprland Devices"; then
  ok "empty config starts with a blank line"
else
  fail "empty config starts with a blank line"
fi

# --- no config at all ------------------------------------------------------
run_setup "$tmp/none/hyprland.lua" "$tmp/none/settings.lua" noctalia-device-settings "$tmp/backups6"
expect "missing config exits 3" "$code" "3"

if [ "$failures" -ne 0 ]; then
  echo "setup_test: $failures failure(s)"
  exit 1
fi
echo "ok   setup_test"
