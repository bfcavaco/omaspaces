#!/usr/bin/env bash
# Screenshot of the nested Hyprland with grim (screencopy on the nested socket).
#   shot.sh [OUTPUT|all] [FILE.png] [GRIM ARGS...]
#     default: all outputs -> out/shot-<HHMMSS.mmm>-<output>.png ; prints the path
#     e.g. shot.sh NESTED-1 /tmp/x.png -c    (-c: include the cursor)
set -euo pipefail
source "$(dirname "$(readlink -f "$0")")/lib.sh"
client_env

out="${1:-all}"; [[ $# -gt 0 ]] && shift
file=""
if [[ $# -gt 0 && $1 != -* ]]; then file="$1"; shift; fi
[[ -n $file ]] || file="$OUT/shot-$(date +%H%M%S.%3N)-$out.png"
args=()
[[ $out != all ]] && args+=(-o "$out")
env -i "${CLIENT_ENV[@]}" grim "${args[@]}" "$@" "$file"
echo "$file"
