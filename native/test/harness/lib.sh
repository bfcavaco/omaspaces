# Shared settings and SAFETY GUARDS of the nested-Hyprland harness.
# Source it from the other scripts; do not run it directly.
#
# Topology (nothing is shown on the live desktop):
#
#   sway (wlroots, WLR_BACKENDS=headless, GPU render node, private runtime dir $HOSTRUN)
#     └─ nested Hyprland 0.57.2 (aquamarine Wayland backend -> sway; its window
#        WAYLAND-1 is disabled) with headless outputs NESTED-1..N (2560x1440)
#          └─ clients (foot, mpv, ...) on the nested WAYLAND_DISPLAY
#
# The live Hyprland is never contacted except by read-only "hyprctl instances"
# and lock-file reads (to know which signatures must never be touched).
#
# Instances: HARNESS_INSTANCE=<name> (default "default") selects an instance.
# Everything an instance writes lives in $HOME/.cache/omaspaces-harness/<name>/
# (state, logs, out, run, xdg, and its own copy of conf/), so several instances
# can run side by side and each has a unique config path for the identity
# checks. This folder (the repository) is only read: scripts, conf templates,
# stubs and tool sources. Tool binaries (vptr) are built into
# $HOME/.cache/omaspaces-native/tools/.

HARNESS_SRC="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

die()  { echo "harness[${INSTANCE:-?}]: ERROR: $*" >&2; exit 1; }
note() { echo "harness[${INSTANCE:-?}]: $*" >&2; }

INSTANCE="${HARNESS_INSTANCE:-default}"
[[ $INSTANCE =~ ^[A-Za-z0-9._-]{1,32}$ && $INSTANCE != . && $INSTANCE != .. ]] \
  || die "bad HARNESS_INSTANCE '$INSTANCE' (1-32 of A-Z a-z 0-9 . _ -)"

HROOT="$HOME/.cache/omaspaces-harness"
H="$HROOT/$INSTANCE"                # instance dir; exported to every nested process as HARNESS_DIR
STATE="$H/state"
LOGS="$H/logs"
OUT="$H/out"
HOSTRUN="$H/run"                    # private XDG_RUNTIME_DIR of the sway host
XDGR="$H/xdg"                       # XDG config/data/state/cache of sway + nested Hyprland
CONF="$H/conf"                      # per-instance copy of $HARNESS_SRC/conf (made by start.sh)
STUBS="$HARNESS_SRC/stubs"          # logging no-op systemctl, dbus-update-activation-environment, uwsm...
TOOLS_SRC="$HARNESS_SRC/tools"      # tool sources and python helpers (run with python3 -I)
TOOLS_BIN="$HOME/.cache/omaspaces-native/tools"   # built tool binaries and generated protocol code
RUNTIME="/run/user/$(id -u)"        # the nested Hyprland's sockets must live here: a socket path
                                    # under the instance dir would exceed sun_path (108 bytes)
HYPR_CONF="$CONF/hyprland.lua"      # unique per instance: the identity checks look for it
SWAY_CONF="$CONF/sway-host.conf"
PROXY_SOCK="$HOSTRUN/hyprland-host"
RENDER_NODE="${RENDER_NODE:-/dev/dri/renderD128}"
DEAD_BUS="unix:path=$HOSTRUN/no-dbus-here"   # nobody listens there: no D-Bus for the nested world

# Environment shared by every process of the nested world. Started with
# "env -i", so nothing else leaks in from the live session (no DISPLAY, no
# NOTIFY_SOCKET, no UWSM_*, no MANAGERPID, no real D-Bus address).
BASE_ENV=(
  "HOME=$HOME" "USER=${USER:-$(id -un)}" "LOGNAME=${LOGNAME:-$(id -un)}"
  "LANG=${LANG:-C.UTF-8}"
  "PATH=$STUBS:/usr/local/bin:/usr/bin:/bin"
  "DBUS_SESSION_BUS_ADDRESS=$DEAD_BUS"
  # Never let aquamarine/wlroots open a seat or DRM master: only the seatd
  # backend is allowed and it points at a socket that does not exist, so
  # logind is never asked for session control.
  "LIBSEAT_BACKEND=seatd" "SEATD_SOCK=$HOSTRUN/no-seatd-here"
  "HARNESS_DIR=$H"
  "HARNESS_INSTANCE=$INSTANCE"
)

SWAY_ENV=(
  "${BASE_ENV[@]}"
  "XDG_RUNTIME_DIR=$HOSTRUN"
  "WLR_BACKENDS=headless" "WLR_HEADLESS_OUTPUTS=1" "WLR_LIBINPUT_NO_DEVICES=1"
  "WLR_RENDERER=gles2" "WLR_RENDER_DRM_DEVICE=$RENDER_NODE"
  "XDG_CONFIG_HOME=$XDGR/config" "XDG_DATA_HOME=$XDGR/data"
  "XDG_STATE_HOME=$XDGR/state" "XDG_CACHE_HOME=$XDGR/cache"
)

# $1 = absolute path of the sway host's Wayland socket
hypr_env() {
  HYPR_ENV=(
    "${BASE_ENV[@]}"
    "XDG_RUNTIME_DIR=$RUNTIME"
    "WAYLAND_DISPLAY=$1"
    # Verified in the 0.57.2 binary (CCompositor::startCompositor and
    # ::cleanEnvironment): NO_SD_VARS=1 skips "systemctl --user
    # import-environment", "start hyprland-session.target", and on exit
    # "stop graphical-session.target" + "unset-environment". The stubs in
    # PATH are a second line of defence and log any call.
    "HYPRLAND_NO_SD_VARS=1" "HYPRLAND_NO_SD_TARGET=1" "HYPRLAND_NO_SD_NOTIFY=1"
    "HYPRLAND_NO_RT=1"
    "XDG_CONFIG_HOME=$XDGR/config" "XDG_DATA_HOME=$XDGR/data"
    "XDG_STATE_HOME=$XDGR/state" "XDG_CACHE_HOME=$XDGR/cache"
    "XCURSOR_SIZE=24" "HYPRCURSOR_SIZE=24"
  )
}

read_state() { [[ -s "$STATE/$1" ]] && cat "$STATE/$1"; }

# pid is alive and its command line contains $2 (identity check before any kill)
pid_is() {
  local pid="$1" needle="$2" cmd
  [[ $pid =~ ^[0-9]+$ ]] || return 1
  # The process may exit between the check and the read: silence that race.
  cmd=$( { tr '\0' ' ' < "/proc/$pid/cmdline"; } 2>/dev/null ) || return 1
  [[ -n $cmd ]] && grep -qF -- "$needle" <<< "$cmd"
}

# Prints the nested instance signature, after checking EVERY time that it is
# the instance start.sh launched for THIS harness instance and not the live one
# (nor another harness instance: those were running before us and are in
# live.sigs, or have another pid / config path). Exits otherwise.
nested_sig() {
  local sig pid lockpid live
  sig=$(read_state sig) || die "no nested instance recorded (run start.sh first)"
  [[ $sig =~ ^[0-9a-f]{40}_[0-9]+_[0-9]+$ ]] || die "malformed signature '$sig'"
  [[ -s $STATE/live.sigs ]] || die "state/live.sigs missing: refusing to guess which instance is live"
  while read -r live; do
    [[ -n $live && $sig == "$live" ]] && die "REFUSING: $sig is the LIVE instance"
  done < "$STATE/live.sigs"
  [[ -n ${HYPRLAND_INSTANCE_SIGNATURE:-} && $sig == "$HYPRLAND_INSTANCE_SIGNATURE" ]] \
    && die "REFUSING: $sig is this shell's own (live) instance"
  pid=$(read_state hypr.pid) || die "no nested pid recorded"
  [[ -r $RUNTIME/hypr/$sig/hyprland.lock ]] || die "nested instance $sig is not running"
  lockpid=$(head -n1 "$RUNTIME/hypr/$sig/hyprland.lock")
  [[ $lockpid == "$pid" ]] || die "REFUSING: lock pid $lockpid != nested pid $pid"
  pid_is "$pid" "$HYPR_CONF" || die "REFUSING: pid $pid is not this harness instance's Hyprland"
  printf '%s\n' "$sig"
}

# hyprctl that can only reach the nested instance: explicit -i <sig> AND the
# env signature set to the same value.
hctl() {
  local sig
  sig=$(nested_sig) || exit 1
  HYPRLAND_INSTANCE_SIGNATURE="$sig" XDG_RUNTIME_DIR="$RUNTIME" hyprctl -i "$sig" "$@"
}

# Environment for clients of the nested compositor (foot, mpv, grim, wtype...).
client_env() {
  local sig wl
  sig=$(nested_sig) || exit 1
  wl=$(read_state wl_socket) || die "no nested wl socket recorded"
  [[ $wl =~ ^wayland-[0-9]+$ && -S $RUNTIME/$wl ]] || die "bad nested socket '$wl'"
  CLIENT_ENV=(
    "${BASE_ENV[@]}"
    "XDG_RUNTIME_DIR=$RUNTIME" "WAYLAND_DISPLAY=$wl"
    "HYPRLAND_INSTANCE_SIGNATURE=$sig"
    "XDG_SESSION_TYPE=wayland" "XDG_CURRENT_DESKTOP=Hyprland"
    "GDK_BACKEND=wayland" "QT_QPA_PLATFORM=wayland" "SDL_VIDEODRIVER=wayland"
    "CLUTTER_BACKEND=wayland" "MOZ_ENABLE_WAYLAND=1" "ELECTRON_OZONE_PLATFORM_HINT=wayland"
    "TERM=xterm-256color"
    # read-only use of the user's app configs (foot colours/fonts); caches
    # and state go to the instance dir
    "XDG_CONFIG_HOME=$HOME/.config" "XDG_DATA_HOME=$HOME/.local/share"
    "XDG_STATE_HOME=$XDGR/client-state" "XDG_CACHE_HOME=$XDGR/client-cache"
  )
}

# Builds tools/vptr (and its generated protocol code) into $TOOLS_BIN if it is
# missing or older than its sources. Never writes into the repository.
ensure_vptr() {
  local gen="$TOOLS_BIN/gen" xml="$TOOLS_SRC/proto/wlr-virtual-pointer-unstable-v1.xml"
  if [[ -x $TOOLS_BIN/vptr && $TOOLS_BIN/vptr -nt $TOOLS_SRC/vptr.c && $TOOLS_BIN/vptr -nt $xml ]]; then
    return 0
  fi
  mkdir -p "$gen"
  wayland-scanner client-header "$xml" "$gen/wlr-virtual-pointer-unstable-v1-client-protocol.h"
  wayland-scanner private-code "$xml" "$gen/wlr-virtual-pointer-unstable-v1-protocol.c"
  # shellcheck disable=SC2046
  gcc -O2 -Wall -o "$TOOLS_BIN/vptr.tmp" "$TOOLS_SRC/vptr.c" "$gen/wlr-virtual-pointer-unstable-v1-protocol.c" \
    -I"$gen" $(pkg-config --cflags --libs wayland-client) || die "building vptr failed"
  mv -f "$TOOLS_BIN/vptr.tmp" "$TOOLS_BIN/vptr"
  note "built $TOOLS_BIN/vptr"
}

# Builds tools/sceneclient (the scenes' wallpaper and popup/subsurface client) into $TOOLS_BIN,
# with its Wayland client code generated in $TOOLS_BIN/gen-scene. Never writes into the repository.
ensure_sceneclient() {
  local gen="$TOOLS_BIN/gen-scene" src="$TOOLS_SRC/sceneclient.c"
  local xdg ls="$HARNESS_SRC/../tools/proto/wlr-layer-shell-unstable-v1.xml"
  xdg="$(pkg-config --variable=pkgdatadir wayland-protocols)/stable/xdg-shell/xdg-shell.xml"
  [[ -r $xdg && -r $ls ]] || die "protocol XML missing ($xdg, $ls)"
  if [[ -x $TOOLS_BIN/sceneclient && $TOOLS_BIN/sceneclient -nt $src && $TOOLS_BIN/sceneclient -nt $ls ]]; then
    return 0
  fi
  mkdir -p "$gen"
  wayland-scanner client-header "$xdg" "$gen/xdg-shell-client-protocol.h"
  wayland-scanner private-code "$xdg" "$gen/xdg-shell-protocol.c"
  wayland-scanner client-header "$ls" "$gen/wlr-layer-shell-unstable-v1-client-protocol.h"
  wayland-scanner private-code "$ls" "$gen/wlr-layer-shell-unstable-v1-protocol.c"
  # shellcheck disable=SC2046
  gcc -O2 -Wall -Wextra -o "$TOOLS_BIN/sceneclient.tmp" "$src" "$gen/xdg-shell-protocol.c" "$gen/wlr-layer-shell-unstable-v1-protocol.c" \
    -I"$gen" $(pkg-config --cflags --libs wayland-client) || die "building sceneclient failed"
  mv -f "$TOOLS_BIN/sceneclient.tmp" "$TOOLS_BIN/sceneclient"
  note "built $TOOLS_BIN/sceneclient"
}
