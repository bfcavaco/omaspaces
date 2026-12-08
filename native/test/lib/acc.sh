# Shared code of the acceptance tests t1_latency.sh ... t8_perf.sh (design §11.2). Source it;
# do not run it. Every test runs in its OWN fresh nested harness instance and never touches the
# live session: compositor calls go through the harness's guarded hctl.sh, clients and input tools
# through run-client.sh (whose tools refuse any socket but the nested one).
#
# A test calls, in order:
#   acc_init T5 "$@"            parses SO [--quick|--full], names the instance
#                               <prefix>-t5-<pid> (prefix: ACC_PREFIX, default "tests"), sets the
#                               evidence folder $EV = <instance>/out/accept-t5 and a trap that
#                               always stops the instance
#   acc_scene live|live-light|m1 [EXTRA.lua]   starts the instance with a scene
#   acc_load [--opt name=value]...             loads SO with debug_timing = 1
#   ... checks: acc_pass / acc_fail / acc_rel NAME "detail" (one line each) ...
#   acc_done                    prints the summary, stops the instance, exits 1 on any FAIL
# acc_error "why" ends the test with status 2 (it could not run: no verdict).
#
# Output lines (stdout): "PASS T5.close-plain max=1 ...", "FAIL ...", "RELATIVE ..." (a number the
# headless harness cannot judge, reported only), "INFO ...". checks.tsv in $EV has the same.

shopt -s lastpipe   # "producer | acc_report" keeps the counters (the last stage runs in this shell)
ACC_NATIVE="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
HS="$ACC_NATIVE/test/harness"
ACC_TOOLS_SRC="$ACC_NATIVE/test/tools"
T="$HOME/.cache/omaspaces-native/tools"
REFRESH_MS=16.68
HZ=59.951

ACC_T="" SO="" MODE=quick EV="" INST="" ACC_STARTED=0
ACC_NPASS=0 ACC_NFAIL=0 ACC_NREL=0 ACC_T0=0

acc_now() { python3 -c 'import time; print(time.clock_gettime_ns(time.CLOCK_MONOTONIC))'; }
acc_log() { echo "INFO $ACC_T $*"; [[ -n $EV && -d $EV ]] && printf 'INFO\t%s\t%s\n' "$ACC_T" "$*" >> "$EV/checks.tsv"; return 0; }
acc_line() {  # STATUS NAME DETAIL
  printf '%-8s %s.%s %s\n' "$1" "$ACC_T" "$2" "$3"
  [[ -n $EV && -d $EV ]] && printf '%s\t%s.%s\t%s\n' "$1" "$ACC_T" "$2" "$3" >> "$EV/checks.tsv"
  return 0
}
acc_pass() { ACC_NPASS=$((ACC_NPASS + 1)); acc_line PASS "$1" "${2:-}"; }
acc_fail() { ACC_NFAIL=$((ACC_NFAIL + 1)); acc_line FAIL "$1" "${2:-}"; }
acc_rel()  { ACC_NREL=$((ACC_NREL + 1)); acc_line RELATIVE "$1" "${2:-}"; }
acc_check() {  # NAME OK(0|1) DETAIL: PASS when OK is 0 (a shell status), else FAIL
  if [[ $2 == 0 ]]; then acc_pass "$1" "$3"; else acc_fail "$1" "$3"; fi
}

acc_stop() {
  (( ACC_STARTED )) || return 0
  ACC_STARTED=0
  local log=/dev/null   # the evidence folder may not exist yet (a scene that failed to start)
  [[ -n $EV ]] && mkdir -p "$EV" 2>/dev/null && log="$EV/stop.log"
  HARNESS_INSTANCE=$INST "$HS/stop.sh" > "$log" 2>&1 || true
  if pgrep -f -- "omaspaces-harness/$INST/" > /dev/null 2>&1; then
    acc_line FAIL stop "processes of instance $INST are left: $(pgrep -f -- "omaspaces-harness/$INST/" | tr '\n' ' ')"
    ACC_NFAIL=$((ACC_NFAIL + 1))
  fi
}
acc_error() {
  echo "ERROR $ACC_T $*"
  [[ -n $EV && -d $EV ]] && printf 'ERROR\t%s\t%s\n' "$ACC_T" "$*" >> "$EV/checks.tsv"
  acc_stop
  exit 2
}
acc_trap() {
  local rc=$?
  if (( ACC_STARTED )); then
    echo "ERROR $ACC_T interrupted (status $rc): stopping instance $INST"
    acc_stop
  fi
}

acc_init() {  # TEST-ID args...
  ACC_T=$1; shift
  local a
  for a in "$@"; do
    case "$a" in
      --quick) MODE=quick ;;
      --full) MODE=full ;;
      -*) echo "usage: $(basename "$0") PLUGIN.so [--quick|--full]" >&2; exit 2 ;;
      *) SO=$a ;;
    esac
  done
  [[ -n $SO ]] || { echo "usage: $(basename "$0") PLUGIN.so [--quick|--full]" >&2; exit 2; }
  SO=$(readlink -f -- "$SO" 2> /dev/null || true)
  [[ -f $SO && $(basename "$SO") =~ ^omaspaces-native-[0-9a-f]{12}\.so$ ]] || { echo "$ACC_T: not an Omaspaces native build: $SO" >&2; exit 2; }
  local prefix=${ACC_PREFIX:-tests}
  [[ $prefix =~ ^[A-Za-z][A-Za-z0-9-]{0,15}$ ]] || { echo "$ACC_T: bad ACC_PREFIX '$prefix'" >&2; exit 2; }
  INST="$prefix-$(tr 'A-Z' 'a-z' <<< "$ACC_T")-$$"
  export HARNESS_INSTANCE=$INST
  unset HARNESS_EXTRA HARNESS_DIR HARNESS_SCENE_EXTRA
  # shellcheck source=../harness/lib.sh
  source "$HS/lib.sh"   # H STATE LOGS OUT XDGR CONF TOOLS_BIN pid_is read_state hctl
  EV="$OUT/accept-$(tr 'A-Z' 'a-z' <<< "$ACC_T")"
  TL="$XDGR/state/omaspaces/timing.log"
  trap acc_trap EXIT
  ACC_T0=$(date +%s)
  for t in python3 magick grim awk; do command -v "$t" > /dev/null || { echo "$ACC_T: $t not found" >&2; exit 2; }; done
  "$ACC_TOOLS_SRC/build.sh" > /dev/null 2>&1 || { echo "$ACC_T: building the test tools failed ($ACC_TOOLS_SRC/build.sh)" >&2; exit 2; }
}

# acc_extra NAME: writes stdin (Lua for the scene) to the instance folder and prints its path,
# for acc_scene's EXTRA argument (start.sh keeps the instance folder; it renews only conf/ and
# state/).
acc_extra() {
  mkdir -p "$H"
  cat > "$H/accept-$1.lua"
  echo "$H/accept-$1.lua"
}

# acc_scene KIND [EXTRA.lua]: m1 (the M1 scene, light: 3 outputs, 5 tiles each), live (the
# live-like scene with the browser), live-light (live without the browser: faster).
acc_scene() {
  local kind=$1 extra=${2:-}
  ACC_STARTED=1
  [[ -n $extra ]] && export HARNESS_SCENE_EXTRA=$extra
  local log
  log=$(mktemp)
  case "$kind" in
    m1) "$HS/scene-m1.sh" > "$log" 2>&1 || { mkdir -p "$OUT"; cp "$log" "$OUT/scene.log"; rm -f "$log"; acc_error "scene m1 did not start (see $OUT/scene.log)"; } ;;
    live) "$HS/scene-live.sh" > "$log" 2>&1 || { mkdir -p "$OUT"; cp "$log" "$OUT/scene.log"; rm -f "$log"; acc_error "scene live did not start (see $OUT/scene.log)"; } ;;
    live-light) "$HS/scene-live.sh" --no-browser > "$log" 2>&1 || { mkdir -p "$OUT"; cp "$log" "$OUT/scene.log"; rm -f "$log"; acc_error "scene live-light did not start (see $OUT/scene.log)"; } ;;
    bare) HARNESS_EXTRA=${extra:-} "$HS/start.sh" 3 > "$log" 2>&1 || { mkdir -p "$OUT"; cp "$log" "$OUT/scene.log"; rm -f "$log"; acc_error "bare instance did not start (see $OUT/scene.log)"; } ;;
    *) rm -f "$log"; acc_error "unknown scene $kind" ;;
  esac
  unset HARNESS_SCENE_EXTRA
  mkdir -p "$EV"
  : > "$EV/checks.tsv"
  mv -f "$log" "$EV/scene.log"
  acc_log "instance $INST, scene $kind, mode $MODE, build $(basename "$SO")"
}

acc_load() {  # [--opt name=value]...
  "$HS/load-plugin.sh" --opt debug_timing=1 "$@" "$SO" > "$EV/load.log" 2>&1 || acc_error "the build did not load (see $EV/load.log)"
  # Options set at runtime are lost on a config reload: keep debug_timing in extra.lua too.
  echo 'hl.config({ plugin = { omaspaces = { debug_timing = 1 } } })' >> "$CONF/extra.lua"
  local s
  s=$(acc_state)
  [[ $s == CLOSED ]] || acc_error "the build loaded but its state is '$s', not CLOSED"
}

acc_opt() {  # NAME VALUE: sets a plugin option at runtime (lost on a config reload)
  hc eval "hl.config({ plugin = { omaspaces = { $1 = $2 } } })" > /dev/null
}

acc_done() {
  local dt=$(( $(date +%s) - ACC_T0 ))
  acc_stop
  echo "SUMMARY $ACC_T pass=$ACC_NPASS fail=$ACC_NFAIL relative=$ACC_NREL seconds=$dt evidence=$EV"
  printf 'SUMMARY\t%s\tpass=%s fail=%s relative=%s seconds=%s\n' "$ACC_T" "$ACC_NPASS" "$ACC_NFAIL" "$ACC_NREL" "$dt" >> "$EV/checks.tsv"
  trap - EXIT
  (( ACC_NFAIL == 0 ))
  exit $?
}

# ---- the nested instance ---------------------------------------------------------------------
hc() { "$HS/hctl.sh" "$@"; }
kb() { "$HS/run-client.sh" -f "$T/vkbd" "$@"; }   # vkbd [--log PATH] STEP...
ptr() { "$HS/input.sh" ptr "$@"; }                # vptr commands (abs/rel/down/up/click/sleep)
click() { "$HS/input.sh" click "$@"; }            # [BTN] X Y (layout coordinates)
move() { "$HS/input.sh" move "$@"; }
client() { "$HS/run-client.sh" "$@" > /dev/null; }  # NAME CMD... (background)
client_pid() { cat "$STATE/clients/$1.pid" 2>/dev/null; }
client_stop() {  # NAME: SIGTERM a run-client.sh client by its recorded identity
  local pid cmd
  pid=$(client_pid "$1") || return 0
  cmd=$(cat "$STATE/clients/$1.cmd" 2>/dev/null) || return 0
  pid_is "$pid" "$cmd" && kill -TERM "$pid" 2>/dev/null
  for _ in $(seq 30); do pid_is "$pid" "$cmd" || break; sleep 0.1; done
  rm -f "$STATE/clients/$1.pid" "$STATE/clients/$1.cmd"
}
acc_state() {
  hc omaspaces state 2>/dev/null | python3 -c 'import json,sys
try: print(json.loads(sys.stdin.readline())["state"])
except Exception: print("?")'
}
acc_waitstate() {  # STATE [timeout_s]: polls every 20 ms; prints the state seen last
  local want=$1 n=$(( ${2:-3} * 50 )) s=""
  for _ in $(seq "$n"); do
    s=$(acc_state)
    [[ $s == "$want" ]] && break
    sleep 0.02
  done
  echo "$s"
}
acc_dump() { hc omaspaces dump; }
acc_monid() {  # MONITOR NAME -> the plugin's monitor id (the timing log's mon=)
  acc_dump | sed -n "s/^monitor id=\([0-9]*\) name=$1 .*/\1/p" | head -n1
}
acc_statejson() { hc omaspaces state 2>/dev/null | head -n1; }
acc_active() {  # prints "NESTED-1:11 NESTED-2:24 ..." and the focused monitor first with a *
  hc -j monitors | python3 -c 'import json,sys
print(" ".join("%s%s:%s" % ("*" if m["focused"] else "", m["name"], m["activeWorkspace"]["id"]) for m in json.load(sys.stdin)))'
}
acc_active_ws() {  # MONITOR -> active workspace id
  hc -j monitors | python3 -c 'import json,sys
for m in json.load(sys.stdin):
    if m["name"] == sys.argv[1]: print(m["activeWorkspace"]["id"])' "$1"
}
acc_activewin() {  # the focused window's class (or "none")
  hc -j activewindow 2>/dev/null | python3 -c 'import json,sys
try: print(json.load(sys.stdin).get("class") or "none")
except Exception: print("none")'
}
acc_wait_class() {  # CLASS [timeout_s]: waits until a window of that class is mapped; prints its address
  local n=$(( ${2:-10} * 10 )) a=""
  for _ in $(seq "$n"); do
    a=$(hc -j clients | python3 -c 'import json,sys
for c in json.load(sys.stdin):
    if c["class"] == sys.argv[1]: print(c["address"]); break' "$1")
    [[ -n $a ]] && break
    sleep 0.1
  done
  echo "$a"
}
acc_tile() {  # MONITOR WS -> "x y w h" of the tile in layout coordinates (from the dump), or nothing
  acc_dump | python3 -c '
import sys, re
mon, ws = sys.argv[1], sys.argv[2]
cur, pos = None, (0, 0)
for line in sys.stdin:
    m = re.match(r"monitor id=\d+ name=(\S+) pos=(-?\d+),(-?\d+)", line)
    if m:
        cur, pos = m.group(1), (int(m.group(2)), int(m.group(3)))
        continue
    m = re.match(r"\s+tile index=\d+ ws=(-?\d+) .* mosaic=([-\d.]+),([-\d.]+),([-\d.]+),([-\d.]+)", line)
    if m and cur == mon and m.group(1) == ws:
        x, y, w, h = (float(v) for v in m.groups()[1:])
        print(round(x + pos[0]), round(y + pos[1]), round(w), round(h))
        break' "$1" "$2"
}
acc_tile_center() {  # MONITOR WS -> "x y"
  local b
  b=$(acc_tile "$1" "$2")
  [[ -n $b ]] || return 1
  read -r x y w h <<< "$b"
  echo "$(( x + w / 2 )) $(( y + h / 2 ))"
}
# Freezes (STOP) or thaws (CONT) the scene's clients, except the keyboard and pointer keepers and
# the names given: ACC_FREEZE_EXCEPT="bg1 bg2". Browser children are found by the profile path.
acc_signal_clients() {  # STOP|CONT
  local f name pid cmd
  for f in "$STATE"/clients/*.pid; do
    [[ -e $f ]] || continue
    name=$(basename "${f%.pid}")
    case " keeper-kbd keeper-ptr ${ACC_FREEZE_EXCEPT:-} " in *" $name "*) continue ;; esac
    pid=$(cat "$f"); cmd=$(cat "${f%.pid}.cmd" 2>/dev/null) || continue
    pid_is "$pid" "$cmd" && kill "-$1" "$pid" 2>/dev/null
  done
  for pid in $(pgrep -f -- "--user-data-dir=$OUT/chrome-profile" 2>/dev/null); do kill "-$1" "$pid" 2>/dev/null; done
  return 0
}
acc_freeze() { acc_signal_clients STOP; sleep 0.3; }
acc_thaw() { acc_signal_clients CONT; }

# Timing log lines from a CLOCK_MONOTONIC ns on (to an optional end).
acc_tl_since() { awk -v a="$1" -v b="${2:-0}" '$1+0 >= a+0 && (b+0 == 0 || $1+0 <= b+0)' "$TL"; }

# Screenshot of one output (or all) as binary PPM: acc_shot OUTPUT|all FILE.ppm
acc_shot() { "$HS/shot.sh" "$1" "$2" -t ppm > /dev/null 2>&1 || return 1; [[ -s $2 ]]; }
# pixdiff A B [ARGS...]: prints its line
acc_pixdiff() { "$T/pixdiff" "$@"; }
acc_field() { sed -n "s/.*\b$1=\([^ ]*\).*/\1/p" <<< "$2" | head -n1; }   # KEY LINE -> value

# The nested Hyprland's log: a mark (its line count) and the error lines since a mark, without
# the noise every harness instance has (no pointer or keyboard device yet, wtype, config watcher,
# surface enter on a removed output).
acc_logmark() { wc -l < "$LOGS/hyprland.stdout.log" 2>/dev/null || echo 0; }
acc_logerrs() {  # MARK -> "count<TAB>distinct lines (up to 6, ' | ' separated)"
  tail -n +$(( ${1:-0} + 1 )) "$LOGS/hyprland.stdout.log" 2>/dev/null | sed 's/\x1b\[[0-9;]*m//g' \
    | grep -aE '(ERR|CRIT)( from aquamarine)? \]|\[omaspaces\].*(error|fault|broken|watchdog|fail)' \
    | grep -avE 'setPointerFocus without a valid pointer|setKeyboardFocus without a valid keyboard|No keyboard on bound wl_keyboard|CConfigWatcher|CWLSurfaceResource::enter' \
    | cut -c1-200 | sed -E 's/[0-9a-fx]{8,}/N/g' | sort | uniq -c | sort -rn \
    | awk '{ n += $1; if (k++ < 6) { $1 = $1 "x"; l = l (l ? " | " : "") $0 } } END { printf "%d\t%s\n", n + 0, l }'
}

# The plugin's own idea of a clean, closed state (the dump): CLOSED, no input held, no seat
# grab, none of our key handlers in the stack, no cursor override, nothing pending, not broken.
# Prints "clean" or "NOT CLEAN key=value ...".
acc_clean() {
  acc_dump 2>/dev/null | python3 -c 'import re, sys
t = sys.stdin.read()
lines = [l for l in t.splitlines() if l.startswith(("state=", "selection", "input "))]
if not lines:
    print("NOT CLEAN no dump"); sys.exit()
kv = dict(re.findall(r"(\w+)=(\S+)", "\n".join(lines)))
want = {"state": "CLOSED", "held": "0", "seat_grab": "0", "our_grab": "0", "ours_in_stack": "0", "owned_keys": "0",
        "owned_by_us": "0", "cursor_override": "-", "closed_pending": "0", "broken": "0", "taken_buttons": "0", "leave_held": "0"}
bad = ["%s=%s" % (k, kv.get(k)) for k, v in want.items() if kv.get(k) != v]
print("clean" if not bad else "NOT CLEAN " + " ".join(bad))'
}

# Crash reports and faults since the start of the test.
acc_health() {  # NAME: no crash report, Hyprland alive, no fault/broken/watchdog in the timing log
  local crash faults alive=1
  crash=$(find "$XDGR/cache/hyprland" -name 'hyprlandCrashReport*' 2>/dev/null | wc -l)
  faults=$(grep -cE ' (fault|broken|watchdog) ' "$TL" 2>/dev/null || true)
  pid_is "$(read_state hypr.pid)" "$HYPR_CONF" || alive=0
  [[ $crash == 0 && ${faults:-0} == 0 && $alive == 1 ]]
  acc_check "${1:-health}" $? "hyprland_alive=$alive crash_reports=$crash timing_faults=${faults:-0}"
}
