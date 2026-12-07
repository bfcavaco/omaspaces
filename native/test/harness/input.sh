#!/usr/bin/env bash
# Keyboard and pointer input for the NESTED Hyprland only: virtual devices
# created on the nested Wayland socket (zwp_virtual_keyboard_v1 via wtype,
# zwlr_virtual_pointer_v1 via tools/vptr). The live compositor never sees them.
#   input.sh key WTYPE-ARGS...       e.g. input.sh key -M alt -k Up -m alt
#                                         input.sh key -M alt -k Up -m alt -s 40 -M alt -k Up -m alt
#   input.sh type TEXT               type a string into the focused window
#   input.sh move X Y                absolute pointer move, layout coordinates
#   input.sh click [BTN] [X Y]       BTN: left (default) | right | middle
#   input.sh ptr VPTR-COMMANDS...    raw tools/vptr commands (abs/rel/down/up/click/scroll/sleep)
set -euo pipefail
source "$(dirname "$(readlink -f "$0")")/lib.sh"

# Hyprland maps absolute virtual-pointer motion onto the bounding box of all
# enabled monitors (logical coordinates). Prints: minx miny width height
layout_box() {
  hctl -j monitors | python3 -c '
import json, sys
m = [x for x in json.load(sys.stdin) if not x.get("disabled")]
x0 = min(x["x"] for x in m); y0 = min(x["y"] for x in m)
x1 = max(x["x"] + round(x["width"] / x["scale"]) for x in m)
y1 = max(x["y"] + round(x["height"] / x["scale"]) for x in m)
print(x0, y0, x1 - x0, y1 - y0)'
}
abs_args() {  # X Y -> "abs x y w h" for vptr
  read -r x0 y0 w h < <(layout_box)
  echo "abs $(( $1 - x0 )) $(( $2 - y0 )) $w $h"
}

VPTR="$TOOLS_BIN/vptr"
cmd="${1:-}"; [[ $# -gt 0 ]] && shift
case "$cmd" in move|click|ptr) ensure_vptr ;; esac
case "$cmd" in
  key)   exec "$HARNESS_SRC/run-client.sh" -f wtype "$@" ;;
  type)  exec "$HARNESS_SRC/run-client.sh" -f wtype -- "$*" ;;
  move)  [[ $# -eq 2 ]] || die "move X Y"
         # shellcheck disable=SC2046
         exec "$HARNESS_SRC/run-client.sh" -f "$VPTR" $(abs_args "$1" "$2") ;;
  click) btn=left
         [[ ${1:-} =~ ^(left|right|middle)$ ]] && { btn=$1; shift; }
         if [[ $# -eq 2 ]]; then
           # shellcheck disable=SC2046
           exec "$HARNESS_SRC/run-client.sh" -f "$VPTR" $(abs_args "$1" "$2") click "$btn"
         fi
         exec "$HARNESS_SRC/run-client.sh" -f "$VPTR" click "$btn" ;;
  ptr)   exec "$HARNESS_SRC/run-client.sh" -f "$VPTR" "$@" ;;
  *)     die "usage: input.sh key|type|move|click|ptr ..." ;;
esac
