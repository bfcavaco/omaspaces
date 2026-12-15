#!/usr/bin/env bash
# T16 follow: hl.plugin.omaspaces.follow(), called by a workspace bind after its switch, moves
# the selection to the focused monitor's active tile while the overview is open. Hyprland has no
# event for a switch to the workspace already shown, so without the call the selection stays
# where the arrows put it (CTRL + ALT + 2 on 2 in the mosaic did nothing).
#
# Scene m1 plus foot windows on 12 and 13. Binds of this test: CTRL + ALT + 1 switches to 11
# and calls follow, CTRL + ALT + 3 switches to 13 and calls follow.
# Checks:
#   gap          open on 11, Right Right (13 selected), a bare dispatch to 11: the selection
#                stays on 13 (the gap this fixes; no Hyprland event)
#   same         the same, then follow(): 11 selected, shown, OPEN
#   bind-same    open on 11, Right Right, CTRL + ALT + 1: 11 selected, OPEN, 11 shown
#   bind-other   open on 11, CTRL + ALT + 3: 13 selected and shown, OPEN (follow after a real
#                switch changes nothing)
#   closed       follow() while CLOSED returns false and opens nothing
#   usage: t16_follow.sh PLUGIN.so [--quick|--full]   (both run the same checks)
set -uo pipefail
source "$(dirname "$(readlink -f "$0")")/lib/acc.sh"
acc_init T16 "$@"

extra=$(acc_extra t16 <<'LUAEOF'
hl.window_rule({ name = "t16-a", match = { class = "^t16-a$" }, workspace = "12 silent" })
hl.window_rule({ name = "t16-b", match = { class = "^t16-b$" }, workspace = "13 silent" })
local function go(id)
  return function()
    hl.dispatch(hl.dsp.focus({ workspace = tostring(id) }))
    local p = hl.plugin and hl.plugin.omaspaces
    if p and p.follow then pcall(p.follow) end
  end
end
hl.bind("CTRL + ALT + 1", go(11))
hl.bind("CTRL + ALT + 3", go(13))
LUAEOF
)
acc_scene m1 "$extra"
client keeper-ptr "$T/vptr" sleep 600000
for c in a b; do client "t16$c" foot --app-id="t16-$c" sh -c 'exec cat > /dev/null'; done
for c in a b; do [[ -n $(acc_wait_class "t16-$c" 10) ]] || acc_error "window t16-$c did not map"; done
hc dispatch 'hl.dsp.focus({ workspace = "11" })' > /dev/null; sleep 0.5
acc_load

sel() { acc_dump | grep -a '^selection ' | sed -E 's/.* ws=([0-9-]+) .* shown=([01]).*/\1 \2/'; }
open_ov() {
  [[ $(acc_state) == CLOSED ]] || { kb Escape > /dev/null 2>&1; acc_waitstate CLOSED 3 > /dev/null; }
  hc dispatch 'hl.dsp.focus({ workspace = "11" })' > /dev/null; sleep 0.4
  hc omaspaces open > /dev/null; [[ $(acc_waitstate OPEN 3) == OPEN ]] || acc_error "the overview did not open"; sleep 0.4
}
keys() { kb "$@" > /dev/null 2>&1; sleep 0.6; }
is() {  # NAME WS SHOWN ACTIVE
  local w s a st
  read -r w s <<< "$(sel)"; a=$(acc_active_ws NESTED-1); st=$(acc_state)
  acc_check "$1" "$([[ $w == "$2" && $s == "$3" && $a == "$4" && $st == OPEN ]]; echo $?)" \
    "selected $w shown=$s (want $2 $3); NESTED-1 shows $a ($4); $st"
}

open_ov
keys Right Right
hc dispatch 'hl.dsp.focus({ workspace = "11" })' > /dev/null; sleep 0.4
is gap 13 1 11
hc eval 'hl.plugin.omaspaces.follow()' > /dev/null; sleep 0.4
is same 11 1 11

open_ov
keys Right Right
keys ctrl+alt+1
is bind-same 11 1 11

open_ov
keys ctrl+alt+3
is bind-other 13 1 13

kb Escape > /dev/null 2>&1; acc_waitstate CLOSED 3 > /dev/null; sleep 0.4
r=$(hc eval 'assert(hl.plugin.omaspaces.follow() == false)' 2>&1); sleep 0.3
st=$(acc_state)
acc_check closed "$([[ $r == ok* && $st == CLOSED ]]; echo $?)" "follow() while closed: $r; state $st"

c=$(acc_clean)
acc_check clean "$([[ $c == clean ]]; echo $?)" "$c"
acc_health health
acc_done
