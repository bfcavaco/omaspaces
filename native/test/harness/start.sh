#!/usr/bin/env bash
# Start a nested test world: headless sway host + nested Hyprland with N
# headless 2560x1440 outputs (default 2, max 3). Prints the signature/socket.
#   usage: [HARNESS_INSTANCE=name] [HARNESS_EXTRA=/path/extra.lua] [HARNESS_NO_KEEPER=1] start.sh [N_OUTPUTS]
# The instance lives in $HOME/.cache/omaspaces-harness/<name>/; its conf/ is a
# fresh copy of this folder's conf/ (plus HARNESS_EXTRA as conf/extra.lua).
# It ends by starting a keyboard keeper (vkbd --idle), unless HARNESS_NO_KEEPER=1.
set -euo pipefail
source "$(dirname "$(readlink -f "$0")")/lib.sh"

NOUT="${1:-2}"
[[ $NOUT =~ ^[1-3]$ ]] || die "N_OUTPUTS must be 1, 2 or 3"

if pid=$(read_state hypr.pid) && pid_is "$pid" "$HYPR_CONF"; then
  die "this harness instance's Hyprland is already running (pid $pid): run stop.sh first"
fi
if pid=$(read_state sway.pid) && pid_is "$pid" "$SWAY_CONF"; then
  die "this harness instance's sway host is already running (pid $pid): run stop.sh first"
fi
if pid=$(read_state proxy.pid) && pid_is "$pid" "$PROXY_SOCK"; then
  die "this harness instance's wire proxy is already running (pid $pid): run stop.sh first"
fi
if [[ -n ${HARNESS_EXTRA:-} ]]; then
  [[ -f $HARNESS_EXTRA && -r $HARNESS_EXTRA ]] || die "HARNESS_EXTRA '$HARNESS_EXTRA' is not a readable file"
fi

mkdir -p "$H"
rm -rf "$STATE" "$HOSTRUN" "$CONF"
mkdir -p "$STATE/clients" "$LOGS" "$OUT" "$CONF" "$XDGR"/{config,data,state,cache,client-state,client-cache}
mkdir -m 700 "$HOSTRUN"
: > "$LOGS/stub-calls.log"
cp "$HARNESS_SRC/conf/hyprland.lua" "$HARNESS_SRC/conf/sway-host.conf" "$HARNESS_SRC/conf/extra.lua.example" "$CONF/"
[[ -n ${HARNESS_EXTRA:-} ]] && cp "$HARNESS_EXTRA" "$CONF/extra.lua"

# 1. Remember every instance that exists BEFORE we start: the live session and
#    any other harness instance. The guards in lib.sh refuse to touch them.
#    Read-only (lock files only).
for lock in "$RUNTIME"/hypr/*/hyprland.lock; do
  [[ -e $lock ]] && basename "$(dirname "$lock")"
done > "$STATE/live.sigs"
[[ -n ${HYPRLAND_INSTANCE_SIGNATURE:-} ]] && echo "$HYPRLAND_INSTANCE_SIGNATURE" >> "$STATE/live.sigs"
echo "__no_live_instance__" >> "$STATE/live.sigs"   # never empty
note "existing instance(s), never touched: $(grep -v __ "$STATE/live.sigs" | sort -u | tr '\n' ' ')"

# A process just started through setsid/env can read as an empty command line while it is in
# the middle of an exec: only a second failed check, 0.3 s later, means it died.
started_alive() {  # PID NEEDLE
  pid_is "$1" "$2" && return 0
  sleep 0.3
  pid_is "$1" "$2"
}

# 2. Headless sway host (private runtime dir, GPU render node, no seat).
setsid env -i "${SWAY_ENV[@]}" sway -c "$SWAY_CONF" > "$LOGS/sway.log" 2>&1 < /dev/null &
SWAY_PID=$!
echo "$SWAY_PID" > "$STATE/sway.pid"
host_wl=""
for _ in $(seq 100); do
  host_wl=$(find "$HOSTRUN" -maxdepth 1 -type s -name 'wayland-*' -printf '%f\n' 2>/dev/null | head -n1)
  [[ -n $host_wl ]] && break
  started_alive "$SWAY_PID" "$SWAY_CONF" || die "sway host died, see $LOGS/sway.log"
  sleep 0.1
done
[[ -n $host_wl ]] || die "sway host socket did not appear, see $LOGS/sway.log"
echo "$HOSTRUN/$host_wl" > "$STATE/host_wl"
note "sway host pid $SWAY_PID, socket $HOSTRUN/$host_wl"

# 2b. Version-clamping wire proxy in front of sway (see tools/wlproxy.py).
setsid env -i "${BASE_ENV[@]}" python3 -I "$TOOLS_SRC/wlproxy.py" "$PROXY_SOCK" "$HOSTRUN/$host_wl" "$LOGS/wlproxy.log" \
  > "$LOGS/wlproxy.stderr.log" 2>&1 < /dev/null &
PROXY_PID=$!
echo "$PROXY_PID" > "$STATE/proxy.pid"
for _ in $(seq 50); do [[ -S $PROXY_SOCK ]] && break; sleep 0.1; done
[[ -S $PROXY_SOCK ]] || die "wire proxy did not start, see $LOGS/wlproxy.stderr.log"

# 3. Nested Hyprland on the sway host (through the proxy). stop.sh cleans only
#    the runtime dir of this Hyprland (recorded signature, or a lock naming its
#    pid if it crashed before the signature was recorded).
date +%s > "$STATE/start.epoch"
hypr_env "$PROXY_SOCK"
setsid env -i "${HYPR_ENV[@]}" Hyprland --config "$HYPR_CONF" > "$LOGS/hyprland.stdout.log" 2>&1 < /dev/null &
HYPR_PID=$!
echo "$HYPR_PID" > "$STATE/hypr.pid"
sig=""
for _ in $(seq 150); do
  for lock in "$RUNTIME"/hypr/*/hyprland.lock; do
    [[ -r $lock && $(head -n1 "$lock" 2>/dev/null) == "$HYPR_PID" ]] || continue
    sig=$(basename "$(dirname "$lock")")
    wl=$(sed -n 2p "$lock")
  done
  [[ -n $sig && -S $RUNTIME/hypr/$sig/.socket.sock && -n ${wl:-} ]] && break
  started_alive "$HYPR_PID" "$HYPR_CONF" || die "nested Hyprland died, see $LOGS/hyprland.stdout.log"
  sleep 0.1
done
[[ -n $sig ]] || die "nested Hyprland did not register an instance, see $LOGS/hyprland.stdout.log"
echo "$sig" > "$STATE/sig"
echo "$wl" > "$STATE/wl_socket"
nested_sig > /dev/null   # run every guard once now
note "nested Hyprland pid $HYPR_PID, signature $sig, WAYLAND_DISPLAY=$wl"

# 4. Headless outputs, laid out by the monitor rules in conf/hyprland.lua.
for _ in $(seq 50); do hctl -j monitors > /dev/null 2>&1 && break; sleep 0.1; done
for i in $(seq "$NOUT"); do
  hctl output create headless "NESTED-$i" > /dev/null
done
for _ in $(seq 50); do
  n=$(hctl -j monitors | python3 -c 'import json,sys; print(sum(1 for m in json.load(sys.stdin) if m["name"].startswith("NESTED-")))')
  [[ $n == "$NOUT" ]] && break
  sleep 0.1
done
hctl -j monitors | python3 -I "$TOOLS_SRC/fmt_monitors.py"

# 5. A keyboard that stays, like a real one (../tools/vkbd --idle, client "keeper-kbd"): the
#    nested seat has the keyboard capability only while a virtual keyboard exists, so without
#    it clients have no keyboard until the first injected key and can miss that key (pitfall
#    15). HARNESS_NO_KEEPER=1 skips it (smoke.sh and t9_load.sh start their own). A failure is
#    only noted. No pointer keeper: see the README.
if [[ ${HARNESS_NO_KEEPER:-0} != 1 ]]; then
  if tb=$("$HARNESS_SRC/../tools/build.sh" vkbd 2>> "$LOGS/keeper-build.log" | tail -n1) && [[ -x $tb/vkbd ]]; then
    "$HARNESS_SRC/run-client.sh" keeper-kbd "$tb/vkbd" --idle --log "$LOGS/keeper-kbd.log" > /dev/null 2>&1 \
      || note "the keyboard keeper did not start (see $LOGS/client-keeper-kbd.log)"
  else
    note "building vkbd failed (see $LOGS/keeper-build.log): no keyboard keeper"
  fi
fi
echo "INSTANCE=$INSTANCE"
echo "HARNESS_DIR=$H"
echo "SIG=$sig"
echo "WAYLAND_DISPLAY=$wl"
