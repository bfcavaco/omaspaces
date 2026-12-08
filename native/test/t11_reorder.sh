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
#                        the selection on 11 index 0, commits=1, state OPEN, no button left taken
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
acc_check drag-commit "$([[ $gd == ok && $a1 == 12 && $focus1 == "$focus0" && $(acc_field commits "$rs") == 1 && $(acc_field failures "$rs") == 0 \
  && $(acc_field ws "$sl") == 11 && $(acc_field index "$sl") == 0 && $(acc_state) == OPEN && $(ifield taken_buttons) == 0 ]]; echo $?)" \
  "windows $gd; NESTED-1 shows $a1 (want 12); focus $focus0 -> $focus1; $(acc_field commits "$rs") commit(s), $(acc_field failures "$rs") failure(s), last $(acc_field last "$rs"); selection ws=$(acc_field ws "$sl") index=$(acc_field index "$sl"); taken_buttons=$(ifield taken_buttons)"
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

acc_health health
acc_done
