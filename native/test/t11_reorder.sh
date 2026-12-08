#!/usr/bin/env bash
# T11 reorder (design §9.6, M3a): drag-to-reorder and Shift+arrows in the native overview,
# committed by renumbering workspaces (Config::Actions::changeWorkspaceID).
#
# Scene m1 plus these windows (foot running cat), on NESTED-1 whose board is [11 12 13 14 15]:
#   t11-a1..a3  on 13, with a custom split (the first one widened by 500 px)
#   t11-b1..b2  on 14
#   t11-g1      on 27, put on NESTED-1 (a guest of NESTED-1's board)
# A Lua counter in the scene (Hyprland's own events window.move_to_workspace, workspace.created
# and workspace.removed, each a line in the instance folder) and s2log (every Socket2 event).
# Checks:
#   click-sub-threshold  a press and release 8 px apart (Manhattan, under space(8) = 9) on tile 14
#                        is a click: it commits 14 (NESTED-1 shows 14, CLOSED), no drag started
#   click                a plain click on tile 11 commits 11
#   drag-preview         mid-drag (13 dragged onto tile 11's place): the dump says DRAG to=0, the
#                        dragged tile is drawn last at 0.92 of a tile under the pointer, 11 and 12
#                        drawn one place to the right, the selection is 13, the cursor the closed
#                        hand ("grabbing"; QML's ClosedHandCursor)
#   drag-commit          after the release: 13's windows on 11, 11's on 12, 12's on 13, every
#                        window's position and size unchanged (the custom split too), NESTED-1
#                        shows the same windows (its active id 11 -> 12), keyboard focus unchanged,
#                        the selection on 11 index 0, one more commit, state OPEN, no button left taken
#   drag-socket2         exactly 4 changeworkspaceid events (a 3-cycle through one temporary id)
#                        and no movewindow, activewindow, workspace, focusedmon, createworkspace
#                        or destroyworkspace event; no window.move_to_workspace, workspace.created
#                        or workspace.removed Lua event
#   drag-json            the instance's workspace-backgrounds.json re-keyed (11 has 13's old
#                        wallpaper with desktop 1, 12 has 11's with desktop 2, 13 has 12's with
#                        desktop 3; 14 and the other blocks unchanged), still valid JSON
#   drag-frames          frame intervals of all 3 outputs from 0.3 s before the drop to 1 s after
#                        (the plugin's predicted times): none over 1.5 refreshes, or none slower
#                        than the same output's worst in the second before (mid-drag, no commit:
#                        other instances share the GPU); RELATIVE otherwise
#   drag-active-pixels   NESTED-1's active tile (11 -> 12, at place 1 throughout) over the commit:
#                        the texture that replaces the live layer has the same pixels (the 0.9
#                        wallpaper, no brightness step), framecap frames before and after (the
#                        tile's left quarter left out: the dropped tile's zoom and shadow pass)
#   drag-flip            framecap of NESTED-1 (clients frozen) over the drop and the glide: no
#                        frame that differs from both neighbours while they match each other (a
#                        one-frame flip or ghost at the renames), and the picture settles: the
#                        last frames are equal
#   escape-cancel        Escape mid-drag: no changeworkspaceid, the tiles glide back, the
#                        overview stays OPEN, the later release does nothing (taken_buttons=0)
#   shift                Shift+Right on the selected tile 11 swaps it with 12 (3 events, windows
#                        and sizes kept); Shift+Down on 12 (no place below it: the board is
#                        11-15 in the first row, the guest 27 alone in the second) does nothing
#   keys-mid-drag        mid-drag, Shift+Left and Return are swallowed (no shift, no commit)
#   refused-guest        the guest 27 cannot be picked up (refused, no drag), and is never a
#                        target: a drag of 11 straight down onto it drops back home, no event
#   refused-merged       with 13 in the instance's workspaces-merged: 13 cannot be picked up, and
#                        14 cannot pass it (a drag of 14 onto 11's place leaves it home)
#   rollback             debug_reorder_fail_step = 2: Shift+Left fails at its second rename and
#                        rolls back: ids, windows and the JSON bytes as before, failures=1
#   alt-up-mid-drag      Alt+Up mid-drag closes with no changeworkspaceid; clean afterwards
#   output-mid-drag      NESTED-1 removed mid-drag: the move is aborted, no changeworkspaceid, no
#                        crash; the release is swallowed; the output comes back
#   unload-mid-drag      the build unloaded mid-drag: no changeworkspaceid, its unload counts
#                        show nothing of ours left, no button left pressed in Hyprland; loaded again
#   drag-in-settle       one gesture: index 2 dropped on index 0, then 100 ms later (the tiles still
#                        gliding) index 3 picked up and dropped on index 1: both moves commit, the
#                        second picked up with the first's glides carried (QML beginDrag stops the
#                        settle); the windows where the two moves put them
#   close-in-settle      Escape mid-drag, Escape 70 ms later: the close starts with the tiles still
#                        gliding home (SETTLE in CLOSING), the glide ends 60 ms or more into the close
#                        (settled or closed), no abort, no changeworkspaceid
#   shift-repeat         Shift+Right held 1.5 s: at least 3 shifts (one per settle), each committed,
#                        the selection follows
#   shift-zoom           Shift+Left on a selected tile: its zoom (zs of the selection in the draw
#                        lines) is the same in the last frame before the commit and the first after
#                        it, under its new id (the merge's tileZoom remap, reorder.cpp runCommit)
#   close-full           with the selection hidden (pointer away), Shift+Left renumbers the active
#                        tile; a later Escape: every NESTED-1 frame of the close from e 0.5 on draws
#                        its full-size wallpaper (big_full=1; review rvbmerge: the quarter-size one,
#                        its request lost, for the whole close and the cover)
#   clean, health        the dump is clean after each close; no crash, no fault
# Evidence in $EV: s2.log, lua-events.log, geometry and workspace lists per case, dumps,
# framecap frames (fc/), json-*.txt.
#   usage: t11_reorder.sh PLUGIN.so [--quick|--full]   (both run the same checks)
set -uo pipefail
source "$(dirname "$(readlink -f "$0")")/lib/acc.sh"
acc_init T11 "$@"

LUAEV="$H/t11-lua-events.log"
extra=$(acc_extra t11 <<LUA
hl.window_rule({ name = "t11-a", match = { class = "^t11-a[0-9]\$" }, workspace = "13 silent" })
hl.window_rule({ name = "t11-b", match = { class = "^t11-b[0-9]\$" }, workspace = "14 silent" })
hl.window_rule({ name = "t11-g", match = { class = "^t11-g[0-9]\$" }, workspace = "27 silent" })
-- Hyprland's own events a renumber must not set off (Omarchy's workspace-modes, pop.lua and
-- qconsole react to them), one line each.
local function t11log(what)
  local f = io.open("$LUAEV", "a")
  if f then f:write(what .. "\n"); f:close() end
end
for _, ev in ipairs({ "window.move_to_workspace", "workspace.created", "workspace.removed" }) do
  hl.on(ev, function() t11log(ev) end)
end
LUA
)
acc_scene m1 "$extra"
client keeper-ptr "$T/vptr" sleep 600000
QUIET=(sh -c 'printf "%s\n" "$0"; exec cat > /dev/null')
for i in 1 2 3; do client "t11a$i" foot --app-id="t11-a$i" "${QUIET[@]}" "t11-a$i"; sleep 0.4; done
for i in 1 2; do client "t11b$i" foot --app-id="t11-b$i" "${QUIET[@]}" "t11-b$i"; sleep 0.4; done
client t11g1 foot --app-id=t11-g1 "${QUIET[@]}" t11-g1
for c in t11-a1 t11-a2 t11-a3 t11-b1 t11-b2 t11-g1; do [[ -n $(acc_wait_class "$c" 10) ]] || acc_error "window $c did not map"; done
# 27 on NESTED-1 (a guest there), the custom split on 13, then NESTED-1 back on 11.
hc dispatch 'hl.dsp.workspace.move({ workspace = "27", monitor = "NESTED-1" })' > /dev/null
hc dispatch 'hl.dsp.focus({ workspace = "13" })' > /dev/null; sleep 0.4
hc dispatch 'hl.dsp.window.resize({ x = 500, y = 0, relative = true, window = "class:^t11-a1$" })' > /dev/null; sleep 0.5
hc dispatch 'hl.dsp.focus({ workspace = "11" })' > /dev/null; sleep 0.5
acc_load
client s2 "$T/s2log" --log "$EV/s2.log"
: > "$LUAEV"
sleep 0.5

MERGED="$XDGR/state/omarchy/monitors/workspaces-merged"
JSON="$XDGR/config/omarchy/workspace-backgrounds.json"
read -r LW LH <<< "$(hc -j monitors | python3 -c 'import json,sys
m = [x for x in json.load(sys.stdin) if not x.get("disabled")]
print(max(x["x"] + round(x["width"] / x["scale"]) for x in m), max(x["y"] + round(x["height"] / x["scale"]) for x in m))')"
MON1=$(acc_monid NESTED-1)

geom() {  # windows: class ws at size (sorted by class)
  hc -j clients | python3 -c 'import json,sys
for c in sorted(json.load(sys.stdin), key=lambda c: c["class"]):
    print("%s ws=%s at=%s,%s size=%sx%s" % (c["class"], c["workspace"]["id"], c["at"][0], c["at"][1], c["size"][0], c["size"][1]))'
}
wslist() { hc -j workspaces | python3 -c 'import json,sys
print(" ".join("%s@%s" % (w["id"], w["monitor"]) for w in sorted(json.load(sys.stdin), key=lambda w: w["id"]) if w["id"] > 0))'; }
rfield() { acc_field "$1" "$(acc_dump | grep -a '^reorder ')"; }    # a field of the dump's reorder line
ifield() { acc_field "$1" "$(acc_dump | grep -a '^input ')"; }
s2since() { awk -v a="$1" -v b="${2:-0}" '$1 + 0 >= a + 0 && (b + 0 == 0 || $1 + 0 <= b + 0) { print $3 }' "$EV/s2.log"; }
ncwid() { s2since "$@" | grep -c '^changeworkspaceid>>'; }
open_ov() { hc omaspaces open > /dev/null; [[ $(acc_waitstate OPEN 3) == OPEN ]] || acc_error "the overview did not open"; sleep 0.4; }
close_ov() { kb Escape > /dev/null 2>&1; acc_waitstate CLOSED 3 > /dev/null; sleep 0.5; }
center() { acc_tile_center NESTED-1 "$1"; }   # tile centre of workspace $1 on NESTED-1 (the mosaic layout)
# drag FROM_X FROM_Y TO_X TO_Y STEPS HOLD_MS: one vptr device for the whole gesture (abs, down,
# STEPS relative moves 30 ms apart, HOLD_MS still, up), in the background; prints nothing.
drag() {
  local fx=$1 fy=$2 tx=$3 ty=$4 n=$5 hold=$6 args i
  args=(abs "$fx" "$fy" "$LW" "$LH" sleep 200 down sleep 60)
  for i in $(seq "$n"); do
    args+=(rel $(( (tx - fx) * i / n - (tx - fx) * (i - 1) / n )) $(( (ty - fy) * i / n - (ty - fy) * (i - 1) / n )) sleep 30)
  done
  args+=(sleep "$hold" up sleep 60)
  ptr "${args[@]}" > /dev/null 2>&1 &
  DRAGPID=$!
}
json_get() {  # ID -> "path desktop" of the JSON entry, or "-"
  python3 -I -c 'import json,sys
d = json.load(open(sys.argv[1])).get("workspaces", {})
e = d.get(sys.argv[2])
print("%s %s" % (e["path"].rsplit("/", 1)[-1], e.get("desktop")) if e else "-")' "$JSON" "$1"
}
cleancheck() {  # NAME: closed and clean
  local c
  c=$(acc_clean)
  acc_check "$1" "$([[ $c == clean ]]; echo $?)" "$c"
}

# ---- close-full (first, on fresh assets: the full-size wallpapers of 11 and 12 not resident) --------
# QML's order on NESTED-1 [11 12 ...], 11 active: an open and close, then 12 selected by the
# pointer, the pointer away (the selection hidden), Shift+Left (the active 11 becomes 12), Escape;
# then Shift+Right on a fresh open puts everything back for the cases below
open_ov; close_ov
open_ov
read -r x y <<< "$(center 12)"
move "$x" "$y" > /dev/null 2>&1; sleep 0.4
move 4 4 > /dev/null 2>&1; sleep 0.4
kb shift+left > /dev/null 2>&1; sleep 1.0
t1=$(acc_now)
close_ov
bf=$(acc_tl_since "$t1" | awk -v m="$MON1" '$2 == "draw" && $0 ~ (" mon=" m " ") && match($0, / e=[0-9.]+/) { e = substr($0, RSTART + 3, RLENGTH - 3) + 0
  if (e >= 0.5 && match($0, /big_full=[-0-9]+/)) { n++; if (substr($0, RSTART + 9, RLENGTH - 9) != "1") bad++ } } END { printf "%d %d", n, bad }')
read -r bfn bfbad <<< "$bf"
act=$(acc_active_ws NESTED-1)
acc_check close-full "$([[ $act == 12 && $bfn -ge 5 && $bfbad == 0 ]]; echo $?)" \
  "Shift+Left on 12 (selection hidden) renumbered the active 11 -> $act (want 12); the close's NESTED-1 frames from e 0.5: $bfn, $bfbad without the full-size wallpaper (want >= 5 frames, 0 without)"
open_ov; kb Home shift+right > /dev/null 2>&1; sleep 1.0; close_ov
[[ $(acc_active_ws NESTED-1) == 11 ]] || acc_error "close-full: NESTED-1 did not go back to 11 ($(acc_active_ws NESTED-1))"
CF_COMMITS=$(rfield commits)   # the two above (drag-commit counts from here)
sleep 0.5

# ---- click-sub-threshold, click --------------------------------------------------------------
open_ov
read -r x y <<< "$(center 14)"
t0=$(acc_now)
ptr abs "$x" "$y" "$LW" "$LH" sleep 200 down sleep 60 rel 4 0 sleep 30 rel 0 4 sleep 60 up sleep 60 > /dev/null 2>&1
s=$(acc_waitstate CLOSED 3); sleep 0.3
a=$(acc_active_ws NESTED-1)
drags=$(rfield drags)
acc_check click-sub-threshold "$([[ $s == CLOSED && $a == 14 && $drags == 0 ]]; echo $?)" \
  "press and release 8 px apart on tile 14: state $s, NESTED-1 shows $a (want 14), drags $drags (want 0)"
open_ov
read -r x y <<< "$(center 11)"
click "$x" "$y" > /dev/null 2>&1
s=$(acc_waitstate CLOSED 3); sleep 0.3
a=$(acc_active_ws NESTED-1)
acc_check click "$([[ $s == CLOSED && $a == 11 ]]; echo $?)" "a click on tile 11: state $s, NESTED-1 shows $a (want 11)"
cleancheck clean-after-clicks

# ---- drag-preview, drag-commit, drag-socket2, drag-json, drag-frames, drag-flip ----------------
geom > "$EV/geom-before-drag.txt"; wslist > "$EV/ws-before-drag.txt"; cp "$JSON" "$EV/json-before-drag.txt"
focus0=$(acc_activewin)
open_ov
ACC_FREEZE_EXCEPT="s2 t11a1 t11a2 t11a3 t11b1 t11b2 t11g1" acc_freeze   # a still picture (the card layer, mpv) for the frame check
read -r fx fy <<< "$(center 13)"
read -r tx ty <<< "$(center 11)"
read -r _ _ TW _ <<< "$(acc_tile NESTED-1 11)"
mkdir -p "$EV/fc"
client cap "$T/framecap" --output NESTED-1 --dir "$EV/fc" --ring 40 --log "$EV/fc.log"
sleep 0.5
t0=$(acc_now)
# 13's centre to 11's centre and 150 px further left (the release far from the place it lands in:
# a long glide over the renames), 20 steps
drag "$fx" "$fy" $(( tx - 150 )) "$ty" 20 700
sleep 1.05
acc_dump > "$EV/dump-mid-drag.txt"
wait "$DRAGPID"
# the ring (40 frames, about 0.67 s) ends 0.4 s after the release: about 0.25 s before the renames
# and the whole glide after them
sleep 0.4
kill -USR1 "$(client_pid cap)" 2>/dev/null
tdrop=$(awk -v a="$t0" '$1 + 0 >= a + 0 && $2 == "reorder" && $3 == "drop" { print $1; exit }' <(sleep 0.3; cat "$TL"))
sleep 0.8
acc_thaw
t1=$(acc_now)
python3 -I - "$EV/dump-mid-drag.txt" "$TW" "$((tx - 150))" "$ty" > "$EV/preview.txt" <<'PY'
import re, sys
t = open(sys.argv[1]).read()
tw, px, py = float(sys.argv[2]), float(sys.argv[3]), float(sys.argv[4])
r = dict(re.findall(r"(\w+)=(\S+)", next((l for l in t.splitlines() if l.startswith("reorder ")), "")))
sel = dict(re.findall(r"(\w+)=(\S+)", next((l for l in t.splitlines() if l.startswith("selection ")), "")))
mon, drawn, grid = None, [], {}
for l in t.splitlines():
    m = re.match(r"monitor id=\d+ name=(\S+)", l)
    if m: mon = m.group(1); continue
    if mon != "NESTED-1": continue
    m = re.match(r"\s+tile index=(\d+) ws=(\d+) .* mosaic=([-\d.]+),([-\d.]+),([-\d.]+),([-\d.]+)", l)
    if m: grid[int(m.group(1))] = tuple(float(v) for v in m.groups()[2:]); continue
    m = re.match(r"\s+drawn ws=(\d+) .* box=([-\d.]+),([-\d.]+),([-\d.]+),([-\d.]+)", l)
    if m: drawn.append((int(m.group(1)),) + tuple(float(v) for v in m.groups()[1:]))
ok = True
why = []
if r.get("phase") != "DRAG" or r.get("to") != "0" or r.get("from") != "2": ok = False; why.append("reorder %s from %s to %s" % (r.get("phase"), r.get("from"), r.get("to")))
last = drawn[-1] if drawn else None
if not last or last[0] != 13: ok = False; why.append("last drawn %s" % (last[0] if last else None))
else:
    if abs(last[3] - 0.92 * tw) > 1.5: ok = False; why.append("dragged width %.1f, want %.1f" % (last[3], 0.92 * tw))
    cx, cy = last[1] + last[3] / 2, last[2] + last[4] / 2
    if abs(cx - px) > 3 or abs(cy - py) > 3: ok = False; why.append("dragged centre %.0f,%.0f, pointer %.0f,%.0f" % (cx, cy, px, py))
for ws, idx in ((11, 1), (12, 2)):
    d = [x for x in drawn if x[0] == ws]
    if not d or idx not in grid or abs(d[0][1] - grid[idx][0]) > 1.5 or abs(d[0][2] - grid[idx][1]) > 1.5:
        ok = False; why.append("ws %d drawn at %s, place %d at %s" % (ws, d[0][1:3] if d else None, idx, grid.get(idx, (None,))[0:2]))
if sel.get("ws") != "13": ok = False; why.append("selection %s" % sel.get("ws"))
if sel.get("cursor_override") != "grabbing": ok = False; why.append("cursor %s" % sel.get("cursor_override"))
print("ok" if ok else "bad", "; ".join(why) or "dragged tile at the pointer at 0.92, 11 and 12 one place right, selection 13, closed hand")
PY
read -r pv pwhy < "$EV/preview.txt"
acc_check drag-preview "$([[ $pv == ok ]]; echo $?)" "$pwhy"

geom > "$EV/geom-after-drag.txt"; wslist > "$EV/ws-after-drag.txt"; cp "$JSON" "$EV/json-after-drag.txt"
acc_dump > "$EV/dump-after-drag.txt"
gd=$(python3 -I - "$EV/geom-before-drag.txt" "$EV/geom-after-drag.txt" <<'PY'
import sys
want = {"11": "12", "12": "13", "13": "11"}
b = {l.split()[0]: l.split()[1:] for l in open(sys.argv[1])}
a = {l.split()[0]: l.split()[1:] for l in open(sys.argv[2])}
bad = []
for c, (ws, at, size) in b.items():
    if c not in a: bad.append(c + " gone"); continue
    w = ws.split("=")[1]
    if a[c][0] != "ws=" + want.get(w, w): bad.append("%s %s -> %s" % (c, ws, a[c][0]))
    if a[c][1:] != [at, size]: bad.append("%s moved %s %s -> %s" % (c, at, size, " ".join(a[c][1:])))
print("ok" if not bad else "bad " + ", ".join(bad))
PY
)
a1=$(acc_active_ws NESTED-1)
focus1=$(acc_activewin)
rs=$(acc_dump | grep -a '^reorder '); sl=$(acc_dump | grep -a '^selection ')
acc_check drag-commit "$([[ $gd == ok && $a1 == 12 && $focus1 == "$focus0" && $(acc_field commits "$rs") == $((CF_COMMITS + 1)) && $(acc_field failures "$rs") == 0 \
  && $(acc_field ws "$sl") == 11 && $(acc_field index "$sl") == 0 && $(acc_state) == OPEN && $(ifield taken_buttons) == 0 ]]; echo $?)" \
  "windows $gd; NESTED-1 shows $a1 (want 12); focus $focus0 -> $focus1; $(acc_field commits "$rs") commit(s) (want $((CF_COMMITS + 1))), $(acc_field failures "$rs") failure(s), last $(acc_field last "$rs"); selection ws=$(acc_field ws "$sl") index=$(acc_field index "$sl"); taken_buttons=$(ifield taken_buttons)"
# the renumbered active tile (11 -> 12) shows the wallpaper texture, not the live layer (§9.6)
lw() { awk -v ws="$2" '/^monitor id=/ { on = ($3 == "name=NESTED-1") } on && $1 == "drawn" && $2 == "ws=" ws { for (i = 3; i <= NF; i++) if ($i ~ /^live_wall=/) print substr($i, 11) }' "$1"; }
lw0=$(lw "$EV/dump-mid-drag.txt" 11); lw1=$(lw "$EV/dump-after-drag.txt" 12)
acc_check drag-wallpaper "$([[ $lw0 == 1 && $lw1 == 0 ]]; echo $?)" \
  "NESTED-1's active tile: the live wallpaper layer before the renames (ws 11 live_wall=$lw0, want 1), the texture after them (ws 12 live_wall=$lw1, want 0)"
s2since "$t0" "$t1" > "$EV/s2-drag.txt"
nc=$(grep -c '^changeworkspaceid>>' "$EV/s2-drag.txt")
nbad=$(grep -cE '^(movewindow|movewindowv2|activewindow|activewindowv2|workspace|workspacev2|focusedmon|focusedmonv2|createworkspace|createworkspacev2|destroyworkspace|destroyworkspacev2)>>' "$EV/s2-drag.txt")
nlua=$(wc -l < "$LUAEV")
acc_check drag-socket2 "$([[ $nc == 4 && $nbad == 0 && $nlua == 0 ]]; echo $?)" \
  "changeworkspaceid: $(grep '^changeworkspaceid>>' "$EV/s2-drag.txt" | sed 's/changeworkspaceid>>//' | tr '\n' ' ')($nc, want 4); forbidden events $nbad; Lua events $nlua; others: $(grep -v '^changeworkspaceid>>' "$EV/s2-drag.txt" | cut -d'>' -f1 | sort | uniq -c | awk '{printf "%s%sx%s", s, $1, $2; s=" "}')"
j11=$(json_get 11); j12=$(json_get 12); j13=$(json_get 13); j14=$(json_get 14); j21=$(json_get 21)
valid=$(python3 -I -c 'import json,sys; json.load(open(sys.argv[1])); print(1)' "$JSON" 2>/dev/null || echo 0)
acc_check drag-json "$([[ $valid == 1 && $j11 == "wp-13.png 1" && $j12 == "wp-11.png 2" && $j13 == "wp-12.png 3" && $j14 == "wp-14.png 1" && $j21 == "wp-21.png 1" ]]; echo $?)" \
  "valid=$valid 11: $j11 (want wp-13.png 1), 12: $j12 (wp-11.png 2), 13: $j13 (wp-12.png 3), 14: $j14, 21: $j21"
# frame intervals of every output over the drop and the commit (0.3 s before the drop to 1 s
# after), against the same outputs over the second before (mid-drag, no commit): the commit may
# not add a slow frame of its own. Other instances share the GPU, so slow frames in both windows
# are the machine's (RELATIVE only when the commit's window is worse).
intervals() {  # FROM TO -> "mon count max_ms over" per output, one line each
  acc_tl_since "$1" "$2" | awk -v lim="$(python3 -c "print($REFRESH_MS * 1.5 * 1e6)")" '
    $2 == "begin" && / ctx=1 / && / snap=0 / && / cap=0 / {
      for (i = 3; i <= NF; i++) { if ($i ~ /^mon=/) m = substr($i, 5); if ($i ~ /^t=/) t = substr($i, 3) }
      if (m in last) { d = t - last[m]; n[m]++; if (d > mx[m]) mx[m] = d; if (d > lim) over[m]++ }
      last[m] = t
    }
    END { for (m in n) printf "%s %d %.1f %d\n", m, n[m], mx[m] / 1e6, over[m] + 0 }' | sort -n
}
if [[ -n $tdrop ]]; then
  intervals $(( tdrop - 300000000 )) $(( tdrop + 1000000000 )) > "$EV/frames-commit.txt"
  intervals $(( tdrop - 1300000000 )) $(( tdrop - 300000000 )) > "$EV/frames-control.txt"
  fr=$(python3 -I - "$EV/frames-commit.txt" "$EV/frames-control.txt" "$REFRESH_MS" <<'PY'
import sys
c = {l.split()[0]: l.split()[1:] for l in open(sys.argv[1]) if l.strip()}
k = {l.split()[0]: l.split()[1:] for l in open(sys.argv[2]) if l.strip()}
ref = float(sys.argv[3])
worse, parts = 0, []
for m in sorted(c):
    n, mx, ov = int(c[m][0]), float(c[m][1]), int(c[m][2])
    kn, kmx, kov = (int(k[m][0]), float(k[m][1]), int(k[m][2])) if m in k else (0, 0.0, 0)
    bad = ov > 0 and mx > max(kmx, 1.5 * ref) + 4.0
    worse += bad
    parts.append("mon %s: %d intervals, max %.1f ms, %d over 1.5 refreshes (the second before: max %.1f, %d over of %d)%s"
                 % (m, n, mx, ov, kmx, kov, kn, " WORSE" if bad else ""))
print("%d|%d|%d|%s" % (len(c), sum(int(v[2]) for v in c.values()), worse, "; ".join(parts)))
PY
)
  IFS='|' read -r fmons fover fworse frs <<< "$fr"
  if [[ $fmons == 3 && $fover == 0 ]]; then acc_pass drag-frames "$frs"
  elif [[ $fmons == 3 && $fworse == 0 ]]; then acc_pass drag-frames "$frs; no output slower than in the second before (the machine's)"
  else acc_rel drag-frames "$frs (want 3 outputs, none slower than in the second before)"; fi
else
  acc_fail drag-frames "no drop line in the timing log"
fi
# the frames of NESTED-1 over the drop: no one-frame flip, and settled at the end
if [[ -s $EV/fc/frames.tsv ]]; then
  tcommit=$(awk -v a="$t0" '$1 + 0 >= a + 0 && $2 == "reorder" && $3 == "commit" { print $1; exit }' "$TL")
  python3 -I - "$EV/fc" "$T/pixdiff" "${tcommit:-0}" > "$EV/flip.txt" <<'PY'
import subprocess, sys
d, pixdiff, tc = sys.argv[1], sys.argv[2], int(sys.argv[3])
rows = [l.split() for l in open(d + "/frames.tsv").read().splitlines() if l and not l.startswith("seq")]
before = sum(1 for r in rows if int(r[1]) < tc)
files = [d + "/" + r[-1].rsplit("/", 1)[-1] for r in rows]
def mean(a, b):
    out = subprocess.run([pixdiff, a, b], capture_output=True, text=True).stdout
    for f in out.split():
        if f.startswith("mean="): return float(f[5:])
    return -1.0
m = [mean(files[i], files[i + 1]) for i in range(len(files) - 1)]
flips = []
for i in range(1, len(files) - 1):
    ab, bc, ac = m[i - 1], m[i], mean(files[i - 1], files[i + 1])
    if min(ab, bc) > 0.05 and ac < 0.35 * min(ab, bc):
        flips.append("frame %d (prev %.3f next %.3f across %.3f)" % (i, ab, bc, ac))
settled = m[-1] if m else -1
print("%d %d %d %.4f %s" % (len(files), min(before, len(files) - before), len(flips), settled, "; ".join(flips) or "-"))
PY
  read -r nf nside nflip settled fwhy < "$EV/flip.txt"
  acc_check drag-flip "$([[ $nf -ge 8 && $nside -ge 3 && $nflip == 0 ]] && python3 -c "import sys; sys.exit(0 if float('$settled') == 0 else 1)"; echo $?)" \
    "$nf frames of NESTED-1 over the drop, at least $nside on each side of the renames (want 3); $nflip one-frame flips ($fwhy); last two frames differ by mean $settled (want 0)"
  # the active tile (11, renumbered 12) stays at place 1 over the commit: its pixels (the
  # wallpaper around its windows) may not change when the live layer gives way to the texture
  # (the texture at the live path's 0.9, not 1: no brightness step at the renames)
  read -r _ _ gx gy gw gh <<< "$(awk '/^monitor id=/ { on = ($3 == "name=NESTED-1") } on && $1 == "tile" && $2 == "index=1" { for (i = 3; i <= NF; i++) if ($i ~ /^mosaic=/) { gsub(/mosaic=|,/, " ", $i); print "x x" $i } }' "$EV/dump-mid-drag.txt")"
  python3 -I - "$EV/fc" "${tcommit:-0}" "$gx,$gy,$gw,$gh" > "$EV/active-pixels.txt" <<'PY'
import sys
d, tc = sys.argv[1], int(sys.argv[2])
x, y, w, h = (int(round(float(v))) for v in sys.argv[3].split(","))
# inside the tile's edge, without its left quarter: the dropped tile (place 0) passes there at its
# selection zoom with the lift's overshoot and its shadow while it glides home
x, y, w, h = x + w // 4, y + 1, w - w // 4 - 1, h - 2
def ppm(path):
    data = open(path, "rb").read()
    parts, i = [], 0
    while len(parts) < 4:
        while data[i:i + 1].isspace(): i += 1
        j = i
        while not data[j:j + 1].isspace(): j += 1
        parts.append(data[i:j]); i = j
    return int(parts[1]), data[i + 1:]
def diff(a, b):  # fraction of pixels changed by more than 4 levels per channel, mean signed change
    W, pa = ppm(a); _, pb = ppm(b)
    n = ch = sgn = 0
    for row in range(y, y + h):
        o = (row * W + x) * 3
        sa, sb = pa[o:o + w * 3], pb[o:o + w * 3]
        for i in range(0, len(sa), 3):
            v = (sb[i] + sb[i + 1] + sb[i + 2]) - (sa[i] + sa[i + 1] + sa[i + 2])
            n += 1; sgn += v; ch += abs(v) > 12
    return ch / n, sgn / n / 3
rows = [l.split() for l in open(d + "/frames.tsv").read().splitlines() if l and not l.startswith("seq")]
pre = [r for r in rows if int(r[1]) < tc - 20000000]
post = [r for r in rows if int(r[1]) > tc]
if not pre or not post or w <= 0:
    print("bad - - no frames on both sides of the commit (%d before, %d after) or no box" % (len(pre), len(post))); sys.exit()
a = d + "/" + pre[-1][-1].rsplit("/", 1)[-1]
worst = (0.0, 0.0, "-")
for r in post[:2] + post[-1:]:
    c, sg = diff(a, d + "/" + r[-1].rsplit("/", 1)[-1])
    if c >= worst[0]: worst = (c, sg, r[0])
# mean limit 0.1 level: with tile pictures (M2) the live layer before and the texture after both go
# through the canvas's 2:1 reduction and mipmaps, and their roundings differ by under a tenth of a
# level on average (measured -0.07, no pixel over 4 levels); the bug this guards was +0.24
print("%s %.4f %.3f frame %s against %s" % ("ok" if worst[0] < 0.002 and abs(worst[1]) < 0.1 else "bad", worst[0], worst[1], worst[2], pre[-1][0]))
PY
  read -r apv apc aps awhy < "$EV/active-pixels.txt"
  acc_check drag-active-pixels "$([[ $apv == ok ]]; echo $?)" \
    "NESTED-1's active tile at place 1 ($gx,$gy ${gw}x$gh) over the commit: $apc of its pixels changed, mean change $aps levels ($awhy; want under 0.002 and 0.1: the bug was 0.011, +0.24)"
else
  acc_fail drag-flip "framecap wrote no frames (see $EV/fc.log)"
fi

# ---- escape-cancel -------------------------------------------------------------------------------
geom > "$EV/geom-before-esc.txt"
read -r fx fy <<< "$(center 12)"
read -r tx ty <<< "$(center 14)"
c0=$(rfield cancels); t0=$(acc_now)
drag "$fx" "$fy" "$tx" "$ty" 12 900
sleep 0.9
kb Escape > /dev/null 2>&1
sleep 0.15; mid=$(rfield phase); st=$(acc_state)
wait "$DRAGPID"; sleep 0.5
geom > "$EV/geom-after-esc.txt"
nc=$(ncwid "$t0")
acc_check escape-cancel "$([[ $nc == 0 && $(rfield cancels) == $((c0 + 1)) && $st == OPEN && $(acc_state) == OPEN && $(ifield taken_buttons) == 0 && $(rfield phase) == IDLE ]] \
  && cmp -s "$EV/geom-before-esc.txt" "$EV/geom-after-esc.txt"; echo $?)" \
  "Escape mid-drag: phase then $mid, state $st then $(acc_state); cancels $c0 -> $(rfield cancels); changeworkspaceid $nc; windows unchanged: $(cmp -s "$EV/geom-before-esc.txt" "$EV/geom-after-esc.txt" && echo yes || echo no); taken_buttons=$(ifield taken_buttons)"

# ---- keys-mid-drag ---------------------------------------------------------------------------------
read -r fx fy <<< "$(center 14)"
read -r tx ty <<< "$(center 12)"
s0=$(rfield shifts); t0=$(acc_now)
drag "$fx" "$fy" "$tx" "$ty" 12 900
sleep 0.9
kb shift+left 60 Return > /dev/null 2>&1
sleep 0.1; st=$(acc_state)
kb Escape > /dev/null 2>&1
wait "$DRAGPID"; sleep 0.5
nc=$(ncwid "$t0")
acc_check keys-mid-drag "$([[ $(rfield shifts) == "$s0" && $st == OPEN && $(acc_state) == OPEN && $nc == 0 ]]; echo $?)" \
  "Shift+Left and Return mid-drag: shifts $s0 -> $(rfield shifts), state $st (want OPEN), then Escape: $(acc_state), changeworkspaceid $nc"

# ---- shift -----------------------------------------------------------------------------------------
geom > "$EV/geom-before-shift.txt"
kb Home > /dev/null 2>&1; sleep 0.3      # the selection on tile 11 (index 0)
t0=$(acc_now)
kb shift+right > /dev/null 2>&1
sleep 0.8
geom > "$EV/geom-after-shift.txt"
sd=$(python3 -I - "$EV/geom-before-shift.txt" "$EV/geom-after-shift.txt" <<'PY'
import sys
want = {"11": "12", "12": "11"}
b = {l.split()[0]: l.split()[1:] for l in open(sys.argv[1])}
a = {l.split()[0]: l.split()[1:] for l in open(sys.argv[2])}
bad = []
for c, (ws, at, size) in b.items():
    w = ws.split("=")[1]
    if c not in a or a[c][0] != "ws=" + want.get(w, w) or a[c][1:] != [at, size]: bad.append("%s %s -> %s" % (c, " ".join([ws, at, size]), " ".join(a.get(c, ["gone"]))))
print("ok" if not bad else "bad " + ", ".join(bad))
PY
)
nc=$(ncwid "$t0")
sl=$(acc_dump | grep -a '^selection ')
t2=$(acc_now)
kb shift+down > /dev/null 2>&1; sleep 0.5
nd=$(ncwid "$t2")
acc_check shift "$([[ $sd == ok && $nc == 3 && $nd == 0 && $(acc_field ws "$sl") == 12 && $(acc_state) == OPEN ]]; echo $?)" \
  "Shift+Right on 11: windows $sd; changeworkspaceid $nc (want 3); selection ws=$(acc_field ws "$sl") (want 12); Shift+Down on 12 (no place below it): $nd events"
# close-cover: Shift+Left on 12 (index 1) renumbers the active workspace (11 <-> 12), Escape 30 ms
# later: the close is held until the cover the commit asked for (bfcavaco.background's slide)
t0=$(acc_now)
kb shift+left 30 Escape > /dev/null 2>&1
acc_waitstate CLOSED 3 > /dev/null; sleep 0.3
# (the commit line is written at its end: its start is us earlier, where the cover counts from;
# CLOSED is decided for a frame's predicted presentation, up to a refresh after the log line)
cl=$(acc_tl_since "$t0" | awk '$2 == "reorder" && $3 == "commit" && /result=ok/ { tc = $1; for (i = 4; i <= NF; i++) { if ($i ~ /^cover_ms=/) cv = substr($i, 10); if ($i ~ /^active=/) ac = substr($i, 8); if ($i ~ /^us=/) us = substr($i, 4) } tc -= us * 1000 }
  $2 == "state" && /to=CLOSED/ && tc { tz = $1; exit } END { printf "%s %s %.0f", cv + 0, ac ? ac : "-", tc && tz ? (tz - tc) / 1e6 : -1 }')
read -r cv ac took <<< "$cl"
acc_check close-cover "$([[ $cv -gt 0 && ${ac%->*} != "${ac#*->}" && $took -ge $(( cv - 21 )) ]]; echo $?)" \
  "Shift+Left then Escape 30 ms later: active $ac, cover $cv ms; CLOSED decided $took ms after the commit began (want at least the cover less a refresh)"
sleep 0.3
cleancheck clean-after-shift

# ---- refused-guest, refused-merged ---------------------------------------------------------------
open_ov
r0=$(rfield refused); d0=$(rfield drags); t0=$(acc_now)
read -r fx fy <<< "$(center 27)"
read -r tx ty <<< "$(center 13)"
drag "$fx" "$fy" "$tx" "$ty" 10 300; wait "$DRAGPID"; sleep 0.4
rg=$(rfield refused); dg=$(rfield drags)
read -r fx fy <<< "$(center 11)"
read -r tx ty <<< "$(center 27)"      # straight down: over the gap, then over the guest
c0=$(rfield commits)
drag "$fx" "$fy" "$tx" "$ty" 10 300; wait "$DRAGPID"; sleep 0.6
nc=$(ncwid "$t0")
tg=$(acc_tl_since "$t0" | awk '$2 == "reorder" && $3 == "target"' | wc -l)
acc_check refused-guest "$([[ $rg == $((r0 + 1)) && $dg == "$d0" && $(rfield drags) == $((d0 + 1)) && $(rfield commits) == "$c0" && $tg == 0 && $nc == 0 ]]; echo $?)" \
  "guest 27 picked up: refused $r0 -> $rg, drags $d0 -> $dg; 11 dragged straight down onto 27: drags $(rfield drags), new targets $tg (want 0), commits $c0 -> $(rfield commits); changeworkspaceid $nc (want 0)"
mkdir -p "$(dirname "$MERGED")"
printf '13\t33\tT11 Fake Monitor\n' > "$MERGED"
r0=$(rfield refused); d0=$(rfield drags); c0=$(rfield commits); t0=$(acc_now)
read -r fx fy <<< "$(center 13)"
read -r tx ty <<< "$(center 11)"
drag "$fx" "$fy" "$tx" "$ty" 10 300; wait "$DRAGPID"; sleep 0.4
rm1=$(rfield refused); dm1=$(rfield drags)
read -r fx fy <<< "$(center 14)"
drag "$fx" "$fy" "$tx" "$ty" 14 300; wait "$DRAGPID"; sleep 0.6
nc=$(ncwid "$t0")
acc_check refused-merged "$([[ $rm1 == $((r0 + 1)) && $dm1 == "$d0" && $(rfield drags) == $((d0 + 1)) && $(rfield commits) == "$c0" && $nc == 0 ]]; echo $?)" \
  "13 merged: picked up -> refused $r0 -> $rm1, drags $d0 -> $dm1; 14 dragged past it onto 11: drags $(rfield drags), commits $c0 -> $(rfield commits); changeworkspaceid $nc (want 0)"
rm -f "$MERGED"

# ---- rollback --------------------------------------------------------------------------------------
acc_opt debug_reorder_fail_step 2
geom > "$EV/geom-before-rb.txt"; wslist > "$EV/ws-before-rb.txt"; cp "$JSON" "$EV/json-before-rb.txt"
f0=$(rfield failures); t0=$(acc_now)
kb Home > /dev/null 2>&1; sleep 0.2; kb Right 60 Right 60 Right > /dev/null 2>&1; sleep 0.3   # selection on 14 (index 3)
kb shift+left > /dev/null 2>&1; sleep 0.9
geom > "$EV/geom-after-rb.txt"; wslist > "$EV/ws-after-rb.txt"
acc_opt debug_reorder_fail_step 0
same=0
cmp -s "$EV/geom-before-rb.txt" "$EV/geom-after-rb.txt" && cmp -s "$EV/ws-before-rb.txt" "$EV/ws-after-rb.txt" && cmp -s "$EV/json-before-rb.txt" "$JSON" && same=1
acc_check rollback "$([[ $same == 1 && $(rfield failures) == $((f0 + 1)) && $(rfield rollbacks) -ge 1 && $(acc_state) == OPEN ]]; echo $?)" \
  "the 2nd rename of Shift+Left on 14 failed: windows, workspaces and JSON as before: $same; failures $f0 -> $(rfield failures); rollbacks $(rfield rollbacks); events $(s2since "$t0" | grep '^changeworkspaceid>>' | sed 's/changeworkspaceid>>//' | tr '\n' ' ')"
close_ov
cleancheck clean-after-rollback

# ---- alt-up-mid-drag -------------------------------------------------------------------------------
open_ov
read -r fx fy <<< "$(center 12)"
read -r tx ty <<< "$(center 15)"
t0=$(acc_now); a0=$(rfield aborts)
drag "$fx" "$fy" "$tx" "$ty" 12 900
sleep 0.9
kb alt+up > /dev/null 2>&1
s=$(acc_waitstate CLOSED 3)
wait "$DRAGPID"; sleep 0.5
nc=$(ncwid "$t0")
acc_check alt-up-mid-drag "$([[ $s == CLOSED && $nc == 0 && $(rfield aborts) == $((a0 + 1)) && $(rfield phase) == IDLE ]]; echo $?)" \
  "Alt+Up mid-drag: state $s, aborts $a0 -> $(rfield aborts), changeworkspaceid $nc (want 0)"
cleancheck clean-after-alt-up

# ---- output-mid-drag --------------------------------------------------------------------------------
geom > "$EV/geom-before-out.txt"
open_ov
read -r fx fy <<< "$(center 12)"
read -r tx ty <<< "$(center 14)"
t0=$(acc_now); a0=$(rfield aborts); mark=$(acc_logmark)
drag "$fx" "$fy" "$tx" "$ty" 12 1200
sleep 0.9
hc output remove NESTED-1 > /dev/null; sleep 0.3
ph=$(rfield phase); st=$(acc_state)
wait "$DRAGPID"; sleep 0.4
tb=$(ifield taken_buttons)
close_ov
hc output create headless NESTED-1 > /dev/null; sleep 1.0
for w in 11 12 13 14 15 27; do
  if hc -j workspaces | python3 -c 'import json,sys
sys.exit(0 if any(w.get("id") == int(sys.argv[1]) and w.get("monitor") != "NESTED-1" for w in json.load(sys.stdin)) else 1)' "$w"; then
    hc dispatch "hl.dsp.workspace.move({ workspace = \"$w\", monitor = \"NESTED-1\" })" > /dev/null
  fi
done
hc dispatch 'hl.dsp.focus({ workspace = "11" })' > /dev/null; sleep 0.5
nc=$(ncwid "$t0")
n1=$(hc -j monitors | python3 -c 'import json,sys
print(" ".join("%s@%d,%d" % (m["name"], m["x"], m["y"]) for m in json.load(sys.stdin) if m["name"] == "NESTED-1") or "none")')
acc_check output-mid-drag "$([[ $nc == 0 && $(rfield aborts) -ge $((a0 + 1)) && $ph == IDLE && $tb == 0 && $n1 == "NESTED-1@0,0" ]]; echo $?)" \
  "NESTED-1 removed mid-drag: phase $ph, state $st, aborts $a0 -> $(rfield aborts), changeworkspaceid $nc (want 0), taken_buttons after the release $tb; output back: $n1"
cleancheck clean-after-output

# ---- unload-mid-drag -----------------------------------------------------------------------------
open_ov
read -r fx fy <<< "$(center 12)"
read -r tx ty <<< "$(center 14)"
t0=$(acc_now)
drag "$fx" "$fy" "$tx" "$ty" 12 1200
sleep 0.9
"$HS/unload-plugin.sh" > "$EV/unload.log" 2>&1; ul=$?
wait "$DRAGPID"; sleep 0.5
nc=$(ncwid "$t0")
rec=$(tail -n 1 "$XDGR/state/omaspaces/unload-counts" 2>/dev/null)
left=$(python3 -I -c 'import re,sys
kv = dict(re.findall(r"(\w+)=(\d+)", sys.argv[1]))
bad = [k for k in ("listeners_live", "timers_live", "dolaters_pending", "grabs_live") if kv.get(k) != "0"]
print("ok" if kv and not bad else "bad " + " ".join(bad))' "$rec")
mkdir -p "$H/plugin-copies"; cp "$SO" "$H/plugin-copies/t11-reload.so"   # a new path: no stale dlopen handle
"$HS/load-plugin.sh" --opt debug_timing=1 "$H/plugin-copies/t11-reload.so" > "$EV/reload.log" 2>&1 || acc_error "the build did not load again (see $EV/reload.log)"
acc_check unload-mid-drag "$([[ $ul == 0 && $nc == 0 && $left == ok && $(acc_state) == CLOSED ]]; echo $?)" \
  "unloaded mid-drag (status $ul): changeworkspaceid $nc (want 0); unload counts $left ($rec); loaded again: $(acc_state)"
cleancheck clean-after-unload
open_ov
read -r x y <<< "$(center 13)"
click "$x" "$y" > /dev/null 2>&1
s=$(acc_waitstate CLOSED 3); sleep 0.3
a=$(acc_active_ws NESTED-1)
acc_check click-after-unload "$([[ $s == CLOSED && $a == 13 ]]; echo $?)" "after the reload, a click on tile 13: state $s, NESTED-1 shows $a (want 13)"
cleancheck clean-after-click

# ---- drag-in-settle, close-in-settle, shift-repeat -------------------------------------------------
wsat() { awk -v k="$1" '/^monitor id=/ { on = ($3 == "name=NESTED-1") } on && $1 == "tile" && $2 == "index=" k { print substr($3, 4); exit }' <(acc_dump); }
open_ov
geom > "$EV/geom-before-settle.txt"
d0=$(rfield drags); c0=$(rfield commits); f0=$(rfield failures); t0=$(acc_now)
read -r ax ay <<< "$(center "$(wsat 2)")"; read -r bx by <<< "$(center "$(wsat 0)")"
read -r cx cy <<< "$(center "$(wsat 3)")"; read -r ex ey <<< "$(center "$(wsat 1)")"
# one gesture: index 2 onto index 0 (released after a short hold), then 100 ms later, while the
# tiles still glide (SETTLE), index 3 pressed and dragged onto index 1
args=(abs "$ax" "$ay" "$LW" "$LH" sleep 200 down sleep 60)
for i in $(seq 10); do args+=(rel $(( (bx - ax) * i / 10 - (bx - ax) * (i - 1) / 10 )) $(( (by - ay) * i / 10 - (by - ay) * (i - 1) / 10 )) sleep 30); done
args+=(sleep 250 up sleep 100 abs "$cx" "$cy" "$LW" "$LH" down)
for i in $(seq 10); do args+=(sleep 30 rel $(( (ex - cx) * i / 10 - (ex - cx) * (i - 1) / 10 )) $(( (ey - cy) * i / 10 - (ey - cy) * (i - 1) / 10 ))); done
args+=(sleep 300 up sleep 60)
ptr "${args[@]}" > /dev/null 2>&1
sleep 0.8
geom > "$EV/geom-after-settle.txt"
carried=$(acc_tl_since "$t0" | awk '$2 == "reorder" && $3 == "drag" && / carried=1/' | wc -l)
sd=$(python3 -I - "$EV/geom-before-settle.txt" "$EV/geom-after-settle.txt" <<'PY'
import sys
want = {"11": "13", "12": "14", "13": "11", "14": "12"}   # [a b c d e] -> [c a b d e] -> [c d a b e]
b = {l.split()[0]: l.split()[1:] for l in open(sys.argv[1])}
a = {l.split()[0]: l.split()[1:] for l in open(sys.argv[2])}
bad = []
for c, (ws, at, size) in b.items():
    w = ws.split("=")[1]
    if c not in a or a[c][0] != "ws=" + want.get(w, w) or a[c][1:] != [at, size]: bad.append("%s %s -> %s" % (c, " ".join([ws, at, size]), " ".join(a.get(c, ["gone"]))))
print("ok" if not bad else "bad " + ", ".join(bad))
PY
)
acc_check drag-in-settle "$([[ $sd == ok && $(rfield drags) == $((d0 + 2)) && $(rfield commits) == $((c0 + 2)) && $(rfield failures) == "$f0" && $carried == 1 && $(acc_state) == OPEN && $(ifield taken_buttons) == 0 ]]; echo $?)" \
  "a drag 100 ms after a drop (the first move still gliding): drags $d0 -> $(rfield drags) (want +2), commits $c0 -> $(rfield commits) (want +2), picked up with the glides carried: $carried (want 1); windows $sd; taken_buttons=$(ifield taken_buttons)"
# Escape mid-drag, then Escape 70 ms later (the natural double Escape): the close starts while the
# tiles glide home, and they glide on during CLOSING (no jump on its first frame, no abort)
a0=$(rfield aborts); t0=$(acc_now)
read -r fx fy <<< "$(center "$(wsat 1)")"; read -r tx ty <<< "$(center "$(wsat 3)")"
drag "$fx" "$fy" "$tx" "$ty" 12 900
sleep 0.9
kb Escape 70 Escape > /dev/null 2>&1
sleep 0.05; ph=$(rfield phase); st=$(acc_state)
acc_waitstate CLOSED 3 > /dev/null
wait "$DRAGPID"; sleep 0.4
gl=$(acc_tl_since "$t0" | awk '$2 == "state" && /to=CLOSING/ && !tc { tc = $1 } $2 == "reorder" && $3 == "end" && tc && !te { te = $1; why = $4 }
  END { printf "%s %.0f", why ? substr(why, 5) : "-", tc && te ? (te - tc) / 1e6 : -1 }')
read -r gwhy gms <<< "$gl"
nc=$(ncwid "$t0")
acc_check close-in-settle "$([[ $ph == SETTLE && $st == CLOSING && ( $gwhy == settled || $gwhy == closed ) && $gms -ge 60 && $(rfield aborts) == "$a0" && $nc == 0 && $(rfield phase) == IDLE ]]; echo $?)" \
  "Escape then Escape 70 ms later: 50 ms into the close phase $ph, state $st (want SETTLE, CLOSING); the glide ended ($gwhy) $gms ms into the close (want at least 60); aborts $a0 -> $(rfield aborts); changeworkspaceid $nc"
cleancheck clean-after-settle
# a held Shift+Right moves the tile again after each settle (QML gets Qt's auto-repeat)
open_ov
kb Home > /dev/null 2>&1; sleep 0.3
s0=$(rfield shifts); c0=$(rfield commits); t0=$(acc_now)
kb press:shift+right 1500 release:shift+right > /dev/null 2>&1
sleep 0.6
ns=$(( $(rfield shifts) - s0 )); ncm=$(( $(rfield commits) - c0 ))
nr=$(acc_tl_since "$t0" | awk '$2 == "repeat" && / action=shift_right/' | wc -l)
sl=$(acc_dump | grep -a '^selection ')
acc_check shift-repeat "$([[ $ns -ge 3 && $ncm == "$ns" && $nr -ge 3 && $(acc_field index "$sl") == "$ns" && $(acc_state) == OPEN ]]; echo $?)" \
  "Shift+Right held 1.5 s on index 0: $ns shift(s) (want at least 3), $ncm commit(s), $nr repeat(s); the selection at index $(acc_field index "$sl") (want $ns)"
close_ov
cleancheck clean-after-repeat

# ---- shift-zoom -----------------------------------------------------------------------------------
# shift-zoom: the selected tile keeps its zoom across the renaming commit
open_ov
t0=$(acc_now)
kb Home Right > /dev/null 2>&1; sleep 0.6
kb shift+left > /dev/null 2>&1; sleep 0.8
zz=$(acc_tl_since "$t0" | awk -v m="$MON1" '
  function zof(l,  s, z) { if (!match(l, / sel=[-0-9]+/)) return ""; s = substr(l, RSTART + 5, RLENGTH - 5)
    if (s == "-1" || !match(l, " zs=[^ ]*" )) return ""; z = substr(l, RSTART + 4, RLENGTH - 4)
    if (!match(z, "(^|,)" s ":[0-9.]+")) return ""; z = substr(z, RSTART, RLENGTH); sub(/^,/, "", z); return z }
  $2 == "reorder" && $3 == "commit" && / result=ok/ { c = 1; next }
  $2 == "draw" && $0 ~ (" mon=" m " ") { z = zof($0); if (!c) last = z; else if (!after && z != "") { after = z } }
  END { printf "%s %s", last == "" ? "-" : last, after == "" ? "-" : after }')
read -r zb za <<< "$zz"
close_ov
acc_check shift-zoom "$([[ $zb != - && $za != - && ${zb%%:*} != "${za%%:*}" ]] && awk -v a="${zb#*:}" -v b="${za#*:}" 'BEGIN{d=a-b; if(d<0)d=-d; exit !(a > 1.01 && d < 0.005)}'; echo $?)" \
  "the selection's zoom in the last frame before the commit $zb, in the first after it $za (want the same zoom > 1 under the new id)"

acc_health health
acc_done
