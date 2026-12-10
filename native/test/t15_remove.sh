#!/usr/bin/env bash
# T15 remove (M3b): Delete in the overview removes the selected workspace through the Lua global
# omaspaces_remove(monitor_id, workspace_id) of the configuration.
#
# Scene m1 plus foot windows t15-a on 12, t15-b on 13, t15-c on 14, t15-g on 27 (a guest of
# NESTED-1). T15_LUA=file uses that file's omaspaces_remove (a person's own, for example) in
# place of the small one below; with it, o.add_desktop() must exist for the kept case.
# Checks:
#   later        11 shown, 12 selected: its windows join 11, 13 -> 12, 14 -> 13; 11 stays shown,
#                11 is selected, the overview stays OPEN
#   shown-moves  a window's workspace shown (12), 11 removed: 12 -> 11 and 11 is shown
#   modifiers    Shift+Delete, Ctrl+Delete do nothing
#   hidden       with the selection hidden, Delete only shows it
#   guest        the guest 27's windows join the tile before it
#   kept         (T15_LUA only) an empty desktop kept by a persistent rule goes
#   refused      omaspaces_remove returns false: nothing moves, the selection stays
#   missing      without the function: nothing moves, no crash
#   burst        Delete four times at once and Escape: CLOSED, healthy
#   usage: t15_remove.sh PLUGIN.so [--quick|--full]   (both run the same checks)
set -uo pipefail
source "$(dirname "$(readlink -f "$0")")/lib/acc.sh"
acc_init T15 "$@"

LUA=$(mktemp)
if [[ -n ${T15_LUA:-} ]]; then cat "$T15_LUA" > "$LUA"; else cat > "$LUA" <<'LUAEOF'
function omaspaces_remove(mon, id)
  local monitor
  for _, m in ipairs(hl.get_monitors()) do if m.id == mon then monitor = m end end
  if not monitor then return false end
  local block, map = (monitor.active_workspace.id - 1) // 10, {}
  if (id - 1) // 10 ~= block then
    map[id] = block * 10 + 5
  else
    map[id] = math.max(id - 1, block * 10 + 1)
    for k = id + 1, block * 10 + 10 do map[k] = k - 1 end
  end
  local moves = {}
  for _, w in ipairs(hl.get_windows()) do
    local to = w.workspace and map[w.workspace.id]
    if to and to ~= w.workspace.id then moves[#moves + 1] = { w.address, to } end
  end
  for _, m in ipairs(moves) do
    hl.dispatch(hl.dsp.window.move({ workspace = tostring(m[2]), follow = false, window = "address:" .. m[1] }))
  end
  local to = map[monitor.active_workspace.id]
  if to then hl.dispatch(hl.dsp.focus({ workspace = tostring(to) })) end
  return true
end
LUAEOF
fi
extra=$(acc_extra t15 <<LUAEOF
hl.window_rule({ name = "t15-a", match = { class = "^t15-a\$" }, workspace = "12 silent" })
hl.window_rule({ name = "t15-b", match = { class = "^t15-b\$" }, workspace = "13 silent" })
hl.window_rule({ name = "t15-c", match = { class = "^t15-c\$" }, workspace = "14 silent" })
hl.window_rule({ name = "t15-g", match = { class = "^t15-g\$" }, workspace = "27 silent" })
$(cat "$LUA")
LUAEOF
)
rm -f "$LUA"
acc_scene m1 "$extra"
client keeper-ptr "$T/vptr" sleep 600000
for c in a b c g; do client "t15$c" foot --app-id="t15-$c" sh -c 'exec cat > /dev/null'; done
for c in a b c g; do [[ -n $(acc_wait_class "t15-$c" 10) ]] || acc_error "window t15-$c did not map"; done
hc dispatch 'hl.dsp.workspace.move({ workspace = "27", monitor = "NESTED-1" })' > /dev/null
hc dispatch 'hl.dsp.focus({ workspace = "11" })' > /dev/null; sleep 0.5
acc_load

places() {  # "a=12 b=13 ..." of our windows
  hc -j clients | python3 -I -c 'import json,sys
print(" ".join(sorted("%s=%s" % (c["class"][4:], c["workspace"]["id"]) for c in json.load(sys.stdin) if c["class"].startswith("t15-"))))'
}
wsids() { hc -j workspaces | python3 -I -c 'import json,sys; print(" ".join(str(i) for i in sorted(w["id"] for w in json.load(sys.stdin) if w["monitor"] == "NESTED-1")))'; }
sel() { acc_field ws "$(acc_dump | grep -a '^selection ')"; }
open_ov() { hc omaspaces open > /dev/null; [[ $(acc_waitstate OPEN 3) == OPEN ]] || acc_error "the overview did not open"; sleep 0.4; }
close_ov() { kb Escape > /dev/null 2>&1; acc_waitstate CLOSED 3 > /dev/null; sleep 0.5; }
keys() { kb "$@" > /dev/null 2>&1; sleep 0.8; }
is() {  # NAME PLACES ACTIVE SELECTED
  local p a s st
  p=$(places); a=$(acc_active_ws NESTED-1); s=$(sel); st=$(acc_state)
  acc_check "$1" "$([[ $p == "$2" && $a == "$3" && $s == "$4" && $st == OPEN ]]; echo $?)" \
    "windows $p (want $2); shown $a ($3); selected $s ($4); $st"
}
focus() { hc dispatch "hl.dsp.focus({ workspace = \"$1\" })" > /dev/null; sleep 0.5; }

open_ov
keys Home Right
keys shift+Delete; keys ctrl+Delete
is modifiers "a=12 b=13 c=14 g=27" 11 12
keys Delete
is later "a=11 b=12 c=13 g=27" 11 11
close_ov
focus 12
open_ov
keys Home Delete
is shown-moves "a=11 b=11 c=12 g=27" 11 11
close_ov
focus 11

open_ov
read -r x y <<< "$(acc_tile_center NESTED-1 12)"
move "$x" "$y" > /dev/null 2>&1; sleep 0.4
move 4 4 > /dev/null 2>&1; sleep 0.4
keys Delete
is hidden "a=11 b=11 c=12 g=27" 11 12
keys End
s0=$(sel)
keys Delete
p=$(places); s=$(sel)
acc_check guest "$([[ $s0 == 27 && $p =~ ^a=11\ b=11\ c=12\ g=1[0-9]$ && $s == 1[0-9] && $(acc_state) == OPEN ]]; echo $?)" "selected $s0, then windows $p, selected $s"
close_ov

if [[ -n ${T15_LUA:-} ]]; then
  focus 11
  hc eval 'o.add_desktop()()' > /dev/null; sleep 0.8
  n=$(acc_active_ws NESTED-1); before=$(wsids)
  focus 11
  kept=$(wsids)
  open_ov
  keys End Delete
  after=$(wsids)
  acc_check kept "$([[ " $kept " == *" $n "* && " $after " != *" $n "* ]]; echo $?)" "desktop $n added: workspaces $before, with 11 shown $kept; after Delete $after"
  close_ov
fi

focus 11
P=$(places)
hc eval 'real_remove = omaspaces_remove; omaspaces_remove = function() return false end' > /dev/null
open_ov
keys Home Right Delete
is refused "$P" 11 12
hc eval 'omaspaces_remove = nil' > /dev/null
keys Delete
is missing "$P" 11 12
hc eval 'omaspaces_remove = real_remove' > /dev/null
kb Delete Delete Delete Delete Escape > /dev/null 2>&1
s=$(acc_waitstate CLOSED 4); sleep 0.6
acc_check burst "$([[ $s == CLOSED ]]; echo $?)" "state $s, windows $(places)"
c=$(acc_clean)
acc_check clean "$([[ $c == clean ]]; echo $?)" "$c"
acc_health health
acc_done
