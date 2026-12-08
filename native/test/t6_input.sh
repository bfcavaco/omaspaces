#!/usr/bin/env bash
# T6 input and parity (design §11.2, R7; §9.1, §9.2; O8, O9, O21, O22).
#
# Scene live-light with its bind stand-ins (scenes/standins.lua: every shape the user's config
# uses, each logging its name) and these test windows (conflog, each logging its input):
#   t6-keys   on 14 (NESTED-1), --lone-alt: the focused client of the keyboard checks
#   t6-lock   on 15 (NESTED-1), --lock-pointer: a pointer-locked client (a game, a 3D viewer)
#   t6-ptr    on 31 (NESTED-3), --popup-grab --dnd: grabbing popup, drag and drop, pointer leave
#   t6-fm     on 36 (NESTED-3), next to the foot already there: follow_mouse
#   t6-float  on 24 (NESTED-2), floating, its titlebars.so close button under tile 22
# The close button of titlebars.so only logs "titlebar-close" (scenes/live.lua).
# Checks:
#   standins        while open, each stand-in chord fires its bind exactly once and the overview
#                   stays open; the non-consuming Escape fires and closes; Ctrl+Alt+code:11
#                   fires and really switches NESTED-3 to 32 while open
#   keys            the overview's keys act (keyact lines for Right, Left, End, Home, Tab), and
#                   Right then Return commits the next tile
#   client-keys     the focused conflog gets no key press while open, and no key is left held
#   lone-alt        (O22) no menu toggle in the lone-Alt client over an Alt+Up open and close,
#                   or the fallback (a keyboard leave at open) is active
#   tile-click-*    a click on each tile of each board commits that tile (after a hover that
#                   selects it), per monitor
#   no-commit-*     clicks over the bar, the dock, a notification card and empty space commit
#                   nothing and the overview stays open
#   titlebar        a click on the tile over the floating window's close button commits the
#                   tile; the button does not fire and the window stays (with a control click
#                   on the button while closed, which must fire it)
#   lock            the pointer-locked client is unlocked at open, gets no relative motion while
#                   open, and hover still selects the tile under the pointer
#   popup           a grabbing popup is dismissed at open
#   leave           (O21) the client under the pointer gets a pointer leave at open
#   held-button     a button pressed before the open and held: its release reaches the client
#                   (after the close and while open), the leave follows it, no Hyprland error
#   dnd             a drag in progress at open: no crash, the drag ends, the overview ends
#                   CLOSED and a later click reaches the client
#   follow-mouse-N  keyboard focus is unchanged by an open and Escape close with the pointer
#                   resting over another window, for follow_mouse 0, 1 and 2 (O21)
#   screenshot      a screenshot taken while open shows the overview (O9)
#   socket2         openlayer>>bfcavaco-omaspaces, omaspaces>>opened, closelayer>> and
#                   omaspaces>>closed reach a Socket2 client, once per open and close (O8)
# --quick and --full run the same checks (no counts in §11.2 for T6); --full clicks every tile,
# --quick the first two and the last tile of each board.
#   usage: t6_input.sh PLUGIN.so [--quick|--full]
set -uo pipefail
source "$(dirname "$(readlink -f "$0")")/lib/acc.sh"
acc_init T6 "$@"

extra=$(acc_extra t6 <<'LUA'
-- T6's test windows (conflog with app ids t6-*).
hl.window_rule({ name = "t6-keys", match = { class = "^t6-keys$" }, workspace = "14" })
hl.window_rule({ name = "t6-lock", match = { class = "^t6-lock$" }, workspace = "15" })
hl.window_rule({ name = "t6-ptr", match = { class = "^t6-ptr$" }, workspace = "31" })
hl.window_rule({ name = "t6-fm", match = { class = "^t6-fm$" }, workspace = "36" })
-- 600x400 at (245, 601) of NESTED-2: its close button (bar above the window, button 21 px from
-- the right edge, 16 px above the top) lands on (824, 585), the centre of tile 22.
hl.window_rule({ name = "t6-float", match = { class = "^t6-float$" }, workspace = "24", float = true, size = { 600, 400 }, move = { 245, 601 } })
LUA
)
acc_scene live-light "$extra"
client keeper-ptr "$T/vptr" sleep 600000
client s2 "$T/s2log" --filter openlayer,closelayer,omaspaces --log "$EV/s2.log"
for w in keys:--lone-alt lock:--lock-pointer ptr:--popup-grab fm: float:; do
  name=${w%%:*} flags=${w#*:}
  args=()
  [[ -n $flags ]] && args+=("$flags")
  [[ $name == lock ]] && args+=(--motion)
  [[ $name == ptr ]] && args+=(--dnd)
  client "t6$name" "$T/conflog" --app-id "t6-$name" "${args[@]}" --log "$EV/clog-$name.log" --no-frame-log
done
for w in keys lock ptr fm float; do
  [[ -n $(acc_wait_class "t6-$w" 10) ]] || acc_error "window t6-$w did not map"
done
acc_load
hc dispatch 'hl.dsp.focus({ workspace = 11 })' > /dev/null
hc dispatch 'hl.dsp.focus({ workspace = 24 })' > /dev/null
hc dispatch 'hl.dsp.focus({ workspace = 35 })' > /dev/null
sleep 0.8
BASE="11 24 35"   # the active workspaces of NESTED-1..3 between the phases
restore() {
  local w
  for w in $BASE; do hc dispatch "hl.dsp.focus({ workspace = $w })" > /dev/null; done
  sleep 0.6
}
M1=$(acc_monid NESTED-1) M2=$(acc_monid NESTED-2) M3=$(acc_monid NESTED-3)
declare -A MID=([NESTED-1]=$M1 [NESTED-2]=$M2 [NESTED-3]=$M3) MX=([NESTED-1]=0 [NESTED-2]=2560 [NESTED-3]=5120)
standins() { cat "$STATE/standins.log" 2>/dev/null; }
since() { awk -v a="$2" -v b="${3:-0}" '$1+0 >= a+0 && (b+0 == 0 || $1+0 <= b+0)' "$1"; }   # FILE T0 [T1]
open_kb() { kb alt+up > /dev/null 2>&1; [[ $(acc_waitstate OPEN 3) == OPEN ]]; }
close_any() { [[ $(acc_state) == CLOSED ]] || { hc omaspaces close > /dev/null; acc_waitstate CLOSED 3 > /dev/null; }; }
center_of() {  # CLASS -> "x y" (layout coordinates of the window's centre)
  hc -j clients | python3 -c 'import json,sys
for c in json.load(sys.stdin):
    if c["class"] == sys.argv[1]:
        print(c["at"][0] + c["size"][0] // 2, c["at"][1] + c["size"][1] // 2); break' "$1"
}
last_select() {  # T0 -> "mon ws shown" of the last select line since T0
  acc_tl_since "$1" | awk '$2 == "select" { m = $3; w = $4; s = $6 } END { gsub("mon=", "", m); gsub("ws=", "", w); gsub("shown=", "", s); print m, w, s }'
}

# ---- keyboard: stand-ins, overview keys, focused client, lone Alt -------------------------
hc dispatch 'hl.dsp.focus({ workspace = 14 })' > /dev/null
sleep 0.6
[[ $(acc_activewin) == t6-keys ]] || acc_error "t6-keys is not focused (focused: $(acc_activewin))"
: > "$STATE/standins.log"
t_open=$(acc_now)
open_kb || acc_error "the overview did not open"
CHORDS=(ctrl+alt+code:87:ctrl-alt-kp1 ctrl+alt+Left:ctrl-alt-left ctrl+alt+Right:ctrl-alt-right
  ctrl+alt+shift+Left:ctrl-alt-shift-left ctrl+alt+shift+Right:ctrl-alt-shift-right ctrl+alt+s:ctrl-alt-s
  alt+shift+s:alt-shift-s ctrl+space:ctrl-space alt+Tab:alt-tab alt+Home:alt-home-locked alt+End:alt-end-locked
  ctrl+alt+m:ctrl-alt-m ctrl+alt+space:ctrl-alt-space ctrl+alt+Tab:ctrl-alt-tab super+5:super-5
  XF86AudioRaiseVolume:volume-up)
steps=()
for c in "${CHORDS[@]}"; do steps+=("${c%:*}" 120); done   # CHORD:NAME (the chord may hold a colon)
kb --log "$EV/vkbd-standins.log" "${steps[@]}" > /dev/null 2>&1
sleep 0.2
s_mid=$(acc_state)
t_keys=$(acc_now)
kb Right 120 Left 120 End 120 Home 120 Tab 120 > /dev/null 2>&1
sleep 0.2
s_keys=$(acc_state)
kb Escape > /dev/null 2>&1
s_esc=$(acc_waitstate CLOSED 3)
sleep 0.3
t_close=$(acc_now)
log=$(standins)
missing=() twice=()
for c in "${CHORDS[@]}" x:escape-nonconsuming; do
  n=$(grep -cx -- "${c##*:}" <<< "$log")
  (( n == 0 )) && missing+=("${c##*:}")
  (( n > 1 )) && twice+=("${c##*:}x$n")
done
altrel=$(grep -cx 'alt-release-Alt_L' <<< "$log")
acc_check standins "$([[ ${#missing[@]} == 0 && ${#twice[@]} == 0 && $s_mid == OPEN && $altrel -ge 1 ]]; echo $?)" \
  "$(( ${#CHORDS[@]} + 1 - ${#missing[@]} ))/$(( ${#CHORDS[@]} + 1 )) stand-ins fired once while open (missing: ${missing[*]:-none}; more than once: ${twice[*]:-none}); the Alt release bind fired ${altrel}x; state after the chords: $s_mid"
acts=$(acc_tl_since "$t_keys" "$t_close" | awk '$2 == "keyact" { for (i = 3; i <= NF; i++) if ($i ~ /^action=/) { sub("action=", "", $i); printf "%s ", $i } }')
sel=$(acc_tl_since "$t_keys" "$t_close" | grep -c ' select ')
acc_check keys-move "$([[ $acts == "right left end home right close "* && $sel -ge 4 && $s_keys == OPEN ]]; echo $?)" \
  "overview key actions: ${acts:-none}; $sel selection changes; state $s_keys"
acc_check escape "$([[ $s_esc == CLOSED ]] && grep -qx escape-nonconsuming <<< "$log"; echo $?)" \
  "Escape: the non-consuming bind fired and the overview closed (state $s_esc)"
# The focused client: key presses made while open, by the keys' own times (whole ms, from
# vkbd): after the opening chord's key (the toggle's anchor) and before CLOSED. The Alt of the
# opening chord is pressed before its Up, so the client may see that one (§9.1).
read -r a_ms c_ms < <(acc_tl_since "$t_open" "$t_close" | awk '
  $2 == "toggle" && $5 == "state=CLOSED" && !a { a = $6; sub("anchor=", "", a) }
  $2 == "state" && $4 == "to=CLOSED" { c = $1 }
  END { printf "%d %d\n", a / 1e6, c / 1e6 }')
presses=$(awk -v a="$a_ms" -v c="$c_ms" '$2 == "key" && /state=pressed/ { t = $4; sub("time_ms=", "", t); if (t + 0 > a + 0 && t + 0 < c + 0) n++ } END { print n + 0 }' "$EV/clog-keys.log")
held=$(python3 -I - "$EV/clog-keys.log" <<'PY'
import sys
held = set()
for line in open(sys.argv[1]):
    p = line.split()
    if len(p) < 2:
        continue
    kv = dict(x.split("=", 1) for x in p[2:] if "=" in x)
    if p[1] == "key":
        (held.add if kv.get("state") == "pressed" else held.discard)(kv.get("evdev"))
    elif p[1] == "kbd_leave":
        held.clear()
    elif p[1] == "kbd_enter":
        held = set(k for k in kv.get("keys", "[]").strip("[]").split(",") if k)
print(" ".join(sorted(held)) or "none")
PY
)
acc_check client-keys "$([[ $presses == 0 && $held == none ]]; echo $?)" \
  "t6-keys got $presses key presses while open; keys held at the end: $held"
# Lone Alt (O22): an Alt+Up open and an Alt+Up close.
t0=$(acc_now)
open_kb
sleep 0.3
kb alt+up > /dev/null 2>&1
acc_waitstate CLOSED 3 > /dev/null
sleep 0.3
t1=$(acc_now)
toggles=$(since "$EV/clog-keys.log" "$t0" "$t1" | grep -c ' menu_toggle ')
leaves=$(since "$EV/clog-keys.log" "$t0" "$t1" | grep -c ' kbd_leave ')
acc_check lone-alt "$([[ $toggles == 0 || $leaves -ge 1 ]]; echo $?)" \
  "the lone-Alt client toggled its menu ${toggles}x over an Alt+Up open and close; keyboard leaves: $leaves (the O22 fallback)"
# Right then Return commits the next tile (14 -> 15 on NESTED-1).
open_kb
kb Right 120 Return > /dev/null 2>&1
acc_waitstate CLOSED 3 > /dev/null
sleep 0.4
a=$(acc_active_ws NESTED-1)
acc_check keys-commit "$([[ $a == 15 ]]; echo $?)" "Right, Return from 14: NESTED-1 shows $a (want 15)"
# Ctrl+Alt+code:11 while open: the bind fires and NESTED-3 really switches to 32.
restore
: > "$STATE/standins.log"
open_kb
kb ctrl+alt+code:11 > /dev/null 2>&1
sleep 0.5
s=$(acc_state) a=$(acc_active_ws NESTED-3)
close_any
acc_check standin-switch "$([[ $s == OPEN && $a == 32 ]] && grep -qx ctrl-alt-code11 <<< "$(standins)"; echo $?)" \
  "Ctrl+Alt+code:11 while open: bind fired: $(grep -cx ctrl-alt-code11 <<< "$(standins)")x, NESTED-3 shows $a (want 32), state $s (want OPEN)"
restore

# ---- pointer: a click on every tile, layers 2 and 3, empty space ---------------------------
hc omaspaces open > /dev/null
acc_waitstate OPEN 3 > /dev/null
acc_dump > "$EV/dump-open.txt"
close_any
restore
declare -A TILES
while read -r mon ws; do TILES[$mon]+="$ws "; done < <(python3 -I - "$EV/dump-open.txt" <<'PY'
import re, sys
cur = None
for line in open(sys.argv[1]):
    m = re.match(r"monitor id=\d+ name=(\S+)", line)
    if m:
        cur = m.group(1)
    m = re.match(r"\s+tile index=\d+ ws=(-?\d+) ", line)
    if m and cur:
        print(cur, m.group(1))
PY
)
printf 'monitor\tws\ttile\thover_sel\tstate_after\tactive_after\n' > "$EV/clicks.tsv"
for mon in NESTED-1 NESTED-2 NESTED-3; do
  read -ra list <<< "${TILES[$mon]:-}"
  (( ${#list[@]} )) || { acc_fail "tile-click-$mon" "no tiles of $mon in the dump"; continue; }
  pick=("${list[@]}")
  # --quick: the first tile, the fifth (the right-hand column) and the last
  if [[ $MODE == quick ]]; then
    pick=("${list[0]}")
    (( ${#list[@]} > 4 )) && pick+=("${list[4]}")
    (( ${#list[@]} > 5 )) && pick+=("${list[-1]}")
  fi
  ok=0 bad=()
  for ws in "${pick[@]}"; do
    hc omaspaces open > /dev/null
    acc_waitstate OPEN 3 > /dev/null
    sleep 0.2
    read -r cx cy <<< "$(acc_tile_center "$mon" "$ws")"
    t0=$(acc_now)
    move $((cx + 6)) $((cy + 4)) > /dev/null 2>&1
    sleep 0.05
    move "$cx" "$cy" > /dev/null 2>&1
    sleep 0.15
    read -r sm sw ss <<< "$(last_select "$t0")"
    click "$cx" "$cy" > /dev/null 2>&1
    s=$(acc_waitstate CLOSED 2)
    sleep 0.3
    a=$(acc_active_ws "$mon")
    tile=$(acc_tile "$mon" "$ws" 2>/dev/null)
    printf '%s\t%s\t%s,%s\t%s\t%s\t%s\n' "$mon" "$ws" "$cx" "$cy" "${sm:-}:${sw:-}:${ss:-}" "$s" "$a" >> "$EV/clicks.tsv"
    if [[ $s == CLOSED && $a == "$ws" ]]; then ok=$((ok + 1)); else bad+=("$ws@$cx,$cy(hover:${sw:-none},state:$s,active:$a)"); fi
    close_any
    restore
  done
  acc_check "tile-click-$mon" "$([[ ${#bad[@]} == 0 ]]; echo $?)" "$ok/${#pick[@]} clicked tiles committed (failed: ${bad[*]:-none})"
done
# Layers 2 and 3 and empty space on NESTED-2: bar (top), dock (top), a notification card
# (overlay), below the grid.
hc omaspaces open > /dev/null
acc_waitstate OPEN 3 > /dev/null
sleep 0.2
x0=${MX[NESTED-2]} bad=()
for spot in bar:1280,17 dock:1280,1392 notification:2240,104 empty:1280,1100; do
  name=${spot%%:*} xy=${spot#*:}
  click $((x0 + ${xy%,*})) "${xy#*,}" > /dev/null 2>&1
  sleep 0.35
  s=$(acc_state) a=$(acc_active_ws NESTED-2)
  [[ $s == OPEN && $a == 24 ]] || bad+=("$name(state:$s,active:$a)")
done
close_any
restore
acc_check no-commit "$([[ ${#bad[@]} == 0 ]]; echo $?)" "clicks over the bar, the dock, a notification card and empty space of NESTED-2 left the overview open on 24 (failed: ${bad[*]:-none})"

# ---- titlebars.so: the close button under tile 22 ----------------------------------------
read -r bx by < <(hc -j clients | python3 -c 'import json,sys
for c in json.load(sys.stdin):
    if c["class"] == "t6-float": print(c["at"][0] + c["size"][0] - 21, c["at"][1] - 16); break')
: > "$STATE/standins.log"
move $((bx + 5)) "$by" > /dev/null 2>&1; sleep 0.1
move "$bx" "$by" > /dev/null 2>&1; sleep 0.2
click "$bx" "$by" > /dev/null 2>&1
sleep 0.5
control=$(grep -cx titlebar-close <<< "$(standins)")
if (( control == 0 )); then
  acc_fail titlebar "control: a click on the close button at $bx,$by with the overview closed did not fire it; the button is not where the test expects"
else
  : > "$STATE/standins.log"
  hc omaspaces open > /dev/null
  acc_waitstate OPEN 3 > /dev/null
  sleep 0.2
  tile=$(acc_tile NESTED-2 22)
  read -r tx ty tw th <<< "$tile"
  inside=$(( bx >= tx && bx < tx + tw && by >= ty && by < ty + th ))
  move $((bx + 6)) "$by" > /dev/null 2>&1; sleep 0.05
  move "$bx" "$by" > /dev/null 2>&1; sleep 0.15
  click "$bx" "$by" > /dev/null 2>&1
  s=$(acc_waitstate CLOSED 2)
  sleep 0.5
  a=$(acc_active_ws NESTED-2)
  fired=$(grep -cx titlebar-close <<< "$(standins)")
  alive=$(acc_wait_class t6-float 1)
  close_any
  acc_check titlebar "$([[ $inside == 1 && $s == CLOSED && $a == 22 && $fired == 0 && -n $alive ]]; echo $?)" \
    "close button at $bx,$by (inside tile 22 $tile: $inside); the click on the tile: state $s, NESTED-2 shows $a (want 22), button fired ${fired}x (want 0), window $([[ -n $alive ]] && echo stays || echo GONE); control click while closed fired it ${control}x"
  restore
fi

# ---- the pointer-locked client --------------------------------------------------------------
# Hyprland drops a pointer lock when a virtual pointer device goes away (each input.sh move is
# its own short-lived device), so one vptr device does the whole phase: into the window (the
# lock activates on enter), a pause in which the overview opens by keyboard, then the hover.
lockstate() { grep -oE ' ptr_(un)?locked$' "$EV/clog-lock.log" | tail -n1 | tr -d ' '; }
hc dispatch 'hl.dsp.focus({ workspace = 15 })' > /dev/null
sleep 0.6
read -r lx ly <<< "$(center_of t6-lock)"
read -r cx cy <<< "$(python3 -I - "$EV/dump-open.txt" <<'PY'
import re, sys
cur, pos = None, (0, 0)
for line in open(sys.argv[1]):
    m = re.match(r"monitor id=\d+ name=(\S+) pos=(-?\d+),(-?\d+)", line)
    if m:
        cur, pos = m.group(1), (int(m.group(2)), int(m.group(3)))
    m = re.match(r"\s+tile index=\d+ ws=12 .* mosaic=([-\d.]+),([-\d.]+),([-\d.]+),([-\d.]+)", line)
    if m and cur == "NESTED-1":
        x, y, w, h = (float(v) for v in m.groups())
        print(round(x + pos[0] + w / 2), round(y + pos[1] + h / 2)); break
PY
)"
read -r LW LH <<< "$(hc -j monitors | python3 -c 'import json,sys
m = [x for x in json.load(sys.stdin) if not x.get("disabled")]
print(max(x["x"] + round(x["width"] / x["scale"]) for x in m), max(x["y"] + round(x["height"] / x["scale"]) for x in m))')"
ptr abs "$lx" "$ly" "$LW" "$LH" sleep 2200 abs $((cx + 6)) $((cy + 4)) "$LW" "$LH" sleep 60 abs "$cx" "$cy" "$LW" "$LH" sleep 1600 > /dev/null 2>&1 &
vp=$!
sleep 1.0
locked=$(lockstate)
t0=$(acc_now)
open_kb
sleep 0.4
unl=$(since "$EV/clog-lock.log" "$t0" | grep -c ' ptr_unlocked$')
sleep 1.2
read -r sm sw ss <<< "$(last_select "$t0")"
kb Escape > /dev/null 2>&1
acc_waitstate CLOSED 3 > /dev/null
t1=$(acc_now)
wait "$vp"
rel=$(since "$EV/clog-lock.log" "$t0" "$t1" | grep -c ' rel_motion ')
if [[ $locked != ptr_locked ]]; then
  acc_fail lock "control: the client did not hold a pointer lock before the open (last lock event: ${locked:-none})"
else
  acc_check lock "$([[ $unl -ge 1 && $rel == 0 && $sm == "$M1" && $sw == 12 ]]; echo $?)" \
    "locked before the open; unlocked at open (before any motion): $unl; relative motion while open: $rel; hover over tile 12 selected mon=$sm ws=$sw (want $M1 12)"
fi
restore

# ---- grabbing popup, pointer leave, drag and drop (t6-ptr on 31) ----------------------------
hc dispatch 'hl.dsp.focus({ workspace = 31 })' > /dev/null
sleep 0.6
read -r px py <<< "$(center_of t6-ptr)"
move "$px" "$py" > /dev/null 2>&1; sleep 0.1
move $((px + 3)) "$py" > /dev/null 2>&1; sleep 0.3
# pointer leave at open
t0=$(acc_now)
open_kb
sleep 0.3
kb Escape > /dev/null 2>&1
acc_waitstate CLOSED 3 > /dev/null
sleep 0.3
t1=$(acc_now)
lv=$(since "$EV/clog-ptr.log" "$t0" "$t1" | grep -c ' ptr_leave ')
acc_check leave "$([[ $lv -ge 1 ]]; echo $?)" "the client under the pointer got $lv pointer leaves over an open and close (§9.2: a leave at open)"
# A button pressed before the open and held across it is the client's (input.hpp): its release
# reaches that client, after a close as well as while open, and the leave of the open follows
# that release; Hyprland logs no "release on a non-pressed button" (the T7 fuzz found one). One
# vptr per hold (a pointer device gone releases its buttons); the middle button, as the left one
# starts a drag on t6-ptr (--dnd) and the right one a popup.
mark=$(acc_logmark)
t0=$(acc_now)
ptr down 274 sleep 2500 up 274 > /dev/null 2>&1 &
vp=$!
sleep 0.3
open_kb || true
sleep 0.3
kb Escape > /dev/null 2>&1
acc_waitstate CLOSED 3 > /dev/null
tc=$(acc_now)
wait "$vp" || true
sleep 0.3
t1=$(acc_now)
ptr down 274 sleep 1200 up 274 > /dev/null 2>&1 &
vp=$!
sleep 0.3
open_kb || true
wait "$vp" || true
sleep 0.3
s_open=$(acc_state)
kb Escape > /dev/null 2>&1
acc_waitstate CLOSED 3 > /dev/null
sleep 0.3
t2=$(acc_now)
read -r ha hb < <(python3 -I - "$EV/clog-ptr.log" "$t0" "$tc" "$t1" "$t2" <<'PY'
import sys
log, t0, tc, t1, t2 = sys.argv[1], *map(int, sys.argv[2:])
ev = [(int(p[0]), p[1], " ".join(p[2:])) for p in (l.split() for l in open(log)) if len(p) > 1 and p[0].isdigit()]
def mid(e): return e[1] == "button" and "button=274" in e[2]
def seq(a, b):
    out = []
    for t, k, rest in ev:
        if a <= t <= b and (k in ("ptr_leave", "ptr_enter") or mid((t, k, rest))):
            out.append(("press" if "state=pressed" in rest else "release") if k == "button" else k.replace("ptr_", ""))
    return out
# after a close: press, then the release (after CLOSED), no leave between them
a = seq(t0, t1)
rel = [t for t, k, rest in ev if t0 <= t <= t1 and mid((t, k, rest)) and "state=released" in rest]
ok_a = a[:2] == ["press", "release"] and a.count("press") == 1 and a.count("release") == 1 and rel and rel[0] > tc
# while open: press, release, then the leave
b = seq(t1, t2)
ok_b = b[:3] == ["press", "release", "leave"] and b.count("press") == 1 and b.count("release") == 1
print(("ok" if ok_a else "bad") + ":" + ",".join(a or ["none"]), ("ok" if ok_b else "bad") + ":" + ",".join(b or ["none"]))
PY
)
nb=$(tail -n +$((mark + 1)) "$LOGS/hyprland.stdout.log" 2> /dev/null | grep -ac 'release on a non-pressed button')
acc_check held-button "$([[ $ha == ok:* && $hb == ok:* && $s_open == OPEN && $nb == 0 ]]; echo $?)" \
  "middle button held from before the open, released after the close: ${ha#*:} (want press, release after CLOSED, no leave between); released while open: ${hb#*:} (want press, release, leave; state then $s_open); Hyprland's 'release on a non-pressed button': $nb"
# grabbing popup
ptr click right > /dev/null 2>&1
sleep 0.4
opened=$(since "$EV/clog-ptr.log" "$t1" | grep -c ' popup_configure ')
t0=$(acc_now)
open_kb
sleep 0.4
done_n=$(since "$EV/clog-ptr.log" "$t0" | grep -c ' popup_done')
kb Escape > /dev/null 2>&1
acc_waitstate CLOSED 3 > /dev/null
sleep 0.3
acc_check popup "$([[ $opened -ge 1 && $done_n -ge 1 ]]; echo $?)" "grabbing popup shown: $opened; dismissed after the open: $done_n"
# drag and drop in progress at open
restore
hc dispatch 'hl.dsp.focus({ workspace = 31 })' > /dev/null
sleep 0.6
move "$px" "$py" > /dev/null 2>&1; sleep 0.1
move $((px + 3)) "$py" > /dev/null 2>&1; sleep 0.3
t0=$(acc_now)
ptr down 272 sleep 60 rel 20 0 sleep 60 rel 20 0 > /dev/null 2>&1
sleep 0.2
started=$(since "$EV/clog-ptr.log" "$t0" | grep -c ' dnd_start')
kb alt+up > /dev/null 2>&1
sleep 0.5
s_dnd=$(acc_state)
ptr rel 20 0 sleep 60 up 272 > /dev/null 2>&1
sleep 0.4
close_any
sleep 0.3
ended=$(since "$EV/clog-ptr.log" "$t0" | grep -cE ' (dnd_cancelled|dnd_finished|dnd_drop_performed)')
t2=$(acc_now)
move "$px" $((py + 40)) > /dev/null 2>&1; sleep 0.1
click "$px" $((py + 40)) > /dev/null 2>&1
sleep 0.4
later=$(since "$EV/clog-ptr.log" "$t2" | grep -c ' button ')
s_end=$(acc_state)
alive=1; pid_is "$(read_state hypr.pid)" "$HYPR_CONF" || alive=0
acc_check dnd "$([[ $started -ge 1 && $ended -ge 1 && $s_end == CLOSED && $later -ge 1 && $alive == 1 ]]; echo $?)" \
  "drag started: $started; state after Alt+Up during the drag: $s_dnd; drag ended: $ended; final state $s_end; buttons of a later click: $later; Hyprland alive: $alive"
restore

# ---- follow_mouse 0, 1 and 2: keyboard focus after an open and close -------------------------
hc eval 'hl.config({ cursor = { no_warps = true } })' > /dev/null
read -r fx fy <<< "$(center_of t6-fm)"
waddr=$(hc -j clients | python3 -c 'import json,sys
for c in json.load(sys.stdin):
    if c["class"] == "live-web-36": print(c["address"]); break')
for fm in 0 1 2; do
  hc eval "hl.config({ input = { follow_mouse = $fm } })" > /dev/null
  hc dispatch 'hl.dsp.focus({ workspace = 36 })' > /dev/null
  sleep 0.6
  move "$fx" "$fy" > /dev/null 2>&1; sleep 0.1
  move $((fx + 3)) "$fy" > /dev/null 2>&1; sleep 0.3
  hc dispatch "hl.dsp.focus({ window = \"address:$waddr\" })" > /dev/null
  sleep 0.4
  before=$(acc_activewin)
  open_kb
  sleep 0.3
  kb Escape > /dev/null 2>&1
  acc_waitstate CLOSED 3 > /dev/null
  sleep 0.5
  after=$(acc_activewin)
  acc_check "follow-mouse-$fm" "$([[ $before == live-web-36 && $after == live-web-36 ]]; echo $?)" \
    "follow_mouse $fm, pointer resting over t6-fm, keyboard focus on live-web-36 (it stayed there 0.4 s before the open): after the open and Escape close: $after"
done
hc eval 'hl.config({ input = { follow_mouse = 1 }, cursor = { no_warps = false } })' > /dev/null
restore

# ---- screenshot while open (O9) -------------------------------------------------------------
acc_shot NESTED-3 "$EV/shot-closed.ppm"
hc omaspaces open > /dev/null
acc_waitstate OPEN 3 > /dev/null
sleep 0.5
acc_shot NESTED-3 "$EV/shot-open.ppm"
close_any
d=$(acc_pixdiff "$EV/shot-closed.ppm" "$EV/shot-open.ppm")
mean=$(acc_field mean "$d")
acc_check screenshot "$(python3 -c "import sys; sys.exit(0 if float('${mean:-0}') >= 5 else 1)"; echo $?)" \
  "a screenshot while open differs from the closed desktop by a mean of $mean levels (want >= 5: the overview is in it): $d"

# ---- Socket2 (O8) ---------------------------------------------------------------------------
client_stop s2
python3 -I - "$EV/s2.log" "$TL" > "$EV/s2-check.txt" <<'PY'
import sys
ev = [l.split(None, 2)[2].strip() for l in open(sys.argv[1]) if " s2 " in l]
opens = sum(1 for l in open(sys.argv[2]) if " state " in l and "to=OPENING" in l and "from=CLOSED" in l)
seq = [e for e in ev if e.startswith(("omaspaces>>", "openlayer>>bfcavaco-omaspaces", "closelayer>>bfcavaco-omaspaces"))]
o = sum(1 for e in seq if e == "omaspaces>>opened")
c = sum(1 for e in seq if e == "omaspaces>>closed")
ol = sum(1 for e in seq if e == "openlayer>>bfcavaco-omaspaces")
cl = sum(1 for e in seq if e == "closelayer>>bfcavaco-omaspaces")
order = all(a != b for a, b in zip([e for e in seq if e.startswith("omaspaces>>")], [e for e in seq if e.startswith("omaspaces>>")][1:]))
print(opens, o, c, ol, cl, int(order), " ".join(seq[:4]))
PY
read -r nopen o c ol cl order first < "$EV/s2-check.txt"
acc_check socket2 "$([[ $o == "$nopen" && $c == "$nopen" && $ol == "$nopen" && $cl == "$nopen" && $order == 1 && $nopen -ge 1 ]]; echo $?)" \
  "$nopen opens; Socket2 saw omaspaces>>opened ${o}x, omaspaces>>closed ${c}x, openlayer ${ol}x, closelayer ${cl}x, alternating: $order; first: $first"

acc_health health
acc_done
