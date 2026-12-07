#!/usr/bin/env bash
# symgate.sh PLUGIN.so [HYPRLAND_BIN]
#
# Fails if the plugin:
#   1. holds a private (LOCAL or non-dynamic) copy of any data object that Hyprland exports
#      (singletons such as g_pHyprRenderer, inline variables such as Log::logger, their init
#      guards). With such a copy the plugin would read a null pointer instead of Hyprland's
#      object (F20: what -fvisibility=hidden does);
#   2. does not export pluginAPIVersion, pluginInit and pluginExit;
#   3. exports any symbol of its own namespace (omaspaces::): everything of ours must be
#      hidden, so nothing of ours can interpose on or be interposed by another object.
set -euo pipefail
so=${1:?usage: symgate.sh PLUGIN.so [HYPRLAND_BIN]}
hl=${2:-/usr/bin/Hyprland}
[[ -f $so ]] || { echo "symgate: FAIL: $so not found" >&2; exit 1; }

mapfile -t hlsyms < <(nm -D --defined-only "$hl" | awk '$2 ~ /^[uBDV]$/ {print $3}' | sort -u)
mapfile -t defs < <(nm --defined-only "$so" 2>/dev/null | awk '$2 ~ /^[uBDVbdv]$/ {print $3}' | sort -u)
mapfile -t dyns < <(nm -D --defined-only "$so" | awk '$2 ~ /^[uBDV]$/ {print $3}' | sort -u)
bad=$(comm -12 <(printf '%s\n' "${hlsyms[@]}") <(printf '%s\n' "${defs[@]}") | comm -23 - <(printf '%s\n' "${dyns[@]}") || true)
if [[ -n $bad ]]; then
  echo "symgate: FAIL: private copies of Hyprland globals:" >&2
  printf '  %s\n' $bad | c++filt >&2
  exit 1
fi

exports=$(nm -D --defined-only "$so" | awk '{print $3}')
for f in pluginAPIVersion pluginInit pluginExit; do
  grep -qx "$f" <<< "$exports" || { echo "symgate: FAIL: $f not exported" >&2; exit 1; }
done

ours=$(nm -DC --defined-only "$so" | grep -E ' omaspaces::| \(anonymous namespace\)::' || true)
if [[ -n $ours ]]; then
  echo "symgate: FAIL: symbols of ours are exported (open the namespace with OMASPACES_NS):" >&2
  printf '%s\n' "$ours" | head -20 >&2
  exit 1
fi

echo "symgate: OK ($(comm -12 <(printf '%s\n' "${hlsyms[@]}") <(printf '%s\n' "${dyns[@]}") | wc -l) Hyprland globals bound through .dynsym, no symbol of ours exported)"
