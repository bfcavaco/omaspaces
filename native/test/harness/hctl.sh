#!/usr/bin/env bash
# hyprctl for the NESTED instance only. Every call re-checks (lib.sh
# nested_sig) that the recorded signature is the harness instance: not a live
# signature, lock pid == recorded pid, and that pid runs conf/hyprland.lua.
#   hctl.sh -j monitors
#   hctl.sh dispatch 'hl.dsp.focus({ workspace = 21 })'   (0.57 + Lua: Lua syntax only)
#   hctl.sh eval 'hl.config({ animations = { enabled = false } })'
#   hctl.sh plugin load /abs/path/plugin.so                (later steps; never on live)
set -euo pipefail
source "$(dirname "$(readlink -f "$0")")/lib.sh"
hctl "$@"
