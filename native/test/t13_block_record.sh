#!/usr/bin/env bash
# T13 block record: a monitor's board follows Omarchy's connector -> block record, as the bar does
# (Workspaces.qml), not the block of the workspace it shows. The user's case: a monitor whose
# record says block 3 shows workspace 1; its own workspaces 31 and 32 were drawn as guests in a
# second row and could not be dragged.
#   board-own        NESTED-3 recorded in block 3, showing workspace 1: its board is 31..35 then
#                    the guest 1 (block_end 5)
#   drag-own         a drag of 32 onto 31's place lifts (a drag, not refused) and commits: one
#                    commit, 32's windows on 31 and 31's on 32
#   guest-refused    the guest 1 cannot be picked up
#   no-record        with the record gone the board falls back to the active workspace's block:
#                    1..5 first, then 31 as a guest (the drag left 32 empty)
#   clean, health
#   usage: t13_block_record.sh PLUGIN.so [--quick|--full]
set -uo pipefail
source "$(dirname "$(readlink -f "$0")")/lib/acc.sh"
acc_init T13 "$@"

acc_scene m1
client keeper-ptr "$T/vptr" sleep 600000
REC="$XDGR/state/omarchy/monitors/workspaces"
mkdir -p "$(dirname "$REC")"
printf '0\t\tUnknown-1\n1\tNESTED-1\tnested one\n2\tNESTED-2\tnested two\n3\tNESTED-3\tnested three\n' > "$REC"
# Workspace 1 on NESTED-3, shown there (31 and 32 stay on it with their windows).
hc dispatch 'hl.dsp.focus({ monitor = "NESTED-3" })' > /dev/null; sleep 0.3
hc dispatch 'hl.dsp.focus({ workspace = "1" })' > /dev/null; sleep 0.3
hc dispatch 'hl.dsp.workspace.move({ workspace = "1", monitor = "NESTED-3" })' > /dev/null; sleep 0.3
hc dispatch 'hl.dsp.focus({ workspace = "1" })' > /dev/null; sleep 0.5
acc_load

read -r LW LH <<< "$(hc -j monitors | python3 -c 'import json,sys
m = [x for x in json.load(sys.stdin) if not x.get("disabled")]
print(max(x["x"] + round(x["width"] / x["scale"]) for x in m), max(x["y"] + round(x["height"] / x["scale"]) for x in m))')"
board() {  # MONITOR -> "ids..." of its board in the dump, in order
  acc_dump | python3 -c '
import sys, re
mon, cur, out = sys.argv[1], None, []
for line in sys.stdin:
    m = re.match(r"monitor id=\d+ name=(\S+)", line)
    if m: cur = m.group(1); continue
    m = re.match(r"\s+tile index=\d+ ws=(-?\d+) ", line)
    if m and cur == mon: out.append(m.group(1))
print(" ".join(out))' "$1"
}
rfield() { acc_field "$1" "$(acc_dump | grep -a '^reorder ')"; }
wsof() { hc -j clients | python3 -c 'import json,sys
print(" ".join(sorted("%s=%s" % (c["class"], c["workspace"]["id"]) for c in json.load(sys.stdin) if c["workspace"]["id"] in (31, 32))))'; }
open_ov() { hc omaspaces open > /dev/null; [[ $(acc_waitstate OPEN 3) == OPEN ]] || acc_error "the overview did not open"; sleep 0.4; }
close_ov() { kb Escape > /dev/null 2>&1; acc_waitstate CLOSED 3 > /dev/null; sleep 0.5; }
drag() {  # FX FY TX TY: one gesture, 10 steps, 300 ms held
  local fx=$1 fy=$2 tx=$3 ty=$4 n=10 i args
  args=(abs "$fx" "$fy" "$LW" "$LH" sleep 200 down sleep 60)
  for i in $(seq "$n"); do
    args+=(rel $(( (tx - fx) * i / n - (tx - fx) * (i - 1) / n )) $(( (ty - fy) * i / n - (ty - fy) * (i - 1) / n )) sleep 30)
  done
  args+=(sleep 300 up sleep 60)
  ptr "${args[@]}" > /dev/null 2>&1
}

# ---- board-own, drag-own, guest-refused -----------------------------------------------------------
open_ov
b=$(board NESTED-3)
acc_check board-own "$([[ $b == "31 32 33 34 35 1" ]]; echo $?)" "NESTED-3's board: $b (want 31 32 33 34 35 1)"
before=$(wsof)
d0=$(rfield drags); c0=$(rfield commits); f0=$(rfield refused)
read -r x1 y1 <<< "$(acc_tile_center NESTED-3 31)"
read -r x2 y2 <<< "$(acc_tile_center NESTED-3 32)"
drag "$x2" "$y2" "$x1" "$y1"; sleep 1.0
nd=$(( $(rfield drags) - d0 )); nc=$(( $(rfield commits) - c0 ))
after=$(wsof)
acc_check drag-own "$([[ $nd == 1 && $nc == 1 && $after != "$before" ]]; echo $?)" \
  "32 dragged onto 31: $nd drag(s), $nc commit(s) (want 1 and 1); windows before [$before], after [$after]"
read -r xg yg <<< "$(acc_tile_center NESTED-3 1)"
d0=$(rfield drags); f0=$(rfield refused)
drag "$xg" "$yg" "$x1" "$y1"; sleep 0.8
acc_check guest-refused "$([[ $(( $(rfield drags) - d0 )) == 0 && $(( $(rfield refused) - f0 )) -ge 1 ]]; echo $?)" \
  "the guest 1: $(( $(rfield drags) - d0 )) drag(s), $(( $(rfield refused) - f0 )) refusal(s) (want 0 and at least 1)"
close_ov
c=$(acc_clean); acc_check clean "$([[ $c == clean ]]; echo $?)" "$c"

# ---- no-record ------------------------------------------------------------------------------------
rm -f "$REC"
hc dispatch 'hl.dsp.focus({ workspace = "1" })' > /dev/null; sleep 0.3
open_ov
b=$(board NESTED-3)
acc_check no-record "$([[ $b == "1 2 3 4 5 31" ]]; echo $?)" "NESTED-3's board without a record: $b (want 1 2 3 4 5 31: the drag left 32 empty, so Hyprland removed it)"
close_ov
c=$(acc_clean); acc_check clean-no-record "$([[ $c == clean ]]; echo $?)" "$c"

acc_health health
acc_done
