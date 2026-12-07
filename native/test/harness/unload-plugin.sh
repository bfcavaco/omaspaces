#!/usr/bin/env bash
# Unload the Omaspaces native build that load-plugin.sh loaded into THIS
# harness instance (guarded hctl only), and check it is gone.
#   usage: [HARNESS_INSTANCE=name] unload-plugin.sh [PLUGIN.so]
set -euo pipefail
source "$(dirname "$(readlink -f "$0")")/lib.sh"

so=${1:-$(read_state plugin.path || true)}
[[ -n $so ]] || die "no plugin path given or recorded"
so=$(readlink -f "$so")
out=$(hctl plugin unload "$so" 2>&1 || true)
note "plugin unload: $out"
if hctl -j plugin list | python3 -c 'import json,sys
d=json.load(sys.stdin)
sys.exit(0 if any(p.get("name")=="omaspaces-native" for p in (d if isinstance(d,list) else [])) else 1)'; then
  die "omaspaces-native is still listed"
fi
rm -f "$STATE/plugin.path"
note "unloaded $so"
