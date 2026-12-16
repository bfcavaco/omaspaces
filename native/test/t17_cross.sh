#!/usr/bin/env bash
# T17 cross: a tile moved to another monitor's board, by Shift+Alt+Left/Right (to the end of the
# neighbour's own tiles) or by a drag onto the other board (in at the place dropped on). The
# workspace goes to that monitor under that board's next id, the near board's later tiles close
# up, the far board's later ones move up one, and the wallpapers' JSON follows.
#
# Scene m1 (NESTED-1 | NESTED-2 | NESTED-3, side by side) plus foot windows: t17-a on 11, t17-b on
# 12, t17-c on 13, t17-d on 22. NESTED-1 shows 11 and NESTED-2 21 at each case's start.
# Checks:
#   key-right    12 selected, Shift+Alt+Right: b on 26@NESTED-2 (after 21..25), c 13 -> 12, the
#                views unchanged (11, 21), the selection 26 on NESTED-2, OPEN; the JSON: 12's old
#                wallpaper under 26 with monitor NESTED-2's model, 13's under 12
#   coords       every window of the moved workspace inside its new monitor at once (Hyprland lays
#                a hidden workspace out again only when shown: its tile would draw them elsewhere)
#   key-left     back with Shift+Alt+Left: b on 16@NESTED-1 (after NESTED-1's own 11..15)
#   shown        the shown 11 moved right: NESTED-1 shows the tile after it (renumbered 11), no
#                stray workspace, NESTED-2 still 21, a on NESTED-2
#   drag         a drag of NESTED-1's shown 11 onto NESTED-2 left of tile 22: it goes in as 22, the
#                later ones move up (d 22 -> 23, a 26 -> 27), NESTED-1 shows another of its own
#   drag-bar     mid-drag over NESTED-2: the dump says over=NESTED-2 over_to=1 over_ok=1
#   empty        a workspace with no window is refused (Hyprland drops it once hidden)
#   rollback     14 (b) to NESTED-2 with the 2nd rename failing (debug_reorder_fail_step): every step undone, the JSON
#                and both views as before, OPEN
#   full         NESTED-2's own tiles up to 30: Shift+Alt+Right is refused, nothing moves
#   edge         Shift+Alt+Left on NESTED-1 (no monitor to its left): nothing
#   health       no crash, clean
#   usage: t17_cross.sh PLUGIN.so [--quick|--full]   (both run the same checks)
set -uo pipefail
source "$(dirname "$(readlink -f "$0")")/lib/acc.sh"
acc_init T17 "$@"

extra=$(acc_extra t17 <<'LUAEOF'
hl.window_rule({ name = "t17-a", match = { class = "^t17-a$" }, workspace = "11 silent" })
hl.window_rule({ name = "t17-b", match = { class = "^t17-b$" }, workspace = "12 silent" })
hl.window_rule({ name = "t17-c", match = { class = "^t17-c$" }, workspace = "13 silent" })
hl.window_rule({ name = "t17-d", match = { class = "^t17-d$" }, workspace = "22 silent" })
hl.window_rule({ name = "t17-f", match = { class = "^t17-f$" }, workspace = "30 silent" })
LUAEOF
)
acc_scene m1 "$extra"
client keeper-ptr "$T/vptr" sleep 600000
for c in a b c d; do client "t17$c" foot --app-id="t17-$c" sh -c 'exec cat > /dev/null'; done
for c in a b c d; do [[ -n $(acc_wait_class "t17-$c" 10) ]] || acc_error "window t17-$c did not map"; done
acc_load

JSON="$XDGR/config/omarchy/workspace-backgrounds.json"
read -r LW LH <<< "$(hc -j monitors | python3 -c 'import json,sys
m = [x for x in json.load(sys.stdin) if not x.get("disabled")]
print(max(x["x"] + round(x["width"] / x["scale"]) for x in m), max(x["y"] + round(x["height"] / x["scale"]) for x in m))')"
MODEL2=$(hc -j monitors | python3 -I -c 'import json,sys; print(next(m["model"] or m["name"] for m in json.load(sys.stdin) if m["name"] == "NESTED-2"))')

places() {  # "a=12@NESTED-1 ..." of our windows (the workspace's monitor)
  local wm
  wm=$(hc -j workspaces)
  hc -j clients | python3 -I -c 'import json,sys
wm = {w["id"]: w["monitor"] for w in json.loads(sys.argv[1])}
print(" ".join(sorted("%s=%s@%s" % (c["class"][4:], c["workspace"]["id"], wm.get(c["workspace"]["id"], "?")) for c in json.load(sys.stdin) if c["class"].startswith("t17-"))))' "$wm"
}
monname() { hc -j monitors | python3 -I -c 'import json,sys; print(next((x["name"] for x in json.load(sys.stdin) if x["id"] == int(sys.argv[1])), "?"))' "$1"; }
wsids() { hc -j workspaces | python3 -I -c 'import json,sys; print(" ".join("%s@%s" % (w["id"], w["monitor"]) for w in sorted(json.load(sys.stdin), key=lambda w: w["id"]) if w["id"] > 0))'; }
selws() { acc_field ws "$(acc_dump | grep -a '^selection ')"; }
selmon() { monname "$(acc_field mon "$(acc_dump | grep -a '^selection ')")"; }
rfield() { acc_field "$1" "$(acc_dump | grep -a '^reorder ')"; }
json_get() {  # ID -> "file monitor desktop" of the JSON entry, or "-"
  python3 -I -c 'import json,sys
d = json.load(open(sys.argv[1])).get("workspaces", {})
e = d.get(sys.argv[2])
print("%s %s %s" % (e["path"].rsplit("/", 1)[-1], e.get("monitor"), e.get("desktop")) if e else "-")' "$JSON" "$1"
}
base() {
  [[ $(acc_state) == CLOSED ]] || { kb Escape > /dev/null 2>&1; acc_waitstate CLOSED 3 > /dev/null; }
  hc dispatch 'hl.dsp.focus({ workspace = "21" })' > /dev/null; sleep 0.2
  hc dispatch 'hl.dsp.focus({ workspace = "11" })' > /dev/null; sleep 0.4
}
open_ov() { hc omaspaces open > /dev/null; [[ $(acc_waitstate OPEN 3) == OPEN ]] || acc_error "the overview did not open"; sleep 0.4; }
keys() { kb "$@" > /dev/null 2>&1; sleep 0.8; }

# ---- key-right / key-left ------------------------------------------------------------------------
base; open_ov
keys Home Right shift+alt+Right
p=$(places); a1=$(acc_active_ws NESTED-1); a2=$(acc_active_ws NESTED-2); sw=$(selws); sm=$(selmon); st=$(acc_state)
j26=$(json_get 26); j12=$(json_get 12)
acc_check key-right "$([[ $p == "a=11@NESTED-1 b=26@NESTED-2 c=12@NESTED-1 d=22@NESTED-2" && $a1 == 11 && $a2 == 21 && $sw == 26 && $sm == NESTED-2 && $st == OPEN \
  && $j26 == "wp-12.png $MODEL2 6" && $j12 == "wp-13.png NESTED 2" ]]; echo $?)" \
  "windows $p; shown $a1 $a2 (11 21); selected $sw on $sm (26 NESTED-2); $st; json 26: $j26 (wp-12.png $MODEL2 6), 12: $j12 (wp-13.png NESTED 2)"
off=$(hc -j clients | python3 -I -c 'import json,sys
mons = {m["id"]: m for m in json.loads(sys.argv[1])}
bad = []
for c in json.load(sys.stdin):
    m = mons.get(c["monitor"])
    if c["class"].startswith("t17-") and m and not (m["x"] <= c["at"][0] < m["x"] + m["width"]):
        bad.append("%s at %s on %s" % (c["class"], c["at"][0], m["name"]))
print(", ".join(bad) or "none")' "$(hc -j monitors)")
acc_check coords "$([[ $off == none ]]; echo $?)" "windows outside their monitor after the move (Hyprland lays a hidden workspace out only when shown; relayout): $off"
keys shift+alt+Left
p=$(places); sw=$(selws); sm=$(selmon)
acc_check key-left "$([[ $p == "a=11@NESTED-1 b=16@NESTED-1 c=12@NESTED-1 d=22@NESTED-2" && $sw == 16 && $sm == NESTED-1 ]]; echo $?)" \
  "windows $p (b back on NESTED-1 after its own tiles 11..15: 16); selected $sw on $sm; workspaces $(wsids)"

# ---- shown: the active 11 moved right ------------------------------------------------------------
base; open_ov
keys Home shift+alt+Right
p=$(places); a1=$(acc_active_ws NESTED-1); a2=$(acc_active_ws NESTED-2); w=$(wsids)
stray=$(hc -j workspaces | python3 -I -c 'import json,sys; print(len([w for w in json.load(sys.stdin) if 0 < w["id"] < 10]))')
acc_check shown "$([[ $p == "a=26@NESTED-2 b=15@NESTED-1 c=11@NESTED-1 d=22@NESTED-2" && $a1 == 11 && $a2 == 21 && $stray == 0 ]]; echo $?)" \
  "windows $p; NESTED-1 shows $a1 (11: c, renumbered), NESTED-2 $a2 (21); stray workspaces $stray; $w"

# ---- drag: NESTED-1's 11 (c) dropped on NESTED-2 left of 22 ----------------------------------------
base; open_ov
read -r fx fy <<< "$(acc_tile_center NESTED-1 11)"
read -r tx ty w h <<< "$(acc_tile NESTED-2 22)"
tx=$(( tx + w / 5 )); ty=$(( ty + h / 2 ))
args=(abs "$fx" "$fy" "$LW" "$LH" sleep 200 down sleep 60)
for i in $(seq 20); do args+=(rel $(( (tx - fx) * i / 20 - (tx - fx) * (i - 1) / 20 )) $(( (ty - fy) * i / 20 - (ty - fy) * (i - 1) / 20 )) sleep 30); done
args+=(sleep 700 up sleep 60)
ptr "${args[@]}" > /dev/null 2>&1 &
pid=$!
sleep 1.4
over=$(rfield over); ot=$(rfield over_to); ok=$(rfield over_ok); ph=$(rfield phase)
wait "$pid"; sleep 0.8
acc_check drag-bar "$([[ $ph == DRAG && $(monname "$over") == NESTED-2 && $ot == 1 && $ok == 1 ]]; echo $?)" \
  "mid-drag: phase $ph, over $(monname "$over") over_to $ot over_ok $ok (want DRAG NESTED-2 1 1)"
p=$(places); a1=$(acc_active_ws NESTED-1); a2=$(acc_active_ws NESTED-2); st=$(acc_state)
acc_check drag "$([[ $p == "a=27@NESTED-2 b=14@NESTED-1 c=22@NESTED-2 d=23@NESTED-2" && $a1 == 14 && $a2 == 21 && $st == OPEN ]]; echo $?)" \
  "windows $p (c in as 22, d 22 -> 23, a 26 -> 27, b 15 -> 14); shown $a1 $a2 (14: the nearest of its own that exists, b; 21); $st; $(rfield last)"

# ---- empty: the shown 11 has no window (b moved away): refused ------------------------------------
base; open_ov
before=$(places); ref0=$(rfield refused)
keys Home shift+alt+Right
p=$(places); ref1=$(rfield refused); w=$(wsids)
acc_check empty "$([[ $p == "$before" && $ref1 -gt $ref0 && $w == *"11@NESTED-1"* ]]; echo $?)" "an empty 11: windows $p (unchanged); refused $ref0 -> $ref1; $w"

# ---- rollback: the 2nd rename fails (debug_reorder_fail_step): everything as it was -----------------
base; open_ov
read -r x y <<< "$(acc_tile_center NESTED-1 14)"; move "$x" "$y" > /dev/null 2>&1; sleep 0.5
before=$(places); jb=$(md5sum < "$JSON"); f0=$(rfield failures)
acc_opt debug_reorder_fail_step 2
keys shift+alt+Right
acc_opt debug_reorder_fail_step 0
p=$(places); ja=$(md5sum < "$JSON"); f1=$(rfield failures); a1=$(acc_active_ws NESTED-1); a2=$(acc_active_ws NESTED-2)
acc_check rollback "$([[ $p == "$before" && $ja == "$jb" && $f1 -gt $f0 && $a1 == 11 && $a2 == 21 && $(acc_state) == OPEN ]]; echo $?)" \
  "14 (b, hovered) to NESTED-2 with its 2nd rename failing: windows $p (unchanged: $before); JSON $([[ $ja == "$jb" ]] && echo unchanged || echo CHANGED); failures $f0 -> $f1; shown $a1 $a2 (11 21); $(wsids)"

# ---- full: NESTED-2's own tiles reach 30 -----------------------------------------------------------
base
client t17f foot --app-id=t17-f sh -c 'exec cat > /dev/null'
[[ -n $(acc_wait_class t17-f 10) ]] || acc_error "window t17-f did not map"
hc dispatch 'hl.dsp.workspace.move({ workspace = "30", monitor = "NESTED-2" })' > /dev/null
base; open_ov
before=$(places); ref0=$(rfield refused)
keys Home shift+alt+Right
p=$(places); ref1=$(rfield refused)
acc_check full "$([[ $p == "$before" && $ref1 -gt $ref0 ]]; echo $?)" "NESTED-2 has 30: windows $p (unchanged); refused $ref0 -> $ref1"

# ---- edge -----------------------------------------------------------------------------------------
before=$(places)
keys Home shift+alt+Left
p=$(places)
acc_check edge "$([[ $p == "$before" && $(acc_state) == OPEN ]]; echo $?)" "Shift+Alt+Left on the leftmost monitor: windows $p (unchanged)"

kb Escape > /dev/null 2>&1; acc_waitstate CLOSED 3 > /dev/null; sleep 0.4
c=$(acc_clean)
acc_check clean "$([[ $c == clean ]]; echo $?)" "$c"
acc_health health
acc_done
