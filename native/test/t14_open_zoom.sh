#!/usr/bin/env bash
# T14 open zoom (D19): at the open the active tile is the selection and is zoomed from the start.
# The big tile shrinks straight from full screen to its zoomed place, with no spring at the end.
#   open-shrink      over the opening, the focused output's big tile never grows: its width only
#                    falls, frame after frame (no undershoot and bounce)
#   open-lands       its last width while OPENING is within 1.5 px of the tile's width x 1.09, the
#                    zoomed tile it becomes
#   open-zoomed      in every draw at OPEN, the selection (the active tile) is at 1.09, from the
#                    first one on (zs=)
#   nav-back         after Right and Left, the active tile is selected again and back at 1.09
#   clean, health
#   usage: t14_open_zoom.sh PLUGIN.so [--quick|--full]
set -uo pipefail
source "$(dirname "$(readlink -f "$0")")/lib/acc.sh"
acc_init T14 "$@"

acc_scene m1
acc_load
MON1=$(acc_monid NESTED-1)
ACTIVE=$(acc_active_ws NESTED-1)
open_ov() { hc omaspaces open > /dev/null; [[ $(acc_waitstate OPEN 3) == OPEN ]] || acc_error "the overview did not open"; sleep 0.5; }
close_ov() { kb Escape > /dev/null 2>&1; acc_waitstate CLOSED 3 > /dev/null; sleep 0.5; }

checks() {  # T0 -> "shrink_bad n_open open_bad last_w first_open_z"
  acc_tl_since "$1" | python3 -I -c '
import sys, re
mon, ws = sys.argv[1], sys.argv[2]
ws_ = []; opn = []; state = "OPENING"
for line in sys.stdin:
    f = line.split()
    if len(f) < 2: continue
    if f[1] == "state" and " to=OPEN " in line: state = "OPEN"
    if f[1] == "state" and " to=CLOSING " in line: state = "CLOSING"
    if f[1] != "draw" or (" mon=%s " % mon) not in line: continue
    m = re.search(r" zs=(\S+)", line)
    zs = {}
    if m and m.group(1) != "-":
        for kv in m.group(1).split(","):
            k, v = kv.split(":"); zs[k] = float(v)
    if state == "OPENING":
        b = re.search(r" big_box=([-\d.]+),([-\d.]+),([-\d.]+),([-\d.]+)", line)
        if b and float(b.group(3)) > 0: ws_.append(float(b.group(3)))
    elif state == "OPEN":
        opn.append(zs.get(ws, 1.0))
bad = sum(1 for a, b in zip(ws_, ws_[1:]) if b > a + 0.01)
obad = sum(1 for z in opn if abs(z - 1.09) > 0.0006)
print(bad, len(opn), obad, "%.2f" % (ws_[-1] if ws_ else -1), "%.4f" % (opn[0] if opn else -1))' "$MON1" "$ACTIVE"
}

# ---- open-shrink, open-lands, open-zoomed ---------------------------------------------------------
tw=$(acc_tile NESTED-1 "$ACTIVE" 2>/dev/null | awk '{print $3}')
t0=$(acc_now)
open_ov
[[ -n $tw ]] || tw=$(acc_tile NESTED-1 "$ACTIVE" | awk '{print $3}')
sleep 0.3
read -r sbad nopen obad lastw z0 <<< "$(checks "$t0")"
acc_check open-shrink "$([[ $sbad == 0 ]]; echo $?)" "$sbad frame(s) where the big tile grew while opening (want 0)"
acc_check open-lands "$(awk -v a="$lastw" -v b="$tw" 'BEGIN{d=a-b*1.09; if(d<0)d=-d; exit !(d <= 1.5)}'; echo $?)" \
  "last width while opening $lastw, the tile's $tw x 1.09 = $(awk -v b="$tw" 'BEGIN{printf "%.2f", b*1.09}')"
acc_check open-zoomed "$([[ $nopen -gt 0 && $obad == 0 ]]; echo $?)" "$nopen draw(s) at OPEN, $obad with the active tile not at 1.09; first $z0"

# ---- nav-back -------------------------------------------------------------------------------------
kb Right > /dev/null 2>&1; sleep 0.4
kb Left > /dev/null 2>&1; sleep 0.5
z=$(acc_dump | grep -a "^selection ")
t1=$(acc_now); sleep 0.3
zl=$(acc_tl_since "$t1" | awk -v m="$MON1" -v w="$ACTIVE" '$2 == "draw" && $0 ~ (" mon=" m " ") && match($0, / zs=[^ ]+/) { s = substr($0, RSTART + 4, RLENGTH - 4); n = split(s, a, ","); for (i = 1; i <= n; i++) { split(a[i], kv, ":"); if (kv[1] == w) last = kv[2] } } END { print last == "" ? "-" : last }')
acc_check nav-back "$([[ $(acc_field ws "$z") == "$ACTIVE" && $zl == 1.09* ]]; echo $?)" "selection $(acc_field ws "$z") (want $ACTIVE), its zoom $zl (want 1.09)"
close_ov
c=$(acc_clean); acc_check clean "$([[ $c == clean ]]; echo $?)" "$c"

acc_health health
acc_done
