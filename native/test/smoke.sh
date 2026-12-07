#!/usr/bin/env bash
# smoke.sh PLUGIN.so: the per-build smoke test (design 11.4). load.sh runs it once per new build
# id before the first live load; it can also be run by hand.
#
# It starts a FRESH nested harness instance (HARNESS_INSTANCE=smoke-<pid>, 2 outputs), never the
# live session: every compositor call goes through the harness's guarded hctl.sh, and keys come
# from the harness's vkbd, which refuses any other socket. In it, it loads PLUGIN.so with
# debug_timing = 1 and checks, in this order:
#   load           the build loads, is listed with its id, starts CLOSED and not broken
#   keys-closed    with the overview closed, keys reach the focused client (conflog)
#   binds-open     stand-ins of the user's binds fire while the overview is open (Ctrl+Alt+S,
#                  XF86AudioRaiseVolume) and it stays open; the non-consuming plain Escape
#                  (Superwhisper's shape) fires too when Escape closes it
#   escape         Right, Escape closes without switching
#   arrows-return  Right, Right, Left, Return switch NESTED-1 from 11 to 12 and close; then Left,
#                  Return switch back to 11 (and the client gets the keyboard again)
#   no-key-open    the focused client gets no key press while the overview is open
#   no-stuck       no key or modifier stays pressed in the client
#   double-50      Alt+Up twice 50 ms apart ends CLOSED in time, the screen equals the reference
#                  desktop, and nothing is drawn after CLOSED (T4)
#   triple-50      Alt+Up three times 50 ms apart ends OPEN; one more press closes, and the screen
#                  equals the reference (T4)
#   unload-open    unloading while OPEN keeps Hyprland running and leaves the build unlisted, its
#                  hyprctl command and Lua function gone, the screen equal to the reference,
#                  "<id> <instance>" in clean-exit, and the keyboard with the client (T7)
#   logs           no crash report, no ERR or CRIT line in the nested log since the load (known
#                  harness noise aside), no fault, broken or watchdog event in the timing log
# and then stops the instance (stop.sh) and checks that no process of it is left.
#
# Exit status: 0 every check passed; 1 a check failed (the build's fault: load.sh strikes the id);
# 2 the test could not run (bad argument, the harness or the test client did not start, the
# keyboard did not reach the client before the load): load.sh then refuses without a strike.
# OMASPACES_SMOKE_INSTANCE=smoke-<n> names the instance (load.sh passes smoke-<its pid>, so it
# can stop the instance after a timeout). The instance folder ~/.cache/omaspaces-harness/<it>/
# (logs, screenshots, timing log) is removed after a pass and kept after a failure (the newest 3
# failed ones are kept); OMASPACES_SMOKE_KEEP=1 keeps it always. The summary is printed at the
# end and saved there as out/smoke-summary.txt.
set -uo pipefail

NATIVE="$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd)"
HS="$NATIVE/test/harness"

[[ $# -eq 1 ]] || { echo "usage: smoke.sh PLUGIN.so" >&2; exit 2; }
SO=$(readlink -f -- "$1" 2> /dev/null || true)
if [[ -z $SO || ! -f $SO || ! $(basename "$SO") =~ ^omaspaces-native-([0-9a-f]{12})\.so$ ]]; then
  echo "smoke.sh: not an Omaspaces native build: $1" >&2
  exit 2
fi
ID=${BASH_REMATCH[1]}
for t in jq python3 timeout awk pgrep grim; do
  command -v "$t" > /dev/null || { echo "smoke.sh: $t not found" >&2; exit 2; }
done
INST=${OMASPACES_SMOKE_INSTANCE:-smoke-$$}
[[ $INST =~ ^smoke-[0-9]+$ ]] || { echo "smoke.sh: bad OMASPACES_SMOKE_INSTANCE '$INST' (smoke-<number>)" >&2; exit 2; }

export HARNESS_INSTANCE=$INST
unset HARNESS_EXTRA HARNESS_DIR
# shellcheck source=harness/lib.sh
source "$HS/lib.sh"          # H, STATE, LOGS, OUT, XDGR, HROOT, HYPR_CONF, pid_is, read_state
KEEP=${OMASPACES_SMOKE_KEEP:-0}
CLOG="$OUT/conflog.log"
BINDS="$OUT/smoke-binds.log"
TLOG="$XDGR/state/omaspaces/timing.log"
SUMMARY="$OUT/smoke-summary.txt"
REFRESH_MS=16.68
STARTED=0 LOADED=0 FAILS=0 RC=0
RES=()

log() { echo "smoke[$ID]: $*"; }
res() {  # name PASS|FAIL detail
  RES+=("$(printf '%-13s %s  %s' "$1" "$2" "$3")")
  [[ $2 == PASS ]] || FAILS=$((FAILS + 1))
  log "$2 $1: $3"
}
inconclusive() { log "INCONCLUSIVE: $*"; RES+=("$(printf '%-13s %s  %s' setup INCONCLUSIVE "$*")"); RC=2; exit 2; }

hc() { timeout 10 "$HS/hctl.sh" "$@"; }
mono() { python3 -Ic 'import time; print(time.monotonic_ns())'; }
state_now() { hc omaspaces state 2> /dev/null | jq -r '.state // empty' 2> /dev/null || true; }
LAST_STATE=""
wait_state() {  # STATE SECONDS
  local end=$(( ${EPOCHREALTIME/./} + $2 * 1000000 )) s
  while :; do
    s=$(state_now)
    LAST_STATE=$s
    [[ $s == "$1" ]] && return 0
    (( ${EPOCHREALTIME/./} < end )) || return 1
    sleep 0.03
  done
}
keys() { timeout 15 "$HS/run-client.sh" -f "$TB/vkbd" "$@" >> "$LOGS/smoke-vkbd.log" 2>&1; }
ws_of() { hc -j monitors 2> /dev/null | jq -r --arg m "$1" '.[] | select(.name == $m) | .activeWorkspace.id' 2> /dev/null || true; }
listed() { hc -j plugin list 2> /dev/null | jq -r '.[]? | select(.name == "omaspaces-native") | .description' 2> /dev/null || true; }
shot() { timeout 20 "$HS/shot.sh" all "$1" -t ppm > /dev/null 2>&1; }
clog_pid() { local p; p=$(read_state clients/clog.pid) || return 1; pid_is "$p" "$(cat "$STATE/clients/clog.cmd")" && echo "$p"; }
clog_signal() { local p; p=$(clog_pid) && kill "-$1" "$p" 2> /dev/null; return 0; }
hypr_alive() { local p; p=$(read_state hypr.pid) && pid_is "$p" "$HYPR_CONF"; }
lines() { if [[ -f $1 ]]; then wc -l < "$1"; else echo 0; fi; }
force_close() { hc omaspaces close > /dev/null 2>&1; wait_state CLOSED 3 || true; }

# Key presses the client logged in (FROM, TO] (CLOCK_MONOTONIC ns): "<count> <syms>".
presses() {
  awk -v a="$1" -v b="$2" '$2 == "key" && $1 + 0 > a + 0 && $1 + 0 <= b + 0 && / state=pressed/ {
      n++; for (i = 3; i <= NF; i++) if ($i ~ /^sym=/) s = s " " substr($i, 5) }
    END { printf "%d%s\n", n, s }' "$CLOG" 2> /dev/null || echo "0 (no log)"
}
# What the client still holds at the end of its log: "" or " key<evdev>... mods=0x..".
held() {
  awk '
    $2 == "kbd_enter" { delete down; mods = "0x0"
      if (match($0, /keys=\[[^]]*\]/)) { s = substr($0, RSTART + 6, RLENGTH - 7); n = split(s, k, ","); for (i = 1; i <= n; i++) if (k[i] != "") down[k[i]] = 1 } }
    $2 == "kbd_leave" { delete down; mods = "0x0" }
    $2 == "key" { e = ""; st = ""
      for (i = 3; i <= NF; i++) { if ($i ~ /^evdev=/) e = substr($i, 7); if ($i ~ /^state=/) st = substr($i, 7) }
      if (st == "pressed") down[e] = 1; else delete down[e] }
    $2 == "mods" { for (i = 3; i <= NF; i++) if ($i ~ /^depressed=/) mods = substr($i, 11) }
    END { out = ""; for (k in down) out = out " key" k; if (mods != "" && mods != "0x0") out = out " mods=" mods; print out }' "$CLOG" 2> /dev/null
}
# Pixels that differ between two PPM screenshots: "<pixels> [bbox]" ("size ..." if they differ in size).
pixdiff() {
  python3 -I - "$1" "$2" << 'PY'
import re, sys
def load(p):
    d = open(p, "rb").read()
    m = re.match(rb"P6\s+(\d+)\s+(\d+)\s+(\d+)\s", d)
    if not m:
        print("unreadable " + p); sys.exit(2)
    w, h, _ = map(int, m.groups())
    return w, h, d[m.end():]
w, h, a = load(sys.argv[1]); w2, h2, b = load(sys.argv[2])
if (w, h) != (w2, h2):
    print(f"size {w}x{h} != {w2}x{h2}"); sys.exit(0)
if a == b:
    print("0"); sys.exit(0)
x = (int.from_bytes(a, "little") ^ int.from_bytes(b, "little")).to_bytes(len(a), "little")
row, n, x0, y0, x1, y1 = w * 3, 0, w, h, -1, -1
for y in range(h):
    r = x[y * row:(y + 1) * row]
    if r.count(0) == row:
        continue
    for i in range(0, row, 3):
        if r[i] or r[i + 1] or r[i + 2]:
            n += 1; px = i // 3
            x0 = min(x0, px); x1 = max(x1, px)
    y0 = min(y0, y); y1 = max(y1, y)
print(f"{n} box={x0},{y0}-{x1},{y1}")
PY
}
# The screen against the reference, 0.6 s after CLOSED and, if that differs, again 1 s later
# (nothing of ours is drawn after CLOSED, which the timing log checks; a late difference that
# goes away is a Hyprland animation, one that stays is a ghost). Sets SHOT_DIFF (final) and
# SHOT_NOTE; status 0 when the final screen equals the reference.
SHOT_DIFF="" SHOT_NOTE=""
settled_diff() {  # name
  local first
  sleep 0.6
  shot "$OUT/$1.ppm"; first=$(pixdiff "$REF" "$OUT/$1.ppm")
  SHOT_DIFF=$first SHOT_NOTE="0 px differ from the reference"
  [[ $first == 0 ]] && return 0
  sleep 1.0
  shot "$OUT/$1-late.ppm"; SHOT_DIFF=$(pixdiff "$REF" "$OUT/$1-late.ppm")
  SHOT_NOTE="$first px differed at +0.6 s, $SHOT_DIFF at +1.6 s"
  [[ $SHOT_DIFF == 0 ]]
}
# Timing-log events in (FROM, TO] ns: one line per event.
tevents() { awk -v a="$1" -v b="$2" '$1 + 0 > a + 0 && $1 + 0 <= b + 0' "$TLOG" 2> /dev/null; }
# The "to=" states of the state events on stdin: ">OPENING>OPEN>...".
transitions() { awk '$2 == "state" { for (i = 3; i <= NF; i++) if ($i ~ /^to=/) s = s ">" substr($i, 4) } END { print s }'; }

cleanup() {
  local rc=$RC left
  trap - EXIT INT TERM HUP
  if (( STARTED )); then
    clog_signal CONT
    mkdir -p "$LOGS"
    "$HS/stop.sh" > "$LOGS/smoke-stop.log" 2>&1
    left=$(pgrep -af -- "$H/" || true)
    if [[ -n $left ]]; then
      RES+=("$(printf '%-13s %s  %s' stop FAIL "processes left: $(tr '\n' ';' <<< "$left")")")
      FAILS=$((FAILS + 1))
    else
      RES+=("$(printf '%-13s %s  %s' stop PASS "stop.sh left no process of $HARNESS_INSTANCE")")
    fi
  fi
  if (( rc == 0 )); then
    if (( FAILS )); then rc=1; elif (( ! LOADED )); then rc=2; fi
  fi
  local summary
  summary=$(
    echo "Omaspaces native smoke test: build $ID ($SO), instance $HARNESS_INSTANCE, $(date -Is)"
    (( ${#RES[@]} )) && printf '  %s\n' "${RES[@]}"
    case $rc in 0) echo "RESULT: PASS" ;; 1) echo "RESULT: FAIL ($FAILS)" ;; *) echo "RESULT: INCONCLUSIVE (exit $rc)" ;; esac
  )
  echo "$summary"
  rm -f "$OUT"/*.ppm 2> /dev/null
  if [[ -d $H ]]; then
    [[ -d $OUT ]] && echo "$summary" > "$SUMMARY"
    if (( rc == 0 )) && [[ $KEEP != 1 ]]; then
      rm -rf -- "${HROOT:?}/$HARNESS_INSTANCE"
    else
      echo "smoke.sh: kept $H"
      # Keep only the newest 3 failed smoke instances (never one that still runs).
      for d in $(ls -1dt "$HROOT"/smoke-* 2> /dev/null | tail -n +4); do
        [[ $d =~ /smoke-[0-9]+$ && $d != "$H" && ! -s $d/state/hypr.pid ]] && rm -rf -- "$d"
      done
    fi
  fi
  exit "$rc"
}
trap cleanup EXIT
trap 'RC=130; exit 130' INT TERM HUP

# ------------------------------------------------------------------ setup (failures: exit 2)
log "instance $HARNESS_INSTANCE, build $SO"
mkdir -p "$HROOT"
TB=$("$NATIVE/test/tools/build.sh" vkbd conflog 2> "$HROOT/.$HARNESS_INSTANCE-tools.log" | tail -n1) || TB=""
if [[ -z $TB ]]; then
  cat "$HROOT/.$HARNESS_INSTANCE-tools.log" >&2; rm -f "$HROOT/.$HARNESS_INSTANCE-tools.log"; inconclusive "building the test tools failed"
fi
rm -f "$HROOT/.$HARNESS_INSTANCE-tools.log"
[[ -x $TB/vkbd && -x $TB/conflog ]] || inconclusive "vkbd or conflog missing in '$TB'"

# A fresh instance: whatever an older run of this name left (nothing of it may still run).
if [[ -d $H ]]; then
  if hypr_alive; then inconclusive "instance $HARNESS_INSTANCE is running already"; fi
  "$HS/stop.sh" > /dev/null 2>&1
  rm -rf -- "${HROOT:?}/$HARNESS_INSTANCE"
fi
mkdir -p "$H"
cat > "$H/smoke-extra.lua" << 'LUA'
-- Omaspaces native smoke test (native/test/smoke.sh): stand-ins with the shapes of the user's
-- binds, whose only action is a line in out/smoke-binds.log.
local H = os.getenv("HARNESS_DIR")
local n = 0
local function mark(what)
  n = n + 1
  local f = io.open(H .. "/out/smoke-binds.log", "a")
  if f then f:write(string.format("%s #%d\n", what, n)); f:close() end
end
local function bind(keys, what, opts)
  local ok, err = pcall(hl.bind, keys, function() mark(what) end, opts)
  if not ok then mark("bind-error " .. keys .. ": " .. tostring(err)) end
end
bind("CTRL + ALT + S", "ctrl+alt+s")                                  -- screenshot
bind("XF86AudioRaiseVolume", "volume-up", { locked = true, repeating = true })
bind("Escape", "escape", { non_consuming = true })                    -- Superwhisper: cancel
bind("Alt_L", "alt-release", { release = true, transparent = true, ignore_mods = true, non_consuming = true })
hl.window_rule({ name = "smoke-conflog-ws11", match = { class = "^smoke-conflog$" }, workspace = "11" })
hl.config({ cursor = { invisible = true } })
LUA
start_instance() { HARNESS_NO_KEEPER=1 HARNESS_EXTRA="$H/smoke-extra.lua" "$HS/start.sh" 2 > "$H/smoke-start.log" 2>&1; }   # its own keeper below
STARTED=1   # from here on, cleanup runs stop.sh
if ! start_instance; then
  # start.sh can take a Hyprland that has not exec'ed yet for a dead one (its first liveness
  # check reads the forked shell's cmdline): stop what it left and try once more. The first
  # attempt's logs and crash reports move aside, so the checks below see only the second one.
  log "start.sh failed ($(tail -n1 "$H/smoke-start.log")); stopping and retrying once"
  "$HS/stop.sh" > "$H/smoke-stop-1.log" 2>&1
  mkdir -p "$H/attempt-1"
  mv -f "$H/smoke-start.log" "$H/smoke-stop-1.log" "$H/attempt-1/"
  if [[ -d $LOGS ]]; then mv -f "$LOGS" "$H/attempt-1/logs"; fi
  if [[ -d $XDGR/cache/hyprland ]]; then mv -f "$XDGR/cache/hyprland" "$H/attempt-1/crash-reports"; fi
  start_instance || { cat "$H/smoke-start.log"; inconclusive "start.sh failed twice"; }
fi
hypr_alive || inconclusive "the nested Hyprland is not running"
SIG=$(read_state sig)
if grep -q '^bind-error' "$BINDS" 2> /dev/null; then inconclusive "stand-in binds: $(grep '^bind-error' "$BINDS" | head -3 | tr '\n' ';')"; fi

"$HS/run-client.sh" kbd "$TB/vkbd" --idle --log "$OUT/vkbd-idle.log" > /dev/null 2>&1 || inconclusive "vkbd keeper did not start"
"$HS/run-client.sh" clog "$TB/conflog" --app-id smoke-conflog --title smoke-conflog --no-frame-log --log "$CLOG" > /dev/null 2>&1 \
  || inconclusive "conflog did not start"
for _ in $(seq 100); do
  [[ -n $(hc -j clients 2> /dev/null | jq -r '.[]? | select(.class == "smoke-conflog") | .address' 2> /dev/null) ]] && grep -q ' kbd_enter ' "$CLOG" 2> /dev/null && break
  sleep 0.05
done
grep -q ' kbd_enter ' "$CLOG" 2> /dev/null || inconclusive "conflog did not map or did not get the keyboard focus"
t0=$(mono); keys a; sleep 0.3
[[ $(presses "$t0" "$(mono)") == 1* ]] || inconclusive "a key did not reach conflog before the plugin was loaded"
WS0=$(ws_of NESTED-1)
[[ $WS0 == 11 ]] || inconclusive "NESTED-1 shows workspace '$WS0', not 11"

# ------------------------------------------------------------------ load
LOG0=$(lines "$LOGS/hyprland.stdout.log")
if out=$("$HS/load-plugin.sh" --opt debug_timing=1 "$SO" 2>&1); then
  LOADED=1
  desc=$(listed)
  st=$(hc omaspaces state 2> /dev/null || true)
  if [[ $desc == *"build $ID"* && $(jq -r '.state' <<< "$st" 2> /dev/null) == CLOSED && $(jq -r '.broken' <<< "$st" 2> /dev/null) == false ]]; then
    res load PASS "listed: $desc; $(tr -d '\n' <<< "$st")"
  else
    res load FAIL "listed '$desc', state '$(tr -d '\n' <<< "$st")'"
  fi
else
  res load FAIL "load-plugin.sh: $(tail -n 3 <<< "$out" | tr '\n' ' ')"
  exit 1
fi

# ------------------------------------------------------------------ keys while closed
t0=$(mono); keys b; sleep 0.3
p=$(presses "$t0" "$(mono)")
if [[ $p == "1 b" ]]; then res keys-closed PASS "conflog got: b"; else res keys-closed FAIL "conflog presses after 'b': $p"; fi

# ------------------------------------------------------------------ input while open
leak_total=0 leak_syms=""
leaks() {  # FROM TO: adds the client's key presses in that window to the leak count
  local p; p=$(presses "$1" "$2")
  leak_total=$((leak_total + ${p%% *}))
  [[ ${p#* } == "$p" ]] || leak_syms+="${p#* } "
}

# Binds while open, then Right and Escape: closes without switching.
keys alt+up
if ! wait_state OPEN 3; then
  res binds-open FAIL "Alt+Up did not open the overview (state '$LAST_STATE')"
  res escape FAIL "not open"
  force_close
else
  t_open=$(mono)
  b0=$(lines "$BINDS")
  keys ctrl+alt+s XF86AudioRaiseVolume x
  sleep 0.3
  fired=$(tail -n +"$((b0 + 1))" "$BINDS" 2> /dev/null | awk '{print $1}' | sort -u | tr '\n' ' ')
  st=$(state_now)
  binds_ok=0
  if [[ $fired == *ctrl+alt+s* && $fired == *volume-up* && $st == OPEN ]]; then binds_ok=1; fi
  [[ $st == OPEN ]] || { keys alt+up; wait_state OPEN 3 || true; }
  b1=$(lines "$BINDS")
  keys Right; sleep 0.15
  keys Escape
  closed=0; wait_state CLOSED 3 && closed=1
  t_close=$(mono)
  ws=$(ws_of NESTED-1)
  esc_bind=$(tail -n +"$((b1 + 1))" "$BINDS" 2> /dev/null | grep -c '^escape ' || true)
  if (( binds_ok && esc_bind >= 1 )); then
    res binds-open PASS "fired while open: ${fired}(state $st); the non-consuming Escape fired $esc_bind time(s)"
  else
    res binds-open FAIL "fired: '${fired}', state after them '$st', non-consuming Escape fired ${esc_bind:-0} time(s)"
  fi
  if (( closed )) && [[ $ws == "$WS0" ]]; then
    res escape PASS "Right, Escape: CLOSED, NESTED-1 stays on $ws"
  else
    res escape FAIL "after Right, Escape: state '$LAST_STATE', NESTED-1 $WS0 -> $ws"
    (( closed )) || force_close
  fi
  leaks "$t_open" "$t_close"
fi

# Right, Right, Left, Return: commits 12. Then Left, Return: back to 11.
want=$((WS0 + 1)) problems=() sel_all=""
keys alt+up
if ! wait_state OPEN 3; then
  problems+=("Alt+Up did not open the overview (state '$LAST_STATE')")
  force_close
else
  t_open=$(mono)
  keys Right; sleep 0.08; keys Right; sleep 0.08; keys Left; sleep 0.15
  keys Return
  closed=0; wait_state CLOSED 3 && closed=1
  t_close=$(mono)
  ws1=$(ws_of NESTED-1)
  leaks "$t_open" "$t_close"
  sel=$(tevents "$t_open" "$t_close" | awk '$2 == "select" { for (i = 3; i <= NF; i++) if ($i ~ /^ws=/) s = s " " substr($i, 4) } END { print s }')
  com=$(tevents "$t_open" "$t_close" | awk '$2 == "commit" { for (i = 3; i <= NF; i++) if ($i ~ /^ws=/) s = s substr($i, 4) } END { print s }')
  sel_all="selected${sel:- nothing}, committed ${com:-nothing}, NESTED-1 $WS0 -> $ws1"
  (( closed )) || { problems+=("Return did not close (state '$LAST_STATE')"); force_close; }
  [[ $ws1 == "$want" ]] || problems+=("NESTED-1 shows $ws1 after Return, want $want")
  if [[ $ws1 == "$want" ]]; then
    sleep 0.4
    keys alt+up
    if wait_state OPEN 3; then
      t_open=$(mono)
      keys Left; sleep 0.15
      keys Return
      wait_state CLOSED 3 || { problems+=("the second Return did not close (state '$LAST_STATE')"); force_close; }
      t_close=$(mono)
      leaks "$t_open" "$t_close"
      ws2=$(ws_of NESTED-1)
      sel_all+=", then Left, Return: -> $ws2"
      [[ $ws2 == "$WS0" ]] || problems+=("Left, Return from $want shows $ws2, want $WS0")
    else
      problems+=("Alt+Up on $want did not open the overview (state '$LAST_STATE')")
      force_close
    fi
  fi
fi
if [[ $(ws_of NESTED-1) != "$WS0" ]]; then   # put the client back in front for what follows
  hc dispatch "hl.dsp.focus({ workspace = $WS0 })" > /dev/null 2>&1; sleep 0.5
fi
sleep 0.3
t0=$(mono); keys key:1; sleep 0.3
p=$(presses "$t0" "$(mono)")
[[ $p == "1 1" ]] || problems+=("after the switches, a key reached conflog as '$p'")
if (( ${#problems[@]} == 0 )); then
  res arrows-return PASS "$sel_all; conflog has the keyboard again"
else
  res arrows-return FAIL "$(printf '%s; ' "${problems[@]}")[$sel_all]"
fi

if (( leak_total == 0 )); then
  res no-key-open PASS "conflog got no key press while the overview was open"
else
  res no-key-open FAIL "conflog got $leak_total key press(es) while open:$leak_syms"
fi
sleep 0.3
h=$(held)
if [[ -z $h ]]; then res no-stuck PASS "nothing held in conflog"; else res no-stuck FAIL "conflog still holds:$h"; fi

# ------------------------------------------------------------------ double and triple press (T4)
force_close
clog_signal STOP                    # its frame counter must not change the reference
sleep 0.7
REF="$OUT/ref.ppm"
shot "$REF" || res double-50 FAIL "reference screenshot failed"

t0=$(mono)
keys alt+up 50 alt+up
if wait_state CLOSED 3; then
  settled_diff double && d=0 || d=$SHOT_DIFF
  sleep 0.3
  ev=$(tevents "$t0" "$(mono)")
  toggles=$(awk '$2 == "toggle"' <<< "$ev" | wc -l)
  last_closed=$(awk '$2 == "state" && / to=CLOSED/ { t = $1 } END { print t + 0 }' <<< "$ev")
  late=$(awk -v c="$last_closed" '$2 == "draw" && $1 + 0 > c + 0' <<< "$ev" | wc -l)
  trans=$(transitions <<< "$ev")
  # From the second toggle to CLOSED: the reversal takes close_ms x (1 - e) from the key, plus
  # up to a refresh to the frame that ends it; allowed: that + 2 refreshes.
  read -r rev_ms rev_max < <(awk -v c="$last_closed" -v r="$REFRESH_MS" '$2 == "toggle" { t = $1; e = -1
      for (i = 3; i <= NF; i++) if ($i ~ /^e=/) e = substr($i, 3) + 0 }
    END { if (!t || !c) { print "? 0"; exit } m = (e >= 0 && e <= 1) ? 220 * (1 - e) : 220
          printf "%.1f %.1f\n", (c - t) / 1e6, m + 2 * r }' <<< "$ev")
  in_time=0; [[ $rev_ms != "?" ]] && awk -v a="$rev_ms" -v b="$rev_max" 'BEGIN { exit !(a <= b) }' && in_time=1
  if [[ $d == 0 && $toggles == 2 && $last_closed != 0 && $late == 0 && $in_time == 1 ]]; then
    res double-50 PASS "toggles $toggles, states $trans, CLOSED $rev_ms ms after the second toggle (limit $rev_max), $SHOT_NOTE, no draw after CLOSED"
  else
    res double-50 FAIL "toggles $toggles, states $trans, CLOSED $rev_ms ms after the second toggle (limit $rev_max), $SHOT_NOTE, draws after CLOSED: $late"
  fi
else
  res double-50 FAIL "not CLOSED 3 s after the second press (state '$LAST_STATE')"
  force_close
fi

t0=$(mono)
keys alt+up 50 alt+up 50 alt+up
if wait_state OPEN 3; then
  sleep 0.3
  trans=$(tevents "$t0" "$(mono)" | transitions)
  toggles=$(tevents "$t0" "$(mono)" | awk '$2 == "toggle"' | wc -l)
  keys alt+up
  if wait_state CLOSED 3; then
    if settled_diff triple && [[ $toggles == 3 ]]; then
      res triple-50 PASS "3 toggles ended OPEN (states $trans); one more Alt+Up closed it, $SHOT_NOTE"
    else
      res triple-50 FAIL "$toggles toggles ended OPEN (states $trans), after closing: $SHOT_NOTE"
    fi
  else
    res triple-50 FAIL "ended OPEN, but one more Alt+Up did not close it (state '$LAST_STATE')"
    force_close
  fi
else
  res triple-50 FAIL "not OPEN 3 s after the third press (state '$LAST_STATE')"
  force_close
fi

# ------------------------------------------------------------------ unload while OPEN (T7)
problems=()
keys alt+up
wait_state OPEN 3 || problems+=("Alt+Up did not open the overview before the unload (state '$LAST_STATE')")
st=$(state_now)
out=$(hc plugin unload "$SO" 2>&1 || true)
hypr_alive || problems+=("the nested Hyprland died")
[[ $out == ok ]] || problems+=("plugin unload said '$out'")
[[ -z $(listed) ]] || problems+=("still listed")
gone=$(hc omaspaces state 2>&1 || true)
[[ $gone == *"unknown request"* ]] || problems+=("hyprctl omaspaces still answers: '$gone'")
settled_diff unload || problems+=("$SHOT_NOTE")
grep -qxF "$ID $SIG" "$XDGR/state/omaspaces/clean-exit" 2> /dev/null || problems+=("no '$ID <instance>' line in clean-exit")
b0=$(lines "$STATE/binds.log")
keys alt+up; sleep 0.3
lua=$(tail -n +"$((b0 + 1))" "$STATE/binds.log" 2> /dev/null | grep -o 'omaspaces.toggle ok=[a-z]* handled=[a-z]*' | tail -n1)
[[ $lua == *"handled=false" ]] || problems+=("Alt+Up after the unload: '${lua:-no bind line}'")
clog_signal CONT
sleep 0.3
t0=$(mono); keys c; sleep 0.4
p=$(presses "$t0" "$(mono)")
[[ $p == "1 c" ]] || problems+=("a key after the unload reached conflog as '$p'")
h=$(held)
[[ -z $h ]] || problems+=("conflog still holds:$h")
if (( ${#problems[@]} == 0 )); then
  res unload-open PASS "unloaded while $st; Hyprland alive, unlisted, command gone, $SHOT_NOTE, clean-exit written, Lua toggle -> $lua, keys reach conflog"
else
  res unload-open FAIL "unloaded while $st: $(printf '%s; ' "${problems[@]}")"
fi

# ------------------------------------------------------------------ logs
problems=()
crash=$(ls "$XDGR"/cache/hyprland/hyprlandCrashReport*.txt 2> /dev/null || true)
[[ -z $crash ]] || problems+=("crash report(s): $crash")
errs=$(tail -n +"$((LOG0 + 1))" "$LOGS/hyprland.stdout.log" 2> /dev/null | sed 's/\x1b\[[0-9;]*m//g' | grep -aE '^(ERR|CRIT)' \
  | grep -avE 'setPointerFocus without a valid pointer|setKeyboardFocus without a valid keyboard capability|No keyboard on bound wl_keyboard|CConfigWatcher: got an event for wd' || true)
[[ -z $errs ]] || problems+=("nested log: $(head -n 5 <<< "$errs" | cut -c1-200 | tr '\n' ';')")
bad=$(awk '$2 == "fault" || $2 == "broken" || $2 == "watchdog"' "$TLOG" 2> /dev/null | head -n 3 | tr '\n' ';')
[[ -z $bad ]] || problems+=("timing log: $bad")
if (( ${#problems[@]} == 0 )); then
  res logs PASS "no crash report, no unexpected ERR/CRIT line, no fault/broken/watchdog event"
else
  res logs FAIL "$(printf '%s; ' "${problems[@]}")"
fi
exit 0
