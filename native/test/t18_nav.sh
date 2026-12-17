#!/usr/bin/env bash
# T18 nav: Left and Right go through a monitor's tiles in order, across its rows, and on to the
# neighbouring monitor only past its first or last tile.
#
# Scene m1 plus a foot window on 16: NESTED-1's board has 6 tiles (11..16), in two rows.
# Checks:
#   rows         NESTED-1's board has 6 tiles in more than one row
#   right        from 11, Right five times: 12, 13, 14, 15, 16 (into the second row)
#   right-out    Right once more, from the last tile: NESTED-2's first, 21
#   left-back    Left: back to 16 on NESTED-1
#   left-row     Left from 16 (first of its row): 15, on the row above
#   left-out     Home, then Left: NESTED-1 has no monitor to its left, the selection stays 11
#   health       no crash, clean
#   usage: t18_nav.sh PLUGIN.so [--quick|--full]   (both run the same checks)
set -uo pipefail
source "$(dirname "$(readlink -f "$0")")/lib/acc.sh"
acc_init T18 "$@"

extra=$(acc_extra t18 <<'LUAEOF'
hl.window_rule({ name = "t18-a", match = { class = "^t18-a$" }, workspace = "16 silent" })
LUAEOF
)
acc_scene m1 "$extra"
client t18a foot --app-id=t18-a sh -c 'exec cat > /dev/null'
[[ -n $(acc_wait_class t18-a 10) ]] || acc_error "window t18-a did not map"
acc_load

sel() { acc_field ws "$(acc_dump | grep -a '^selection ')"; }
keys() { kb "$@" > /dev/null 2>&1; sleep 0.4; }

hc dispatch 'hl.dsp.focus({ workspace = "11" })' > /dev/null; sleep 0.4
hc omaspaces open > /dev/null; [[ $(acc_waitstate OPEN 3) == OPEN ]] || acc_error "the overview did not open"; sleep 0.4

board=$(acc_dump | grep -a -A1 '^monitor .*name=NESTED-1 ' | grep -a 'board ')
n=$(acc_field n "$board"); rows=$(acc_field rows "$board")
acc_check rows "$([[ $n == 6 && $rows -gt 1 ]]; echo $?)" "NESTED-1: $board (want n=6, rows > 1)"

keys Home
seen=""
for i in 1 2 3 4 5; do keys Right; seen+="$(sel) "; done
acc_check right "$([[ $seen == "12 13 14 15 16 " ]]; echo $?)" "Right x5 from 11: $seen(want 12 13 14 15 16)"
keys Right; s=$(sel)
acc_check right-out "$([[ $s == 21 ]]; echo $?)" "Right from the last tile: $s (want 21 on NESTED-2)"
keys Left; s=$(sel)
acc_check left-back "$([[ $s == 16 ]]; echo $?)" "Left from NESTED-2's first: $s (want 16)"
keys Left; s=$(sel)
acc_check left-row "$([[ $s == 15 ]]; echo $?)" "Left from 16: $s (want 15, on the row above)"
keys Home Left; s=$(sel)
acc_check left-out "$([[ $s == 11 ]]; echo $?)" "Left from 11 with no monitor to the left: $s (want 11)"

kb Escape > /dev/null 2>&1; acc_waitstate CLOSED 3 > /dev/null; sleep 0.4
c=$(acc_clean)
acc_check clean "$([[ $c == clean ]]; echo $?)" "$c"
acc_health health
acc_done
