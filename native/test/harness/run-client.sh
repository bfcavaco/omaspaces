#!/usr/bin/env bash
# Run a Wayland client INSIDE the nested Hyprland (never on the live desktop).
#   run-client.sh NAME CMD [ARGS...]   background, output in logs/client-NAME.log,
#                                      stopped by stop.sh (or: kill $(cat state/clients/NAME.pid))
#   run-client.sh -f CMD [ARGS...]     foreground (one-shot tools: wtype, grim, wl-paste...)
# Environment: env -i + WAYLAND_DISPLAY=<nested socket>, no DISPLAY (no X11
# fallback to the live Xwayland), dead D-Bus address (no single-instance
# hand-off to apps running on the live desktop), stub systemctl/uwsm in PATH.
# Prefer apps without D-Bus single-instance behaviour (foot, mpv); for ghostty
# pass --gtk-single-instance=false.
set -euo pipefail
source "$(dirname "$(readlink -f "$0")")/lib.sh"
client_env

[[ $# -ge 1 ]] || die "usage: run-client.sh NAME CMD [ARGS...] | run-client.sh -f CMD [ARGS...]"
if [[ $1 == -f ]]; then
  shift
  exec env -i "${CLIENT_ENV[@]}" "$@"
fi
name="$1"; shift
[[ $name =~ ^[A-Za-z0-9._-]+$ ]] || die "bad client name '$name'"
[[ $# -ge 1 ]] || die "no command given for client $name"
if pid=$(read_state "clients/$name.pid") && pid_is "$pid" "$(cat "$STATE/clients/$name.cmd")"; then
  die "client $name already running (pid $pid)"
fi
setsid env -i "${CLIENT_ENV[@]}" "$@" > "$LOGS/client-$name.log" 2>&1 < /dev/null &
pid=$!
echo "$pid" > "$STATE/clients/$name.pid"
printf '%s' "$*" > "$STATE/clients/$name.cmd"   # identity check used by stop.sh
note "client $name: pid $pid: $*"
