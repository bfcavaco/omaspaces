#!/usr/bin/env bash
# Stop everything start.sh / run-client.sh started for THIS harness instance
# (HARNESS_INSTANCE, default "default"), clean its runtime files, and check
# the live instance is untouched. Other harness instances are left alone.
#   usage: [HARNESS_INSTANCE=name] stop.sh
set -uo pipefail
source "$(dirname "$(readlink -f "$0")")/lib.sh"

[[ -d $H ]] || { note "no instance dir $H: nothing to stop"; exit 0; }

wait_gone() {  # pid needle timeout_tenths
  for _ in $(seq "$3"); do pid_is "$1" "$2" || return 0; sleep 0.1; done
  return 1
}
term_verified() {  # pid needle label
  local pid="$1" needle="$2" label="$3"
  pid_is "$pid" "$needle" || return 0
  note "SIGTERM $label (pid $pid)"
  kill -TERM "$pid" 2>/dev/null
  wait_gone "$pid" "$needle" 50 && return 0
  note "SIGKILL $label (pid $pid)"
  kill -KILL "$pid" 2>/dev/null
  wait_gone "$pid" "$needle" 30
}

sig=$(read_state sig || true)
wl=$(read_state wl_socket || true)
hpid=$(read_state hypr.pid || true)
spid=$(read_state sway.pid || true)

# 1. Clients started by run-client.sh (identity: their recorded command line).
for f in "$STATE"/clients/*.pid; do
  [[ -e $f ]] || continue
  pid=$(cat "$f"); cmd=$(cat "${f%.pid}.cmd" 2>/dev/null || true)
  [[ -n $cmd ]] && term_verified "$pid" "$cmd" "client $(basename "${f%.pid}")"
  rm -f "$f"
done

# 1b. Anything else of ours whose environment carries THIS instance's nested
#     signature: processes spawned by the nested config/binds (exec_cmd),
#     clients that forked away from the pid run-client.sh recorded. The
#     signature is unique to this run (start time + random); live processes
#     and other harness instances carry their own.
if [[ $sig =~ ^[0-9a-f]{40}_[0-9]+_[0-9]+$ ]] && ! grep -qxF "$sig" "$STATE/live.sigs" 2>/dev/null \
   && [[ $sig != "${HYPRLAND_INSTANCE_SIGNATURE:-}" ]]; then
  for e in /proc/[0-9]*/environ; do
    p=${e#/proc/}; p=${p%/environ}
    [[ $p == "$$" || $p == "$PPID" || $p == "$hpid" ]] && continue
    [[ -O $e ]] || continue
    if { tr '\0' '\n' < "$e"; } 2>/dev/null | grep -qxF "HYPRLAND_INSTANCE_SIGNATURE=$sig"; then
      note "SIGTERM pid $p ($(cat "/proc/$p/comm" 2>/dev/null)): carries the nested signature"
      kill -TERM "$p" 2>/dev/null
    fi
  done
fi

# 2. Nested Hyprland: ask it to exit (guarded hyprctl), then signals.
if [[ -n $hpid ]] && pid_is "$hpid" "$HYPR_CONF"; then
  if [[ -n $sig ]] && nested_sig > /dev/null 2>&1; then
    note "asking nested Hyprland $sig to exit"
    hctl dispatch 'hl.dsp.exit()' > /dev/null 2>&1 || true
  fi
  wait_gone "$hpid" "$HYPR_CONF" 50 || term_verified "$hpid" "$HYPR_CONF" "nested Hyprland"
fi

# 3. Keep its log, then remove what it left in /run/user: only the runtime dir
#    of THIS instance's Hyprland (its recorded signature, or a lock file naming
#    its recorded pid when it crashed before the signature was recorded), only
#    if not live and its process is gone. Never another instance's.
if [[ -s $STATE/live.sigs ]] && ! pid_is "$hpid" "$HYPR_CONF"; then
  for d in "$RUNTIME"/hypr/*/; do
    s=$(basename "$d")
    [[ $s =~ ^[0-9a-f]{40}_[0-9]+_[0-9]+$ ]] || continue
    grep -qxF "$s" "$STATE/live.sigs" && continue
    [[ $s == "${HYPRLAND_INSTANCE_SIGNATURE:-}" ]] && continue
    lp=$(head -n1 "$d/hyprland.lock" 2>/dev/null || true)
    ours=0
    [[ -n $sig && $s == "$sig" ]] && ours=1
    [[ -n $hpid && $lp == "$hpid" ]] && ours=1
    (( ours )) || continue
    [[ -n $lp && -d /proc/$lp ]] && continue
    cp -f "$d/hyprland.log" "$LOGS/hyprland.$s.log" 2>/dev/null || true
    rm -rf -- "${RUNTIME:?}/hypr/$s"
    note "removed $RUNTIME/hypr/$s (log kept in $LOGS/hyprland.$s.log)"
  done
fi
if [[ $wl =~ ^wayland-[0-9]+$ ]]; then
  for live in $(cat "$STATE/live.sigs" 2>/dev/null); do
    [[ -r $RUNTIME/hypr/$live/hyprland.lock && $(sed -n 2p "$RUNTIME/hypr/$live/hyprland.lock") == "$wl" ]] && wl=""
  done
  if [[ -n $wl && -e $RUNTIME/$wl.lock ]] && flock -n "$RUNTIME/$wl.lock" true; then
    rm -f -- "$RUNTIME/$wl" "$RUNTIME/$wl.lock"   # stale: nobody holds its lock
    note "removed stale $RUNTIME/$wl"
  fi
fi

# 4. Wire proxy and sway host (identity: this instance's socket / config path).
ppid_=$(read_state proxy.pid || true)
[[ -n $ppid_ ]] && term_verified "$ppid_" "$PROXY_SOCK" "wire proxy"
[[ -n $spid ]] && term_verified "$spid" "$SWAY_CONF" "sway host"
rm -rf -- "${HOSTRUN:?}"

# 5. Report.
echo "--- stub calls (attempts to reach systemd/D-Bus/uwsm; should be empty):"
cat "$LOGS/stub-calls.log" 2>/dev/null
echo "--- hyprctl instances (read-only), should list only the live instance(s) and other running harness instances:"
hyprctl instances
left=$(pgrep -af -- "$H/" || true)
[[ -z $left ]] && echo "--- no process of harness instance '$INSTANCE' left" || { echo "--- STILL RUNNING:"; echo "$left"; }
crash=$(ls "$XDGR"/cache/hyprland/hyprlandCrashReport*.txt 2>/dev/null || true)
[[ -n $crash ]] && echo "--- CRASH REPORT(S): $crash"
rm -f "$STATE/sig" "$STATE/hypr.pid" "$STATE/sway.pid" "$STATE/proxy.pid" "$STATE/wl_socket"
exit 0
