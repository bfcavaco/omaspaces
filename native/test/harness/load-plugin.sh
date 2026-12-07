#!/usr/bin/env bash
# Load an Omaspaces native build into THIS harness instance (never the live
# session: every hyprctl call goes through the guarded hctl), make ALT + Up
# call hl.plugin.omaspaces.toggle() there (binds.log keeps getting its line),
# and optionally set plugin options.
#   usage: [HARNESS_INSTANCE=name] load-plugin.sh [--no-bind] [--opt name=value]... PLUGIN.so
#     --opt debug_timing=1      hl.config({ plugin = { omaspaces = { debug_timing = 1 } } })
#   unload: hctl.sh plugin unload PLUGIN.so   (or unload-plugin.sh)
set -euo pipefail
source "$(dirname "$(readlink -f "$0")")/lib.sh"

bind=1; opts=()
while [[ $# -gt 1 ]]; do
  case "$1" in
    --no-bind) bind=0; shift ;;
    --opt) [[ ${2:-} =~ ^[a-z_]+=[A-Za-z0-9.,_-]+$ ]] || die "bad --opt '${2:-}' (name=value)"; opts+=("$2"); shift 2 ;;
    *) die "unknown argument '$1'" ;;
  esac
done
[[ $# -eq 1 ]] || die "usage: load-plugin.sh [--no-bind] [--opt name=value]... PLUGIN.so"
so=$(readlink -f "$1")
[[ -f $so && $so == *.so ]] || die "not a plugin file: $1"
nested_sig > /dev/null

if hctl -j plugin list 2>/dev/null | python3 -c 'import json,sys
d=json.load(sys.stdin)
sys.exit(0 if any(p.get("name")=="omaspaces-native" for p in (d if isinstance(d,list) else [])) else 1)' 2>/dev/null; then
  die "an omaspaces-native build is already loaded in instance '$INSTANCE' (unload it first)"
fi

out=$(hctl plugin load "$so" 2>&1 || true)
note "plugin load: $out"
listed=$(hctl -j plugin list | python3 -c 'import json,sys
d=json.load(sys.stdin)
for p in (d if isinstance(d,list) else []):
    if p.get("name")=="omaspaces-native": print(p.get("description",""))')
[[ -n $listed ]] || die "the build is not listed after the load: see $LOGS/hyprland.stdout.log"
note "loaded: $listed"
echo "$so" > "$STATE/plugin.path"

for o in "${opts[@]}"; do
  k=${o%%=*}; v=${o#*=}
  [[ $v =~ ^-?[0-9]+(\.[0-9]+)?$ ]] || v="\"$v\""
  hctl eval "hl.config({ plugin = { omaspaces = { $k = $v } } })" > /dev/null
  note "option $k = $v"
done

if (( bind )); then
  hctl eval 'HARNESS_ALT_UP = "omaspaces"' > /dev/null
  # Also for a config reload (touch conf/hyprland.lua), which re-reads extra.lua.
  grep -qxF 'HARNESS_ALT_UP = "omaspaces"' "$CONF/extra.lua" 2>/dev/null || echo 'HARNESS_ALT_UP = "omaspaces"' >> "$CONF/extra.lua"
  note "ALT + Up now also calls hl.plugin.omaspaces.toggle() in instance '$INSTANCE'"
fi
echo "$so"
