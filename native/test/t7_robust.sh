#!/usr/bin/env bash
# T7 robustness (design §11.2; §10).
#
# Scene live-light plus a conflog (t7-clog) on 35 and, per case, short-lived foot windows that run
# cat. The animations are slowed (open_ms = close_ms = 1500) so that OPENING and CLOSING last long
# enough to act in. In each state (CLOSED, OPENING, OPEN, CLOSING), one case per event:
#   layer      a test layer "bfcavaco-omaspaces" maps (the QML overlay's namespace): the overview
#              is cancelled (CLOSED), an open while it is mapped is declined (qml_overlay), and an
#              open works again once it is gone
#   winclose   a window of tile 11 closes (a second window on the active workspace 11)
#   wsdestroy  the only window of workspace 16 closes, so 16 is destroyed
#   winopen    a foot (t7-opena) on 35 and a conflog (t7-openh) on 33 open under a probe rule,
#              t7-fsprobe (match fullscreen = false, added at runtime): Hyprland reads a new
#              window's rules early, at its first commit, before it has a workspace, and a
#              fullscreen matcher then logs "window ... doesn't have FS handler assinged" (an ERR
#              of Hyprland's own, harmless; fserr.md). The probe reaches that matcher for every
#              window, so exactly 2 such lines are wanted (one per window: the overview's state
#              changes nothing) and no other error; the rule is disabled before the windows close
#              (in CLOSED; the FS-handler lines of their fade-out are reported, not judged: a
#              known intermittent line with every build) and focus goes back to t7-clog
#   reload     a config reload
#   lock       lockclient locks for 3 s and "a", "b", "c" are typed: the keys reach the lock
#              surface, the state is CLOSED while locked, no pump, draw or post while locked, and
#              an open works after the unlock
#   unload     the build is unloaded: a key and pointer motion then reach t7-clog and the hidden
#              conflog on 32 is suspended; the build is loaded again (a copy) for the next cases
#   output     NESTED-1 is removed and created again
# After each case the overview is closed and the state must be restored: Hyprland alive; the dump
# clean (CLOSED, no input held, no seat grab, no key handler of ours, no cursor override, nothing
# pending, not broken); the hidden conflog on 32 suspended again; in the case's Socket2 events,
# every openlayer>>bfcavaco-omaspaces matched by a closelayer and every omaspaces>>opened by a
# closed; and no new error line in the nested log.
# Then options with wrong Lua types or values (each must be refused or fall back with a message in
# the eval reply or the log, keep a valid value, and leave an overview that opens and closes);
# random keys, toggles and clicks (--quick 250 key steps and 50 pointer steps, --full 1000 and
# 200; seeded, so a failure can be replayed from fuzz-keys.txt and fuzz-ptr.txt); and last the
# exit of the nested Hyprland while OPEN (a new clean-exit line, no crash report).
#   usage: t7_robust.sh PLUGIN.so [--quick|--full]
set -uo pipefail
source "$(dirname "$(readlink -f "$0")")/lib/acc.sh"
acc_init T7 "$@"
FUZZK=250 FUZZP=50; [[ $MODE == full ]] && FUZZK=1000 FUZZP=200

extra=$(acc_extra t7 <<'LUA'
-- T7's windows: the conflog on 35, and the windows the cases close.
hl.window_rule({ name = "t7-clog", match = { class = "^t7-clog$" }, workspace = "35" })
hl.window_rule({ name = "t7-ws16", match = { class = "^t7-ws16$" }, workspace = "16 silent" })
hl.window_rule({ name = "t7-win11", match = { class = "^t7-win11$" }, workspace = "11 silent" })
hl.window_rule({ name = "t7-opena", match = { class = "^t7-opena$" }, workspace = "35" })
hl.window_rule({ name = "t7-openh", match = { class = "^t7-openh$" }, workspace = "33 silent" })
LUA
)
acc_scene live-light "$extra"
client keeper-ptr "$T/vptr" sleep 600000
client s2 "$T/s2log" --filter openlayer,closelayer,omaspaces --log "$EV/s2.log"
client t7clog "$T/conflog" --app-id t7-clog --motion --log "$EV/clog.log" --no-frame-log
[[ -n $(acc_wait_class t7-clog 10) ]] || acc_error "t7-clog did not map"
acc_load
QUIET=(sh -c 'printf "%s\n" "$0"; exec cat > /dev/null')
CE="$XDGR/state/omaspaces/clean-exit"
copies=0

slow() { acc_opt open_ms 1500; acc_opt close_ms 1500; }
finish() {  # closes the overview if it is not CLOSED
  local s; s=$(acc_state)
  [[ $s == CLOSED || $s == "?" ]] && return 0
  hc omaspaces close > /dev/null 2>&1
  acc_waitstate CLOSED 4 > /dev/null
}
goto() {  # STATE: from CLOSED to that state
  finish
  case $1 in
    OPENING) hc omaspaces open > /dev/null; sleep 0.3 ;;
    OPEN) hc omaspaces open > /dev/null; acc_waitstate OPEN 4 > /dev/null ;;
    CLOSING) hc omaspaces open > /dev/null; acc_waitstate OPEN 4 > /dev/null; hc omaspaces close > /dev/null; sleep 0.3 ;;
  esac
  local s; s=$(acc_state)
  [[ $s == "$1" ]] || acc_log "wanted state $1 for the case, got $s"
}
base() {  # the scene's active workspaces (11, 24, 35), focus on NESTED-3
  local w
  for w in 11 24 35; do hc dispatch "hl.dsp.focus({ workspace = $w })" > /dev/null; done
  sleep 0.4
}
suspended32() { awk '$2 == "configure" { s = $0 } END { if (match(s, /suspended=[01]/)) print substr(s, RSTART + 10, 1); else print "?" }' "$LOGS/conflog-32.log"; }
s2balance() {  # T0 -> "openlayer closelayer opened closed" of bfcavaco-omaspaces / omaspaces since T0
  awk -v a="$1" '$1 + 0 >= a + 0 && $2 == "s2" {
      if ($3 == "openlayer>>bfcavaco-omaspaces") o++; else if ($3 == "closelayer>>bfcavaco-omaspaces") c++
      else if ($3 == "omaspaces>>opened") op++; else if ($3 == "omaspaces>>closed") cl++ }
    END { print o + 0, c + 0, op + 0, cl + 0 }' "$EV/s2.log"
}
reload_plugin() {  # loads a copy of the build (a new path: no stale dlopen handle)
  copies=$((copies + 1))
  mkdir -p "$H/plugin-copies"
  local so
  so="$H/plugin-copies/$(basename "$SO" .so)-$copies.so"
  cp "$SO" "$so"
  "$HS/load-plugin.sh" --opt debug_timing=1 "$so" > "$EV/reload-$copies.log" 2>&1
}
restored() {  # NAME LOGMARK T0 EXTRA_OK EXTRA_DETAIL
  local name=$1 mark=$2 t0=$3 xok=$4 xd=$5 alive=1 clean sus errs nerr o c op cl
  sleep 0.6
  pid_is "$(read_state hypr.pid)" "$HYPR_CONF" || alive=0
  clean=$(acc_clean)
  sus=$(suspended32)
  read -r o c op cl <<< "$(s2balance "$t0")"
  errs=$(acc_logerrs "$mark"); nerr=${errs%%$'\t'*}
  acc_check "$name" "$([[ $alive == 1 && $clean == clean && $sus == 1 && $o == "$c" && $op == "$cl" && $nerr == 0 && $xok == 0 ]]; echo $?)" \
    "$xd; after: alive=$alive dump: $clean; conflog on 32 suspended=$sus; Socket2 openlayer/closelayer $o/$c opened/closed $op/$cl; new log errors: $nerr ${errs#*$'\t'}"
}
wait_gone() {  # CLASS: until no window of that class is mapped (4 s)
  for _ in $(seq 40); do
    hc -j clients | grep -q "\"class\": \"$1\"" || return 0
    sleep 0.1
  done
  return 1
}
wait_exit() {  # NAME [tenths]: until a run-client.sh client has exited
  local pid cmd
  pid=$(client_pid "$1") || return 0
  cmd=$(cat "$STATE/clients/$1.cmd" 2>/dev/null) || return 0
  for _ in $(seq "${2:-40}"); do pid_is "$pid" "$cmd" || return 0; sleep 0.1; done
  return 1
}

base
slow
for S in CLOSED OPENING OPEN CLOSING; do
  # layer: the QML overlay's namespace maps
  base; mark=$(acc_logmark); t0=$(acc_now)
  goto "$S"
  client "qml$S" "$T/layerclient" --namespace bfcavaco-omaspaces --layer overlay --box 0,0,200,100 --output NESTED-2 --seconds 2 --log "$EV/qml-$S.log"
  sleep 0.5
  s1=$(acc_state)
  t1=$(acc_now)
  rep=$(hc omaspaces open 2>&1); sleep 0.2
  s2=$(acc_state)
  wait_exit "qml$S" 40 || acc_log "the test layer of $S did not exit"
  sleep 0.3
  hc omaspaces open > /dev/null; s3=$(acc_waitstate OPEN 4)
  finish
  # The timing log is flushed 250 ms after a write: read the declined open's line only now.
  dec=$(acc_tl_since "$t1" | awk '$2 == "toggle"' | head -n1 | grep -oE 'declined=[^ ]+')
  restored "$S-layer" "$mark" "$t0" "$([[ $s1 == CLOSED && $s2 == CLOSED && $rep == *'"handled":false'* && $dec == declined=qml_overlay && $s3 == OPEN ]]; echo $?)" \
    "the layer mapped in $S: state $s1 (want CLOSED); an open while it is mapped: $s2, reply $(tr -d '\n' <<< "$rep"), ${dec:-no toggle line} (want declined=qml_overlay); an open once it is gone: $s3"

  # winclose: a second window on 11 (the active workspace) closes
  base; client "win$S" foot --app-id=t7-win11 "${QUIET[@]}" t7-win11
  [[ -n $(acc_wait_class t7-win11 10) ]] || acc_error "t7-win11 did not map"
  sleep 0.4; mark=$(acc_logmark); t0=$(acc_now)
  goto "$S"; client_stop "win$S"; wait_gone t7-win11; sleep 0.4; s1=$(acc_state)
  finish
  restored "$S-winclose" "$mark" "$t0" 0 "a window of tile 11 closed in $S (state then $s1)"

  # wsdestroy: the only window of 16 closes
  base; client "ws$S" foot --app-id=t7-ws16 "${QUIET[@]}" t7-ws16
  [[ -n $(acc_wait_class t7-ws16 10) ]] || acc_error "t7-ws16 did not map"
  sleep 0.4; mark=$(acc_logmark); t0=$(acc_now)
  goto "$S"; client_stop "ws$S"; wait_gone t7-ws16; sleep 0.4; s1=$(acc_state)
  gone=$(hc -j workspaces | python3 -c 'import json,sys; print(int(not any(w.get("id") == 16 for w in json.load(sys.stdin))))')
  finish
  restored "$S-wsdestroy" "$mark" "$t0" "$([[ $gone == 1 ]]; echo $?)" "workspace 16 destroyed in $S: $gone (state then $s1)"

  # winopen: two new windows under the probe rule (exactly one FS-handler line each)
  base; mark=$(acc_logmark); t0=$(acc_now)
  hc eval 'hl.window_rule({ name = "t7-fsprobe", match = { fullscreen = false }, suppress_event = "maximize" })' > /dev/null
  goto "$S"
  client "opena$S" foot --app-id=t7-opena "${QUIET[@]}" t7-opena
  client "openh$S" "$T/conflog" --app-id t7-openh --log "$EV/openh-$S.log" --no-frame-log
  wa=$(acc_wait_class t7-opena 10); wh=$(acc_wait_class t7-openh 10)
  sleep 0.4; s1=$(acc_state)
  fs=$(tail -n +$((mark + 1)) "$LOGS/hyprland.stdout.log" 2>/dev/null | grep -ac "have FS handler")
  errs=$(acc_logerrs "$mark"); nerr=${errs%%$'\t'*}
  hc eval 'hl.window_rule({ name = "t7-fsprobe", match = { fullscreen = false }, suppress_event = "maximize", enabled = false })' > /dev/null
  finish
  # The closes come after finish, in CLOSED: a closing window there can log the same FS-handler
  # line from its fade-out (with 57f6883e9865 too, intermittently; fserr.md review, a separate
  # follow-up). Counted and reported here, not judged: the clean-state check starts after them.
  mark2=$(acc_logmark)
  client_stop "opena$S"; client_stop "openh$S"; wait_gone t7-opena; wait_gone t7-openh
  sleep 0.8
  fsc=$(tail -n +$((mark2 + 1)) "$LOGS/hyprland.stdout.log" 2>/dev/null | grep -ac "have FS handler")
  mark2=$(acc_logmark)
  caddr=$(acc_wait_class t7-clog 2)
  hc dispatch "hl.dsp.focus({ window = \"address:$caddr\" })" > /dev/null
  sleep 0.3; aw=$(acc_activewin)
  restored "$S-winopen" "$mark2" "$t0" "$([[ -n $wa && -n $wh && $fs == 2 && $nerr == 2 && $aw == t7-clog ]]; echo $?)" \
    "a foot on 35 and a conflog on 33 opened in $S (state then $s1) under t7-fsprobe: $fs FS-handler line(s) (want 2, one per window), $nerr new error line(s) in all (want 2: ${errs#*$'\t'}); focus then on $aw (want t7-clog); closing them then: $fsc FS-handler line(s) (not judged)"

  # reload
  base; mark=$(acc_logmark); t0=$(acc_now)
  goto "$S"; hc reload > /dev/null; sleep 0.5; s1=$(acc_state)
  sleep 1.6; finish; slow
  restored "$S-reload" "$mark" "$t0" 0 "config reload in $S (state then $s1)"

  # lock: lock, type, unlock
  base; mark=$(acc_logmark); t0=$(acc_now); L="$EV/lock-$S.log"
  goto "$S"
  client "lock$S" "$T/lockclient" --log "$L" --seconds 3
  for _ in $(seq 60); do grep -qE '^[0-9]+ locked' "$L" 2>/dev/null && break; sleep 0.05; done
  s1=$(acc_state)
  kb a 40 b 40 c > /dev/null 2>&1
  wait_exit "lock$S" 60 || acc_log "lockclient of $S did not exit"
  keys=$(grep -cE '^[0-9]+ key .*state=pressed' "$L" 2>/dev/null)
  quiet=$(python3 -I - "$L" "$TL" <<'PY'
import sys
s = e = None
for l in open(sys.argv[1]):
    p = l.split()
    if len(p) > 1 and p[1] == "locked" and s is None:
        s = int(p[0])
    if len(p) > 1 and p[1] in ("unlock_requested", "unlocked") and e is None:
        e = int(p[0])
if s is None or e is None:
    print("never-locked")
    sys.exit()
n = 0
for l in open(sys.argv[2]):
    p = l.split()
    if len(p) > 1 and s < int(p[0]) < e and p[1] in ("pump", "draw", "post"):
        n += 1
print(n)
PY
)
  sleep 0.3
  hc omaspaces open > /dev/null; s3=$(acc_waitstate OPEN 4); finish
  restored "$S-lock" "$mark" "$t0" "$([[ $s1 == CLOSED && $keys == 3 && $quiet == 0 && $s3 == OPEN ]]; echo $?)" \
    "locked in $S: state while locked $s1 (want CLOSED); key presses on the lock surface $keys (want 3); pump/draw/post while locked: $quiet; an open after the unlock: $s3"

  # unload: input reaches the client afterwards; then the build is loaded again
  base; mark=$(acc_logmark); t0=$(acc_now)
  goto "$S"
  "$HS/unload-plugin.sh" > "$EV/unload-$S.log" 2>&1; ul=$?
  sleep 0.5
  caddr=$(acc_wait_class t7-clog 2)
  hc dispatch "hl.dsp.focus({ window = \"address:$caddr\" })" > /dev/null
  sleep 0.3
  t1=$(acc_now)
  kb a > /dev/null 2>&1
  read -r cx cy <<< "$(hc -j clients | python3 -c 'import json,sys
for c in json.load(sys.stdin):
    if c["class"] == "t7-clog": print(c["at"][0] + c["size"][0] // 2, c["at"][1] + c["size"][1] // 2); break')"
  move "$cx" "$cy" > /dev/null 2>&1; sleep 0.1; move $((cx + 20)) $((cy + 10)) > /dev/null 2>&1
  sleep 0.4
  ka=$(awk -v a="$t1" '$1 + 0 >= a + 0 && $2 == "key" && /state=pressed/' "$EV/clog.log" | wc -l)
  mo=$(awk -v a="$t1" '$1 + 0 >= a + 0 && ($2 == "motion" || $2 == "ptr_enter")' "$EV/clog.log" | wc -l)
  sus=$(suspended32)
  reload_plugin || acc_error "the build did not load again after the unload in $S (see $EV/reload-$copies.log)"
  slow
  restored "$S-unload" "$mark" "$t0" "$([[ $ul == 0 && $ka -ge 1 && $mo -ge 1 && $sus == 1 ]]; echo $?)" \
    "unloaded in $S (status $ul): then a key reached t7-clog $ka time(s) and pointer events $mo, the conflog on 32 suspended=$sus; loaded again"

  # output: NESTED-1 removed and created again
  base; mark=$(acc_logmark); t0=$(acc_now)
  goto "$S"
  hc output remove NESTED-1 > /dev/null; sleep 0.5; s1=$(acc_state)
  hc output create headless NESTED-1 > /dev/null; sleep 1.0
  finish
  for w in 11 12 13 14 15 16; do
    if hc -j workspaces | python3 -c 'import json,sys
sys.exit(0 if any(w.get("id") == int(sys.argv[1]) and w.get("monitor") != "NESTED-1" for w in json.load(sys.stdin)) else 1)' "$w"; then
      hc dispatch "hl.dsp.workspace.move({ workspace = \"$w\", monitor = \"NESTED-1\" })" > /dev/null
    fi
  done
  n1=$(hc -j monitors | python3 -c 'import json,sys
print(" ".join("%s@%d,%d" % (m["name"], m["x"], m["y"]) for m in json.load(sys.stdin) if m["name"] == "NESTED-1") or "none")')
  restored "$S-output" "$mark" "$t0" "$([[ $n1 == "NESTED-1@0,0" ]]; echo $?)" "NESTED-1 removed in $S (state then $s1) and created again: $n1"
done

# Options with wrong Lua types or values.
acc_opt open_ms 300; acc_opt close_ms 220
base
printf 'expression\teval_reply\tvalue\tlog_line\topen\tclose\n' > "$EV/types.tsv"
bad=() ntypes=0
# (A boolean is not a wrong type for an integer option: Hyprland's Lua config takes true as 1.)
for expr in 'open_ms = "fast"' 'close_ms = {}' 'open_ms = "300"' 'close_ms = 2.5' 'open_ms = -5' \
            'backdrop_blur = "two"' 'backdrop_blur = 99' 'debug_timing = {}' 'scrim_alpha = "dark"' \
            'open_bezier = "fast"' 'close_bezier = 7' 'damage = "bogus"'; do
  ntypes=$((ntypes + 1))
  opt=${expr%% *}
  case $opt in open_ms|close_ms) lo=0 hi=60000 ;; backdrop_blur) lo=0 hi=2 ;; debug_timing) lo=0 hi=1 ;; *) lo="" hi="" ;; esac
  mark=$(acc_logmark)
  out=$(hc eval "hl.config({ plugin = { omaspaces = { $expr } } })" 2>&1 | tr '\n\t' '  ' | sed 's/ *$//' | cut -c1-160)
  [[ $out == ok ]] && out=""
  val=$(hc -j getoption "plugin:omaspaces:$opt" 2>/dev/null | python3 -c 'import json,sys
try:
    d = json.load(sys.stdin)
    for k in ("int", "float", "str"):
        if k in d: print(d[k]); break
    else: print("?")
except Exception: print("?")')
  kb alt+up > /dev/null 2>&1; s1=$(acc_waitstate OPEN 4)
  kb Escape > /dev/null 2>&1; s2=$(acc_waitstate CLOSED 4)
  finish
  msg=$(tail -n +$((mark + 1)) "$LOGS/hyprland.stdout.log" | sed 's/\x1b\[[0-9;]*m//g' | grep -aE "$opt" | head -n1 | sed -E 's/^.*\]: //' | cut -c1-140)
  printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$expr" "$out" "$val" "$msg" "$s1" "$s2" >> "$EV/types.tsv"
  inrange=0
  if [[ -n $lo ]]; then
    [[ $val =~ ^-?[0-9]+$ ]] && (( val >= lo && val <= hi )) || inrange=1
  fi
  { [[ -n $out || -n $msg ]] && [[ $inrange == 0 && $s1 == OPEN && $s2 == CLOSED ]]; } \
    || bad+=("[$expr: value $val, open $s1, close $s2, message: ${out:-${msg:-none}}]")
done
acc_opt debug_timing 1; acc_opt open_ms 300; acc_opt close_ms 220; acc_opt backdrop_blur 1; acc_opt scrim_alpha 0.72
acc_opt open_bezier '"0.23,1,0.32,1"'; acc_opt close_bezier '"0.23,1,0.32,1"'; acc_opt damage '"full"'
acc_check types "$([[ ${#bad[@]} == 0 ]]; echo $?)" \
  "$ntypes wrong-typed or out-of-range values: each refused or fell back with a message (eval reply or log), kept a valid value, and the overview opened and closed after it; failed: ${bad[*]:-none} (types.tsv)"

# Random keys, toggles and clicks: t7-clog focused; the clicks on NESTED-3's tile rows.
base
caddr=$(acc_wait_class t7-clog 2)
hc dispatch "hl.dsp.focus({ window = \"address:$caddr\" })" > /dev/null
sleep 0.3
read -r lw lh <<< "$(hc -j monitors | python3 -c 'import json,sys
m = json.load(sys.stdin)
print(max(x["x"] + x["width"] for x in m), max(x["y"] + x["height"] for x in m))')"
mark=$(acc_logmark); t0=$(acc_now)
python3 -I - "$FUZZK" "$FUZZP" "$EV" "$lw" "$lh" <<'PY'
import random, sys
nk, np_, out, lw, lh = int(sys.argv[1]), int(sys.argv[2]), sys.argv[3], sys.argv[4], sys.argv[5]
r = random.Random(20261207)
keys = ["alt+up"] * 6 + ["Up", "Down", "Left", "Right"] * 4 + ["Tab", "shift+Tab", "Home", "End", "Return", "space",
        "Escape", "a", "alt+Left", "alt+Right", "KP_Enter", "shift+Left", "BackSpace"]
steps = []
for _ in range(nk):
    steps += [r.choice(keys), str(r.choice([0, 0, 1, 5, 8, 17, 30, 60]))]
open(f"{out}/fuzz-keys.txt", "w").write("\n".join(steps) + "\n")
# A pointer that a real mouse could produce: no press of a held button, no release of a free one
# (vptr would send them, and Hyprland logs an error for each).
p, held = [], False
for _ in range(np_):
    act = r.choice(["move", "up"] if held else ["click", "click", "down", "move"])
    held = (held and act != "up") or act == "down"
    p += ["abs", str(r.randint(5120, 7679)), str(r.randint(440, 1000)), lw, lh]
    p += [] if act == "move" else [act]
    p += ["sleep", str(r.choice([5, 20, 40, 90]))]
if held:
    p += ["up"]
open(f"{out}/fuzz-ptr.txt", "w").write(" ".join(p) + "\n")
PY
# shellcheck disable=SC2046
client fuzzptr "$T/vptr" $(cat "$EV/fuzz-ptr.txt")
kb --log "$EV/fuzz-vkbd.log" -f "$EV/fuzz-keys.txt" > /dev/null 2>&1
wait_exit fuzzptr 200 || acc_log "the fuzz pointer did not finish"
client_stop fuzzptr
sleep 0.5
finish
base
counts=$(acc_tl_since "$t0" | awk '$2 == "toggle" { t++ } $2 == "commit" { c++ } $2 == "keyact" { k++ } $2 == "button" { b++ } $2 == "fault" || $2 == "broken" || $2 == "watchdog" { f++ }
  END { printf "toggles=%d commits=%d keyacts=%d buttons=%d faults=%d", t, c, k, b, f }')
keybal=$(python3 -I - "$EV/clog.log" "$t0" <<'PY'
import sys
held, spurious = {}, 0
t0 = int(sys.argv[2])
for l in open(sys.argv[1]):
    p = l.split()
    if len(p) < 2 or not p[0].isdigit() or int(p[0]) < t0:
        continue
    kv = dict(x.split("=", 1) for x in p[2:] if "=" in x)
    if p[1] == "kbd_enter":
        held = {int(k): 1 for k in kv.get("keys", "[]").strip("[]").split(",") if k}
    elif p[1] == "kbd_leave":
        held = {}
    elif p[1] == "key":
        k = int(kv.get("evdev", "0"))
        if kv.get("state") == "pressed":
            held[k] = 1
        else:
            if not held.get(k):
                spurious += 1
            held.pop(k, None)
print(len(held), spurious)
PY
)
read -r stuck spurious <<< "$keybal"
restored fuzz "$mark" "$t0" "$([[ $counts == *"faults=0" && $stuck == 0 && $spurious == 0 ]]; echo $?)" \
  "$FUZZK random key steps and $FUZZP pointer steps (seeded): $counts; in t7-clog afterwards: keys held $stuck, releases without a press $spurious"

acc_health health

# Last: the exit of the nested Hyprland while OPEN.
base
nce=$(wc -l < "$CE" 2>/dev/null || echo 0)
pid=$(read_state hypr.pid)
hc omaspaces open > /dev/null; s1=$(acc_waitstate OPEN 4)
hc dispatch 'hl.dsp.exit()' > /dev/null 2>&1
for _ in $(seq 80); do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
gone=1; kill -0 "$pid" 2>/dev/null && gone=0
added=$(( $(wc -l < "$CE" 2>/dev/null || echo 0) - nce ))
crash=$(find "$XDGR/cache/hyprland" -name 'hyprlandCrashReport*' 2>/dev/null | wc -l)
acc_check exit-open "$([[ $s1 == OPEN && $gone == 1 && $added -ge 1 && $crash == 0 ]]; echo $?)" \
  "exit while $s1: Hyprland exited $gone; clean-exit lines added $added ($(tail -n1 "$CE" 2>/dev/null | cut -c1-70)); crash reports $crash"
acc_done
