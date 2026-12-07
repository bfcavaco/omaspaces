#!/usr/bin/env bash
# Builds the C test tools (layerclient, vkbd, lockclient, conflog, framecap,
# s2log, pixdiff) into $HOME/.cache/omaspaces-native/tools/ (override:
# OMASPACES_TOOLS_DIR), never into the repository. The Wayland client code is
# generated there, in gen/, by wayland-scanner from the protocol XML installed
# by wayland-protocols (xdg-shell, ext-session-lock-v1, pointer-constraints,
# relative-pointer, ext-image-capture-source, ext-image-copy-capture,
# ext-foreign-toplevel-list) and from proto/ here (wlr-layer-shell,
# virtual-keyboard: this system installs no XML for those two). pixdiff is a
# plain file tool: no Wayland, no common.c.
#
#   usage: build.sh [--force] [TOOL...]     default: all tools
#   prints the directory that holds the binaries
set -euo pipefail

SRC="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
OUT="${OMASPACES_TOOLS_DIR:-$HOME/.cache/omaspaces-native/tools}"
GEN="$OUT/gen"
die()  { echo "tools/build.sh: ERROR: $*" >&2; exit 1; }
note() { echo "tools/build.sh: $*" >&2; }

# Never write generated files or binaries into the repository.
repo="$(git -C "$SRC" rev-parse --show-toplevel 2>/dev/null || true)"
if [[ -n $repo ]]; then
  case "$(readlink -m "$OUT")/" in
    "$(readlink -m "$repo")"/*) die "refusing to build inside the repository ($OUT)" ;;
  esac
fi

force=0
tools=()
for a in "$@"; do
  case "$a" in
    --force) force=1 ;;
    layerclient|vkbd|lockclient|conflog|framecap|s2log|pixdiff) tools+=("$a") ;;
    *) die "unknown argument '$a' (tools: layerclient vkbd lockclient conflog framecap s2log pixdiff)" ;;
  esac
done
[[ ${#tools[@]} -gt 0 ]] || tools=(layerclient vkbd lockclient conflog framecap s2log pixdiff)

for t in wayland-scanner pkg-config gcc; do
  command -v "$t" > /dev/null || die "$t not found"
done
WP="$(pkg-config --variable=pkgdatadir wayland-protocols)" || die "wayland-protocols not installed"
declare -A XML=(
  [xdg-shell]="$WP/stable/xdg-shell/xdg-shell.xml"
  [ext-session-lock-v1]="$WP/staging/ext-session-lock/ext-session-lock-v1.xml"
  [wlr-layer-shell-unstable-v1]="$SRC/proto/wlr-layer-shell-unstable-v1.xml"
  [virtual-keyboard-unstable-v1]="$SRC/proto/virtual-keyboard-unstable-v1.xml"
  [pointer-constraints-unstable-v1]="$WP/unstable/pointer-constraints/pointer-constraints-unstable-v1.xml"
  [relative-pointer-unstable-v1]="$WP/unstable/relative-pointer/relative-pointer-unstable-v1.xml"
  [ext-image-capture-source-v1]="$WP/staging/ext-image-capture-source/ext-image-capture-source-v1.xml"
  [ext-image-copy-capture-v1]="$WP/staging/ext-image-copy-capture/ext-image-copy-capture-v1.xml"
  [ext-foreign-toplevel-list-v1]="$WP/staging/ext-foreign-toplevel-list/ext-foreign-toplevel-list-v1.xml"
)
declare -A PROTOS=(
  [layerclient]="wlr-layer-shell-unstable-v1 xdg-shell"
  [vkbd]="virtual-keyboard-unstable-v1"
  [lockclient]="ext-session-lock-v1"
  [conflog]="xdg-shell pointer-constraints-unstable-v1 relative-pointer-unstable-v1"
  # ext-image-capture-source-v1 refers to ext_foreign_toplevel_handle_v1 (toplevel sources)
  [framecap]="ext-image-capture-source-v1 ext-image-copy-capture-v1 ext-foreign-toplevel-list-v1"
  [s2log]=""
  [pixdiff]=""
)
declare -A LIBS=(
  [layerclient]="wayland-client"
  [vkbd]="wayland-client xkbcommon"
  [lockclient]="wayland-client xkbcommon"
  [conflog]="wayland-client xkbcommon"
  [framecap]="wayland-client"
  [s2log]="wayland-client"
  [pixdiff]=""
)
declare -A LDLIBS=(
  [layerclient]="-lm"
)

mkdir -p "$GEN"

gen() {  # name -> gen/<name>-client-protocol.h and gen/<name>-protocol.c
  local name="$1" xml="${XML[$1]}"
  local h="$GEN/$name-client-protocol.h" c="$GEN/$name-protocol.c"
  [[ -f $xml ]] || die "protocol XML not found: $xml"
  if [[ $force == 1 || ! $h -nt $xml || ! $c -nt $xml ]]; then
    wayland-scanner client-header "$xml" "$h.tmp.$$" && mv -f "$h.tmp.$$" "$h"
    wayland-scanner private-code "$xml" "$c.tmp.$$" && mv -f "$c.tmp.$$" "$c"
  fi
}

CFLAGS=(-std=gnu11 -O2 -g -pipe -Wall -Wextra -Wshadow -Wformat=2 -Wno-format-nonliteral
        -D_FORTIFY_SOURCE=2 -fstack-protector-strong -I"$GEN" -I"$SRC")

for tool in "${tools[@]}"; do
  if [[ $tool == pixdiff ]]; then
    srcs=("$SRC/$tool.c")
    deps=("$SRC/$tool.c" "$SRC/build.sh")
  else
    srcs=("$SRC/$tool.c" "$SRC/common.c")
    deps=("$SRC/$tool.c" "$SRC/common.c" "$SRC/common.h" "$SRC/build.sh")
  fi
  for p in ${PROTOS[$tool]}; do
    gen "$p"
    srcs+=("$GEN/$p-protocol.c")
    deps+=("${XML[$p]}")
  done
  bin="$OUT/$tool"
  if [[ $force == 0 && -x $bin ]]; then
    fresh=1
    for d in "${deps[@]}"; do [[ $bin -nt $d ]] || fresh=0; done
    [[ $fresh == 1 ]] && continue
  fi
  libs=()
  if [[ -n ${LIBS[$tool]} ]]; then
    # shellcheck disable=SC2086
    read -ra libs <<< "$(pkg-config --cflags --libs ${LIBS[$tool]})"
  fi
  # shellcheck disable=SC2086
  gcc "${CFLAGS[@]}" -o "$bin.tmp.$$" "${srcs[@]}" "${libs[@]}" ${LDLIBS[$tool]:-} \
    || { rm -f "$bin.tmp.$$"; die "building $tool failed"; }
  mv -f "$bin.tmp.$$" "$bin"
  note "built $bin"
done
echo "$OUT"
