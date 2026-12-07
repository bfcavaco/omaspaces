#!/usr/bin/env bash
# build.sh: compile Omaspaces native. Never loads anything. Prints the path of the .so.
#
#   native/build.sh                      -> ~/.local/lib/hyprland/omaspaces-native-<id>.so
#   OMASPACES_BUILD_DIR=/some/dir build.sh  -> /some/dir/omaspaces-native-<id>.so
#   OMASPACES_JOBS=N                     parallel compiler jobs (default: min(4, nproc))
#   OMASPACES_BUILD_SALT=text            (tests) also hashed into <id>: the same sources under
#                                        another id; 1-64 of A-Z a-z 0-9 . _ -. Unset or empty:
#                                        the id of the sources alone.
#
# <id> is the first 12 hex digits of a sha256 over the sources (names and contents), the
# flags, the Hyprland headers' version.h, the GNU build-id of /usr/bin/Hyprland and the
# installed versions of Hyprland and its libraries, so every change (also a same-version
# rebuild of Hyprland) gives a new file name. -z nodelete keeps an unloaded build mapped,
# and dlopen hands back an object that is still mapped under the same path without reading
# the file again: a changed build at an old path would run the old code. The same unchanged
# build can be loaded again from its path after an unload (PLUGIN_INIT builds a fresh state;
# T9 checks it).
#
# Objects go to $HOME/.cache/omaspaces-native/obj (never into the repository); a source
# file is recompiled only when it, a header of ours, the flags or Hyprland change.
# symgate.sh runs on every build: a plugin with private copies of Hyprland's globals fails.
set -euo pipefail

SRC="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
LIB="${OMASPACES_BUILD_DIR:-$HOME/.local/lib/hyprland}"
CACHE="$HOME/.cache/omaspaces-native"
OBJ="$CACHE/obj"
HYPRLAND_BIN=/usr/bin/Hyprland
VERSION_H=/usr/include/hyprland/src/version.h
PKGS="pixman-1 libdrm hyprland pangocairo libinput libudev wayland-server xkbcommon aquamarine hyprutils hyprlang hyprgraphics"

# No visibility flags (F20): with -fvisibility=hidden the plugin's references to Hyprland's
# singletons would bind to private, zero-initialised copies. Our own symbols are hidden by
# the namespace attribute instead (src/common.hpp).
CXXFLAGS="-fPIC -std=c++26 -O2 -DWLR_USE_UNSTABLE -fno-gnu-unique -Wall -Wextra"
LDFLAGS="-shared -fPIC -std=c++26 -O2 -fno-gnu-unique -Wl,-z,now -Wl,-z,nodelete"

die() { echo "build.sh: ERROR: $*" >&2; exit 1; }
for t in g++ pkg-config readelf nm sha256sum pacman install; do
  command -v "$t" > /dev/null || die "$t not found"
done
[[ -r $VERSION_H ]] || die "$VERSION_H missing (install the hyprland headers)"
SALT="${OMASPACES_BUILD_SALT:-}"
[[ -z $SALT || $SALT =~ ^[A-Za-z0-9._-]{1,64}$ ]] || die "bad OMASPACES_BUILD_SALT '$SALT' (1-64 of A-Z a-z 0-9 . _ -)"

# Hyprland's headers are system headers for us: their warnings are not ours.
INCLUDES=$(pkg-config --cflags $PKGS | tr ' ' '\n' | sed -n 's/^-I/-isystem /p' | tr '\n' ' ')
DEFINES=$(pkg-config --cflags $PKGS | tr ' ' '\n' | grep -v '^-I' | grep -v '^$' | tr '\n' ' ' || true)

bid() { readelf -n "$1" | sed -n 's/.*Build ID: //p'; }
mapfile -t SOURCES < <(cd "$SRC/src" && ls -1 | LC_ALL=C sort)
[[ ${#SOURCES[@]} -gt 0 ]] || die "no sources in $SRC/src"

ENV_HASH=$({ cat "$VERSION_H"; bid "$HYPRLAND_BIN"
             pacman -Q hyprland hyprutils aquamarine hyprlang hyprgraphics hyprcursor
             echo "$CXXFLAGS $INCLUDES $DEFINES"; echo "$LDFLAGS"; } | sha256sum | cut -c1-64)
HDR_HASH=$(cd "$SRC/src" && for f in "${SOURCES[@]}"; do [[ $f == *.hpp ]] && { echo "== $f"; cat "$f"; }; done | sha256sum | cut -c1-64)
# Without a salt the hashed text is exactly that of the builds before the knob existed.
id=$({ echo "$ENV_HASH"; if [[ -n $SALT ]]; then echo "== salt $SALT"; fi
       cd "$SRC/src" && for f in "${SOURCES[@]}"; do echo "== $f"; cat "$f"; done; } | sha256sum | cut -c1-12)
out="$LIB/omaspaces-native-$id.so"

if [[ -f $out ]]; then
  "$SRC/symgate.sh" "$out" >&2
  echo "$out"
  exit 0
fi

mkdir -p "$LIB" "$OBJ"
jobs=${OMASPACES_JOBS:-$(( $(nproc) < 4 ? $(nproc) : 4 ))}
[[ $jobs =~ ^[1-9][0-9]?$ ]] || die "bad OMASPACES_JOBS '$jobs'"

# One object per source; its name is a hash of everything that can change it.
objs=(); todo=()
for f in "${SOURCES[@]}"; do
  [[ $f == *.cpp ]] || continue
  extra=""
  [[ $f == main.cpp ]] && extra="-DOMASPACES_BUILD_ID=\"$id\""
  key=$({ echo "$ENV_HASH $HDR_HASH $extra"; cat "$SRC/src/$f"; } | sha256sum | cut -c1-24)
  o="$OBJ/${f%.cpp}-$key.o"
  objs+=("$o")
  [[ -f $o ]] || todo+=("$f|$o|$extra")
done

compile_one() {  # "file|object|extra"
  local f o extra
  IFS='|' read -r f o extra <<< "$1"
  # shellcheck disable=SC2086
  if nice -n 10 g++ $CXXFLAGS $DEFINES $INCLUDES $extra -c "$SRC/src/$f" -o "$o.tmp.$$"; then
    mv -f "$o.tmp.$$" "$o"
  else
    rm -f "$o.tmp.$$"; echo "build.sh: compiling $f failed" >&2; return 1
  fi
}
export -f compile_one
export SRC CXXFLAGS DEFINES INCLUDES
if [[ ${#todo[@]} -gt 0 ]]; then
  echo "build.sh: compiling ${#todo[@]} file(s) with $jobs job(s)" >&2
  printf '%s\0' "${todo[@]}" | xargs -0 -n1 -P "$jobs" bash -c 'compile_one "$1"' _ || die "compilation failed"
fi

tmp=$(mktemp --tmpdir="$CACHE" omaspaces-native-XXXXXX.so)
trap 'rm -f "$tmp"' EXIT
# shellcheck disable=SC2086
nice -n 10 g++ $LDFLAGS "${objs[@]}" -o "$tmp" || die "link failed"
"$SRC/symgate.sh" "$tmp" >&2 || die "symgate failed: the build is not installed"
install -m 755 "$tmp" "$out"

# Keep the two newest builds in the output folder, and objects younger than 14 days.
ls -1t "$LIB"/omaspaces-native-*.so 2>/dev/null | tail -n +3 | xargs -r rm -f --
find "$OBJ" -maxdepth 1 -name '*.o' -mtime +14 -delete 2>/dev/null || true
echo "$out"
