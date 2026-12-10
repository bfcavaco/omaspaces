#!/usr/bin/env bash
# t9_load.sh: T9 of the design (11.2), build, load and recovery.
#
#   native/test/t9_load.sh [--fake] [--real] [--symgate] [--reloads N]
#     no part named: all three; N successive ids in the real part (default 20)
#
#   fake     load.sh and unload.sh in a fresh fake world per case: a fake HOME, XDG_STATE_HOME,
#            XDG_CACHE_HOME and XDG_RUNTIME_DIR (so the scripts' default paths are the ones
#            exercised), a fake /proc for the compositor (exe link and maps), a fixture
#            version.h, and fakes for hyprctl, notify-send, readelf, pkg-config, build.sh and
#            smoke.sh that log every call. No compositor is involved, and hyprctl and
#            notify-send on PATH are tripwires. Every branch of load.sh: the crash-loop guard
#            (clean exit, no report, a report naming us, one naming only titlebars, ours only in
#            the log tail, no backtrace, Hyprland and system frames only: once, for another id
#            and twice, an older report, two reports, a rerun, a bad session file), the kill
#            switch, each staleness gate, the build, the struck id, the smoke
#            test (fail, inconclusive, timeout, pass, once per id), one instance (already
#            listed, unknown path, replacement, an old build that stays), the load check, and
#            the plumbing (no instance, the lock, the ERR trap, log rotation, the trimmed state
#            files); and unload.sh.
#   real     load.sh and unload.sh against the nested harness instance "scripts" (or
#            $T9_HARNESS_INSTANCE) only: hyprctl is a wrapper around the harness's guarded
#            hctl.sh that refuses any other instance, notifications go to a log, and the smoke
#            test is a logging stand-in (smoke.sh starts its own harness instance; run it on
#            its own). The gates are the real ones
#            (/proc, readelf, pkg-config, version.h). A fresh load, an already listed build,
#            open and close, unload.sh, the same id again, version.h mismatches on a running
#            compositor, N successive ids (RSS, threads, fds), each build's own counts in
#            unload-counts (nothing left registered), black-box checks for a stale
#            listener, handler or grab after the last unload, a build whose PLUGIN_INIT
#            throws, and the crash-loop guard after a SIGKILL (strike) and a SIGTERM (clean
#            exit, no strike).
#   symgate  symgate.sh passes the build of the current tree and fails a test plugin built
#            with -fvisibility=hidden (and passes the same plugin built without it).
#
# The builds are of the current tree: build.sh into ~/.cache/omaspaces-native/t9/builds; for
# the successive ids, build.sh with OMASPACES_BUILD_SALT=t9-<n> (the same sources under another
# id), one output folder per id in ~/.cache/omaspaces-native/t9/ids.
# Work files and the summary: ~/.cache/omaspaces-native/t9/run (replaced at every run).
# T9_CACHE (a folder under ~/.cache) replaces ~/.cache/omaspaces-native/t9 and
# T9_HARNESS_INSTANCE the instance name (accept.sh: t9-tests and tests-t9).
# Exit status: 0 every case passed; 1 a case failed; 2 bad arguments or a missing tool.
set -uo pipefail

NATIVE="$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd)"
HS="$NATIVE/test/harness"
SELF="$(readlink -f "$0")"
REAL_HOME="${HOME:?}"
# T9_CACHE and T9_HARNESS_INSTANCE (environment) let a runner keep its own work folder and harness
# instance (accept.sh: ~/.cache/omaspaces-native/t9-tests and "tests-t9"), apart from other runs.
T9C="${T9_CACHE:-$REAL_HOME/.cache/omaspaces-native/t9}"
[[ $T9C == "$REAL_HOME/.cache/"* && $T9C != *..* ]] || { echo "t9_load.sh: T9_CACHE must be under $REAL_HOME/.cache" >&2; exit 2; }
W="$T9C/run"
PKGS="pixman-1 libdrm hyprland pangocairo libinput libudev wayland-server xkbcommon aquamarine hyprutils hyprlang hyprgraphics"

usage() { echo "usage: t9_load.sh [--fake] [--real] [--symgate] [--reloads N]" >&2; exit 2; }
DO_FAKE=0 DO_REAL=0 DO_SYM=0 NREL=20
while (( $# )); do
  case $1 in
    --fake) DO_FAKE=1 ;;
    --real) DO_REAL=1 ;;
    --symgate) DO_SYM=1 ;;
    --reloads) [[ ${2:-} =~ ^[0-9]+$ ]] && (( $2 >= 2 && $2 <= 99 )) || usage; NREL=$2; shift ;;
    *) usage ;;
  esac
  shift
done
(( DO_FAKE + DO_REAL + DO_SYM )) || { DO_FAKE=1; DO_REAL=1; DO_SYM=1; }
for t in jq flock timeout awk sed g++ pkg-config readelf nm python3 pgrep stat; do
  command -v "$t" > /dev/null || { echo "t9_load.sh: $t not found" >&2; exit 2; }
done

export HARNESS_INSTANCE=${T9_HARNESS_INSTANCE:-scripts}
[[ $HARNESS_INSTANCE =~ ^[a-z][a-z0-9-]{0,31}$ ]] || { echo "t9_load.sh: bad T9_HARNESS_INSTANCE" >&2; exit 2; }
unset HARNESS_EXTRA HARNESS_DIR OMASPACES_BUILD_SALT   # the main build is the tree's own id
# shellcheck source=harness/lib.sh
source "$HS/lib.sh"          # H, STATE, LOGS, OUT, XDGR, RUNTIME, HYPR_CONF, pid_is, read_state

rm -rf "$W"
mkdir -p "$W"/{bin,tripwire,fix,so,a,b/home,b/fake}
SUMMARY="$W/t9-summary.txt"
RES=() FAILS=0 STARTED=0
CASE="" PROB=() RC="" F="" ST=""

res() {  # name PASS|FAIL detail
  RES+=("$(printf '%-30s %s  %s' "$1" "$2" "$3")")
  [[ $2 == PASS ]] || FAILS=$((FAILS + 1))
  printf 't9: %s %s: %s\n' "$2" "$1" "$3"
}

# ------------------------------------------------------------------ fakes (all of them log)
for t in hyprctl notify-send; do   # first on PATH: a default that slipped through hits these
  printf '#!/usr/bin/env bash\necho "TRIPWIRE %s $*" >> %q\nexit 1\n' "$t" "$W/tripwire.log" > "$W/tripwire/$t"
done
cat > "$W/bin/fake-hyprctl" << 'EOF'
#!/usr/bin/env bash
# T9 fake hyprctl: the plugin list is $FAKE_DIR/plugins.json ({name, path, description});
# flags in $FAKE_DIR: refuse (a load is not listed), stuck (an unload leaves it listed),
# listfail (the list cannot be read). Every call is logged.
F=${FAKE_DIR:?}
echo "sig=${HYPRLAND_INSTANCE_SIGNATURE:-} $*" >> "$F/hyprctl.log"
if [[ ${HYPRLAND_INSTANCE_SIGNATURE:-} != "${FAKE_SIG:?}" ]]; then
  echo "WRONG-INSTANCE" >> "$F/hyprctl.log"; echo "Couldn't connect to the instance"; exit 1
fi
case "$*" in
  "-j version")
    printf '{"version":"0.57.2","abiHash":"%s"}\n' "$(cat "$F/abi")" ;;
  "-j plugin list")
    if [[ -e $F/listfail ]]; then echo "Couldn't read from the socket"; exit 1; fi
    jq -c '[.[] | {name, author: "bfcavaco", handle: "0x5555", version: "0.1.0", description}]' "$F/plugins.json" ;;
  "plugin load "*)
    p=${3-}
    cat "${FAKE_ST:?}/session" > "$F/session-at-load" 2> /dev/null || echo "(none)" > "$F/session-at-load"
    if [[ -e $F/refuse ]]; then echo "Plugin $p could not be loaded: plugin crashed/threw in main: [omaspaces] test"; exit 0; fi
    if jq -e --arg p "$p" 'any(.[]; .path == $p)' "$F/plugins.json" > /dev/null; then echo "Cannot load a plugin twice!"; exit 0; fi
    id=$(basename "$p" | sed -n 's/^omaspaces-native-\([0-9a-f]\{12\}\)\.so$/\1/p')
    jq --arg p "$p" --arg d "Omaspaces native: live workspace overview, build ${id:-?}" \
      '. + [{name: "omaspaces-native", path: $p, description: $d}]' "$F/plugins.json" > "$F/plugins.tmp"
    mv -f "$F/plugins.tmp" "$F/plugins.json"
    echo ok ;;
  "plugin unload "*)
    p=${3-}
    jq -e --arg p "$p" 'any(.[]; .path == $p)' "$F/plugins.json" > /dev/null || { echo "plugin not loaded"; exit 0; }
    if [[ -e $F/stuck ]]; then echo ok; exit 0; fi
    jq --arg p "$p" 'map(select(.path != $p))' "$F/plugins.json" > "$F/plugins.tmp"
    mv -f "$F/plugins.tmp" "$F/plugins.json"
    echo ok ;;
  *) echo "UNEXPECTED $*" >> "$F/hyprctl.log"; echo "unknown request"; exit 1 ;;
esac
EOF
cat > "$W/bin/fake-notify" << 'EOF'
#!/usr/bin/env bash
# T9 fake notify-send: one "<urgency>|<app>|<summary>|<body>" line per call.
u="" app="" pos=()
while (( $# )); do
  case $1 in -u) u=$2; shift 2 ;; -a) app=$2; shift 2 ;; *) pos+=("$1"); shift ;; esac
done
printf '%s|%s|%s|%s\n' "$u" "$app" "${pos[0]:-}" "${pos[1]:-}" >> "${FAKE_DIR:?}/notify.log"
EOF
cat > "$W/bin/fake-readelf" << 'EOF'
#!/usr/bin/env bash
# T9 fake readelf -n FILE: the build-ids of the fake world's running and installed compositor.
f=${!#}
case $f in
  "${FAKE_PROC:?}"/*/exe) b=${FAKE_BID_RUN-} ;;
  "${FAKE_HYPRLAND_BIN:?}") b=${FAKE_BID_INST-} ;;
  *) echo "fake-readelf: unexpected $*" >> "${FAKE_DIR:?}/unexpected.log"; exit 1 ;;
esac
if [[ -z $b ]]; then echo "readelf: Error: '$f': No such file" >&2; exit 1; fi
printf '\nDisplaying notes found in: .note.gnu.build-id\n  Owner                Data size \tDescription\n  GNU                  0x00000014\tNT_GNU_BUILD_ID (unique build ID bitstring)\n    Build ID: %s\n' "$b"
EOF
cat > "$W/bin/fake-pkg-config" << 'EOF'
#!/usr/bin/env bash
# T9 fake pkg-config --modversion NAME: $FAKE_PC_<NAME>.
n=${!#}; v="FAKE_PC_$n"; v=${!v-}
[[ $1 == --modversion && -n $v ]] || { echo "Package $n was not found in the pkg-config search path." >&2; exit 1; }
echo "$v"
EOF
cat > "$W/bin/fake-build" << 'EOF'
#!/usr/bin/env bash
# T9 fake build.sh: talks on stderr like build.sh and prints $FAKE_SO last.
echo "build $*" >> "${FAKE_DIR:?}/build.log"
echo "build.sh: (fake) compiling 1 file(s)" >&2
if [[ ${FAKE_BUILD_FAIL:-0} == 1 ]]; then echo "build.sh: ERROR: compilation failed" >&2; exit 1; fi
echo "${FAKE_SO:?}"
EOF
cat > "$W/bin/fake-smoke" << 'EOF'
#!/usr/bin/env bash
# T9 stand-in for test/smoke.sh: logs its argument, sleeps $FAKE_SMOKE_SLEEP, exits $FAKE_SMOKE_RC.
echo "smoke $* instance=${OMASPACES_SMOKE_INSTANCE:-}" >> "${FAKE_DIR:?}/smoke.log"
if [[ -n ${FAKE_SMOKE_TOUCH:-} ]]; then touch "$FAKE_SMOKE_TOUCH"; fi
if [[ -n ${FAKE_SMOKE_SLEEP:-} ]]; then sleep "$FAKE_SMOKE_SLEEP"; fi
exit "${FAKE_SMOKE_RC:-0}"
EOF
cat > "$W/bin/fake-stop" << 'EOF'
#!/usr/bin/env bash
# T9 stand-in for the harness's stop.sh: logs which instance it was asked to stop.
echo "stop instance=${HARNESS_INSTANCE:-}" >> "${FAKE_DIR:?}/stop.log"
EOF
cat > "$W/bin/t9-build" << 'EOF'
#!/usr/bin/env bash
# T9 real part: the build step prints the prebuilt $T9_NEXT_SO.
echo "build $*" >> "${FAKE_DIR:?}/build.log"
echo "${T9_NEXT_SO:?}"
EOF
cat > "$W/bin/t9-hctl" << 'EOF'
#!/usr/bin/env bash
# T9 real part: hyprctl for load.sh and unload.sh = the harness's guarded hctl.sh of instance
# $T9_INSTANCE, and only when the scripts aim at that instance's recorded signature.
want=$(cat "${T9_STATE:?}/sig" 2> /dev/null || true)
echo "sig=${HYPRLAND_INSTANCE_SIGNATURE:-} $*" >> "${FAKE_DIR:?}/hyprctl.log"
if [[ -z $want || ${HYPRLAND_INSTANCE_SIGNATURE:-} != "$want" ]]; then
  echo "WRONG-INSTANCE (nested: ${want:-none})" >> "$FAKE_DIR/hyprctl.log"
  echo "t9-hctl: refusing instance '${HYPRLAND_INSTANCE_SIGNATURE:-}'"; exit 1
fi
exec env -u HYPRLAND_INSTANCE_SIGNATURE HOME="${T9_REAL_HOME:?}" PATH=/usr/local/bin:/usr/bin:/bin \
  HARNESS_INSTANCE="${T9_INSTANCE:?}" timeout 10 "${T9_HS:?}/hctl.sh" "$@"
EOF
chmod +x "$W"/bin/* "$W"/tripwire/*

# ------------------------------------------------------------------ checks shared by the cases
bad() { PROB+=("$*"); }
want_rc() { [[ $RC == "$1" ]] || bad "exit $RC, want $1"; }
want_note() {  # urgency text: a notification with that urgency whose line contains text
  awk -F'|' -v u="$1" -v s="$2" '$1 == u && $2 == "Omaspaces" && index($0, s) { f = 1 } END { exit !f }' "$F/notify.log" 2> /dev/null \
    || bad "no $1 notification with '$2'"
}
want_no_note_text() { ! grep -qF -- "$1" "$F/notify.log" 2> /dev/null || bad "a notification mentions '$1'"; }
want_no_notes() { [[ ! -s $F/notify.log ]] || bad "unexpected notification: $(head -n1 "$F/notify.log")"; }
want_calls() {  # log pattern count: lines of $F/<log>.log containing pattern
  local n; n=$(grep -cF -- "$2" "$F/$1.log" 2> /dev/null); n=${n:-0}
  [[ $n == "$3" ]] || bad "$1 '$2' seen $n times, want $3"
}
no_load() { want_calls hyprctl "plugin load" 0; }
struck() { grep -qxF "$1" "$ST/strikes" 2> /dev/null; }
want_strike() { struck "$1" || bad "$1 not struck"; }
want_no_strike() { ! struck "$1" || bad "$1 struck"; }
want_log() { grep -qF -- "$1" "$ST/load.log" 2> /dev/null || bad "load.log lacks '$1'"; }
want_file() {  # file glob: the whole content matches the glob
  local c; c=$(cat "$1" 2> /dev/null || echo "(missing)")
  # shellcheck disable=SC2053
  [[ $c == $2 ]] || bad "$(basename "$1") is '${c:0:140}', want '$2'"
}
want_absent() { [[ ! -e $1 ]] || bad "$(basename "$1") exists: '$(head -c 120 "$1" 2> /dev/null)'"; }
done_case() {  # [detail for a pass]
  local d=""
  if [[ -s $W/tripwire.log ]]; then bad "tripwire: $(head -n1 "$W/tripwire.log")"; fi
  if grep -qE 'WRONG-INSTANCE|UNEXPECTED' "$F/hyprctl.log" 2> /dev/null; then bad "hyprctl: $(grep -m1 -E 'WRONG-INSTANCE|UNEXPECTED' "$F/hyprctl.log")"; fi
  if [[ -s $F/unexpected.log ]]; then bad "$(head -n1 "$F/unexpected.log")"; fi
  [[ -n $RC ]] && d="exit $RC"
  if [[ -s $F/notify.log ]]; then d+="; notes: $(cut -d'|' -f1,4 "$F/notify.log" | cut -c1-150 | tr '\n' ';')"; fi
  [[ -n ${1:-} ]] && d="$1; $d"
  if (( ${#PROB[@]} )); then
    res "T9.$CASE" FAIL "$(IFS=';'; echo "${PROB[*]}") [$d]"
  else
    res "T9.$CASE" PASS "$d"
  fi
}

# ------------------------------------------------------------------ part 1: fake worlds
FSIG=0123456789abcdef0123456789abcdef01234567_1796600000_1   # "this" session
PSIG=0123456789abcdef0123456789abcdef01234567_1796500000_7   # the previous one
FPID=4242
FBID=02440d05d5bad66693bd6b3e05147d3891db81e3
FABI=11cbc6c577b84ffb1edf4df3fc5b6128c3ae6947_aq_0.16_hu_0.14_hg_0.7_hc_0.1_hlg_0.6
ID1=aaaaaaaaaaa1 ID2=bbbbbbbbbbb2 IDOLD=ccccccccccc3
SO1="$W/so/omaspaces-native-$ID1.so" SO2="$W/so/omaspaces-native-$ID2.so" SOOLD="$W/so/omaspaces-native-$IDOLD.so"
FIX="$W/fix"
NOW=$(date +%s)

fixtures() {
  : > "$SO1"; : > "$SO2"; : > "$SOOLD"; : > "$FIX/Hyprland"
  cat > "$FIX/version.h" << 'EOF'
#pragma once
#define GIT_COMMIT_HASH    "11cbc6c577b84ffb1edf4df3fc5b6128c3ae6947"
#define GIT_BRANCH         "v0.57.2"
#define GIT_TAG            "v0.57.2"

#define AQUAMARINE_VERSION "0.16.0"
// clang-format off
#define AQUAMARINE_VERSION_MAJOR 0
#define AQUAMARINE_VERSION_MINOR 16
#define AQUAMARINE_VERSION_PATCH 0
// clang-format on
#define HYPRLANG_VERSION     "0.6.8"
#define HYPRUTILS_VERSION    "0.14.4"
#define HYPRCURSOR_VERSION   "0.1.14"
#define HYPRGRAPHICS_VERSION "0.7.0"
EOF
  sed 's/^#define AQUAMARINE_VERSION "0.16.0"/#define AQUAMARINE_VERSION "0.16.1"/' "$FIX/version.h" > "$FIX/version-aq-patch.h"
}
fake_maps() {  # [aquamarine version] [library marked (deleted)] [extra mapped file]
  local aq=${1:-0.16.0} del=${2:-} l n=0 tail
  printf '55d000000000-55d000100000 r-xp 00000000 00:1f 1001                       %s\n' "$FIX/Hyprland"
  for l in "libaquamarine.so.$aq" libhyprutils.so.0.14.4 libhyprgraphics.so.0.7.0 libhyprlang.so.0.6.8 libhyprcursor.so.0.1.14 libc.so.6; do
    n=$((n + 1)); tail=""
    [[ -n $del && $l == "$del"* ]] && tail=" (deleted)"
    printf '7f00000%02d000-7f00000%02d800 r-xp 00000000 00:1f %d                       /usr/lib/%s%s\n' "$n" "$n" $((2000 + n)) "$l" "$tail"
  done
  if [[ -n ${3:-} ]]; then printf '7f0000090000-7f0000098000 r-xp 00000000 00:1f 3001                       %s\n' "$3"; fi
}
world() {  # name: a fresh fake world for one case
  CASE=$1 C="$W/a/$1" PROB=() RC=""
  ST="$C/home/.local/state/omaspaces" CR="$C/home/.cache/hyprland" F="$C/fake" P="$C/proc"
  mkdir -p "$ST" "$CR" "$F" "$P/$FPID" "$P/sys/kernel/random" "$C/run/hypr/$FSIG"
  printf '%s\nwayland-1\n' "$FPID" > "$C/run/hypr/$FSIG/hyprland.lock"
  ln -s "$FIX/Hyprland" "$P/$FPID/exe"
  fake_maps > "$P/$FPID/maps"
  echo 6c0ffee0-0000-4000-8000-000000000001 > "$P/sys/kernel/random/boot_id"
  echo '[]' > "$F/plugins.json"
  echo "$FABI" > "$F/abi"
  : > "$F/hyprctl.log"; : > "$F/notify.log"; : > "$W/tripwire.log"
}
run() {  # SCRIPT [VAR=value]...: native/SCRIPT in the case's fake world; sets RC
  local script=$1; shift
  env -i HOME="$C/home" XDG_STATE_HOME="$C/home/.local/state" XDG_CACHE_HOME="$C/home/.cache" \
    XDG_RUNTIME_DIR="$C/run" PATH="$W/tripwire:/usr/bin:/bin" LANG=C.UTF-8 \
    DBUS_SESSION_BUS_ADDRESS="unix:path=$W/no-bus-here" HYPRLAND_INSTANCE_SIGNATURE="$FSIG" \
    OMASPACES_PROC="$P" OMASPACES_HYPRLAND_BIN="$FIX/Hyprland" OMASPACES_VERSION_H="$FIX/version.h" \
    OMASPACES_HYPRCTL="$W/bin/fake-hyprctl" OMASPACES_NOTIFY="$W/bin/fake-notify" \
    OMASPACES_READELF="$W/bin/fake-readelf" OMASPACES_PKG_CONFIG="$W/bin/fake-pkg-config" \
    OMASPACES_BUILD="$W/bin/fake-build" OMASPACES_SMOKE="$W/bin/fake-smoke" OMASPACES_SMOKE_STOP="$W/bin/fake-stop" OMASPACES_LOAD_WAIT=1 OMASPACES_LOCK_WAIT=1 \
    FAKE_DIR="$F" FAKE_SIG="$FSIG" FAKE_ST="$ST" FAKE_PROC="$P" FAKE_HYPRLAND_BIN="$FIX/Hyprland" \
    FAKE_BID_RUN="$FBID" FAKE_BID_INST="$FBID" FAKE_SO="$SO1" \
    FAKE_PC_aquamarine=0.16.0 FAKE_PC_hyprutils=0.14.4 FAKE_PC_hyprgraphics=0.7.0 \
    FAKE_PC_hyprlang=0.6.8 FAKE_PC_hyprcursor=0.1.14 \
    "$@" "$NATIVE/$script" > "$C/out.txt" 2>&1
  RC=$?
}
session() { printf '%s %s %s 6c0ffee0-0000-4000-8000-000000000000 %s\n' "$1" "$2" "$3" $((NOW - 600)) > "$ST/session"; }
age() { touch -d "@$((NOW - $2))" "$1"; }   # file seconds: mtime that many seconds ago
listed_as() { jq -n --arg p "$1" --arg d "Omaspaces native: live workspace overview, build $2" '[{name: "omaspaces-native", path: $p, description: $d}]' > "$F/plugins.json"; }
crash_report() {  # FILE FRAME-LIBRARY|none [LOG-TAIL-LINE]: Hyprland's report layout (report 1364)
  {
    echo "--------------------------------------------"
    echo "   Hyprland Crash Report"
    echo "--------------------------------------------"
    echo "Hyprland received signal 11 (SIGSEGV)"
    echo "Version: 11cbc6c577b84ffb1edf4df3fc5b6128c3ae6947"
    echo "Tag: v0.57.2"
    echo ""
    echo "Plugins:"
    printf '\tmac-titlebars (Vaxry, Omarchy) 1.0\n\tomaspaces-native (bfcavaco) 0.1.0\n'
    echo ""
    if [[ $2 != none ]]; then
      echo "Backtrace:"
      printf '\t#0 | Hyprland(_Z12getBacktracev+0x80) [0xaaab4af71e20]\n\t\tgetBacktrace()\n\t\t??:?\n'
      printf '\t#1 | Hyprland(_ZN13CrashReporter18createAndSaveCrashEi+0x8a8) [0xaaab4ae96e8c]\n\t\tCrashReporter::createAndSaveCrash(int)\n\t\t??:?\n'
      printf '\t#2 | linux-vdso.so.1(__kernel_rt_sigreturn+0) [0xfffee3b5c8e0]\n\t\t??\n\t\t??:0\n'
      printf '\t#3 | %s(+0x1f2c4) [0xfffee1a62d94]\n\t\t??\n\t\t??:0\n' "$2"
      printf '\t#4 | /usr/lib/libwayland-server.so.0(wl_event_loop_dispatch+0x1c0) [0xfffee358d048]\n\t\t??\n\t\t??:0\n'
      echo ""; echo ""
    fi
    echo "Log tail:"
    echo "DEBUG from aquamarine ]: [libinput] Plugin:button-debounce - debounce state: DEBOUNCE_STATE_IS_UP"
    if [[ -n ${3:-} ]]; then echo "$3"; fi
  } > "$1"
}
OURS="/home/u/.local/lib/hyprland/omaspaces-native-$ID1.so"
THEIRS="/home/u/.local/lib/mac-titlebars/titlebars.so"

part_fake() {
  fixtures

  # -- crash-loop guard and kill switch
  world kill-switch
  touch "$ST/native-disabled"
  run load.sh
  want_rc 0; want_note low "desligado"; want_calls build build 0; no_load
  done_case

  world guard-before-kill-switch    # documented order: the previous session is judged first
  touch "$ST/native-disabled"; session loaded $ID1 $PSIG
  run load.sh
  want_rc 0; want_strike $ID1; want_note critical "sem relatório"; want_note low "desligado"
  want_absent "$ST/session"; want_calls build build 0; no_load
  done_case

  world guard-clean-exit
  session loaded $ID1 $PSIG; echo "$ID1 $PSIG" > "$ST/clean-exit"
  run load.sh
  want_rc 0; want_no_strike $ID1; want_log "ended cleanly"; want_calls hyprctl "plugin load $SO1" 1
  want_file "$ST/session" "loaded $ID1 $FSIG *"
  done_case

  world guard-clean-exit-other-id   # a clean exit of another id does not count; a new id loads
  session loaded $ID1 $PSIG; echo "$ID2 $PSIG" > "$ST/clean-exit"
  run load.sh FAKE_SO="$SO2"
  want_rc 0; want_strike $ID1; want_no_strike $ID2; want_note critical "$ID1"; want_calls hyprctl "plugin load $SO2" 1
  done_case

  world guard-no-report             # a hang or a power-off: strike; the same id is then refused
  session loaded $ID1 $PSIG
  run load.sh
  want_rc 0; want_strike $ID1; want_note critical "sem relatório"; want_note normal "bloqueado"
  want_absent "$ST/session"; want_calls smoke smoke 0; no_load
  done_case

  world guard-report-names-us
  session loaded $ID1 $PSIG; age "$ST/session" 600
  crash_report "$CR/hyprlandCrashReport777.txt" "$OURS"; age "$CR/hyprlandCrashReport777.txt" 300
  run load.sh
  want_rc 0; want_strike $ID1; want_note critical "hyprlandCrashReport777.txt aponta"; no_load
  done_case

  world guard-report-titlebars      # someone else crashed (report 1364's shape): no strike
  session loaded $ID1 $PSIG; age "$ST/session" 600
  crash_report "$CR/hyprlandCrashReport778.txt" "$THEIRS"; age "$CR/hyprlandCrashReport778.txt" 300
  run load.sh
  want_rc 0; want_no_strike $ID1; want_note low "noutro plugin"; want_calls hyprctl "plugin load $SO1" 1
  want_absent "$ST/hl-crashes"
  done_case

  world guard-report-us-in-log-tail # our file only in the log tail after the backtrace
  session loaded $ID1 $PSIG; age "$ST/session" 600
  crash_report "$CR/hyprlandCrashReport779.txt" "$THEIRS" "[omaspaces] build $ID1 ($OURS): pump"
  age "$CR/hyprlandCrashReport779.txt" 300
  run load.sh
  want_rc 0; want_no_strike $ID1; want_note low "noutro plugin"
  done_case

  # IN-04: Hyprland and system frames only (a render element of ours freed early and drawn later
  # by Hyprland unwinds like this): the first such crash of an id is recorded, the second strikes.
  world guard-report-hyprland-only  # first one: recorded in hl-crashes, no strike, loaded
  session loaded $ID1 $PSIG; age "$ST/session" 600
  crash_report "$CR/hyprlandCrashReport784.txt" "Hyprland" "[omaspaces] build $ID1 ($OURS): pump"
  age "$CR/hyprlandCrashReport784.txt" 300
  run load.sh
  want_rc 0; want_no_strike $ID1; want_note normal "não mostra o Omaspaces nativo"; want_file "$ST/hl-crashes" "$ID1 $PSIG"
  want_calls hyprctl "plugin load $SO1" 1
  done_case

  world guard-report-hyprland-only-other-id  # another id's earlier one does not count
  session loaded $ID1 $PSIG; age "$ST/session" 600; echo "$ID2 $PSIG" > "$ST/hl-crashes"
  crash_report "$CR/hyprlandCrashReport785.txt" "Hyprland"; age "$CR/hyprlandCrashReport785.txt" 300
  run load.sh
  want_rc 0; want_no_strike $ID1; want_note normal "não mostra o Omaspaces nativo"
  want_file "$ST/hl-crashes" "$ID2 $PSIG"$'\n'"$ID1 $PSIG"
  done_case

  world guard-report-hyprland-only-twice  # the second one of the same id: strike
  session loaded $ID1 $PSIG; age "$ST/session" 600; echo "$ID1 0123456789abcdef0123456789abcdef01234567_1796400000_3" > "$ST/hl-crashes"
  crash_report "$CR/hyprlandCrashReport786.txt" "Hyprland"; age "$CR/hyprlandCrashReport786.txt" 300
  run load.sh
  want_rc 0; want_strike $ID1; want_note critical "segundo crash"; no_load
  done_case

  world guard-report-no-backtrace   # a report cut short: cannot clear us
  session loaded $ID1 $PSIG; age "$ST/session" 600
  crash_report "$CR/hyprlandCrashReport780.txt" none; age "$CR/hyprlandCrashReport780.txt" 300
  run load.sh
  want_rc 0; want_strike $ID1; want_note critical "não tem backtrace"; no_load
  done_case

  world guard-report-older          # a report older than the session is another crash
  session loaded $ID1 $PSIG; age "$ST/session" 300
  crash_report "$CR/hyprlandCrashReport781.txt" "$THEIRS"; age "$CR/hyprlandCrashReport781.txt" 900
  run load.sh
  want_rc 0; want_strike $ID1; want_note critical "sem relatório"; no_load
  done_case

  world guard-newest-report         # two reports after the session: the newest decides
  session loaded $ID1 $PSIG; age "$ST/session" 600
  crash_report "$CR/hyprlandCrashReport782.txt" "$OURS"; age "$CR/hyprlandCrashReport782.txt" 400
  crash_report "$CR/hyprlandCrashReport783.txt" "$THEIRS"; age "$CR/hyprlandCrashReport783.txt" 200
  run load.sh
  want_rc 0; want_no_strike $ID1; want_note low "hyprlandCrashReport783.txt"
  done_case

  world guard-same-instance         # a rerun in the same session judges nothing
  session loaded $ID1 $FSIG; echo $ID1 > "$ST/smoke-ok"; listed_as "$SO1" $ID1
  run load.sh
  want_rc 0; want_no_strike $ID1; want_log "a rerun"; want_note low "já está carregado"; no_load
  want_file "$ST/session" "loaded $ID1 $FSIG *"
  done_case

  world guard-bad-session
  echo "garbage in the session file" > "$ST/session"
  run load.sh
  want_rc 0; want_log "unreadable session"; want_no_strike $ID1; want_calls hyprctl "plugin load $SO1" 1
  done_case

  world clean-exit-trim             # and the other files with a line per unload or crash
  for i in $(seq 1500); do echo "$ID2 $PSIG"; done > "$ST/clean-exit"
  for i in $(seq 1500); do echo "$ID2 $PSIG"; done > "$ST/hl-crashes"
  for i in $(seq 1500); do echo "$ID2 $PSIG listeners_live=0"; done > "$ST/unload-counts"
  run load.sh
  want_rc 0
  for f in clean-exit hl-crashes unload-counts; do
    [[ $(wc -l < "$ST/$f") == 200 ]] || bad "$f has $(wc -l < "$ST/$f") lines, want 200"
  done
  done_case

  # -- staleness gates: each one refuses before the build, with a notification
  world gate-exe-deleted
  ln -sfn "$FIX/Hyprland (deleted)" "$P/$FPID/exe"
  run load.sh
  want_rc 0; want_note normal "o executável do Hyprland foi atualizado"; want_calls build build 0; no_load
  done_case

  world gate-exe-other
  ln -sfn /usr/bin/sway "$P/$FPID/exe"
  run load.sh
  want_rc 0; want_note normal "o compositor não é"; want_calls build build 0; no_load
  done_case

  world gate-library-deleted
  fake_maps 0.16.0 libhyprutils > "$P/$FPID/maps"
  run load.sh
  want_rc 0; want_note normal "bibliotecas do Hyprland atualizadas: /usr/lib/libhyprutils.so.0.14.4"; want_calls build build 0; no_load
  done_case

  world gate-build-id
  run load.sh FAKE_BID_RUN=1111111111111111111111111111111111111111
  want_rc 0; want_note normal "build-id diferente"; want_calls build build 0; no_load
  done_case

  world gate-abihash
  echo "0000000000000000000000000000000000000000_aq_0.16_hu_0.14_hg_0.7_hc_0.1_hlg_0.6" > "$F/abi"
  run load.sh
  want_rc 0; want_note normal "abiHash diferente"; want_calls build build 0; no_load
  done_case

  world gate-pkg-config
  run load.sh FAKE_PC_aquamarine=0.16.1
  want_rc 0; want_note normal "aquamarine: pkg-config 0.16.1 != version.h 0.16.0"; want_calls build build 0; no_load
  done_case

  world gate-mapped-library
  fake_maps 0.16.1 > "$P/$FPID/maps"
  run load.sh
  want_rc 0; want_note normal "aquamarine: biblioteca carregada != version.h 0.16.0"; want_calls build build 0; no_load
  done_case

  world gate-version-h-patch        # same abiHash (major.minor), caught by pkg-config and the maps
  run load.sh OMASPACES_VERSION_H="$FIX/version-aq-patch.h"
  want_rc 0; want_note normal "aquamarine: pkg-config 0.16.0 != version.h 0.16.1"
  want_note normal "aquamarine: biblioteca carregada != version.h 0.16.1"; want_no_note_text "abiHash"
  want_calls build build 0; no_load
  done_case

  world gate-no-compositor
  printf '999999\nwayland-1\n' > "$C/run/hypr/$FSIG/hyprland.lock"
  run load.sh
  want_rc 1; want_note normal "o processo do Hyprland não foi encontrado"; want_calls build build 0; no_load
  done_case

  world gate-lock-late             # at login load.sh can run before Hyprland writes its lock
  echo $ID1 > "$ST/smoke-ok"; rm "$C/run/hypr/$FSIG/hyprland.lock"
  { sleep 1; printf '%s\nwayland-1\n' "$FPID" > "$C/run/hypr/$FSIG/hyprland.lock"; } &
  run load.sh OMASPACES_LOCK_WAIT=10
  want_rc 0; want_log "gates: waiting up to 10s"; want_calls hyprctl "plugin load $SO1" 1; want_no_notes
  done_case

  world gate-lock-never
  rm "$C/run/hypr/$FSIG/hyprland.lock"
  run load.sh
  want_rc 1; want_note normal "o processo do Hyprland não foi encontrado"; want_calls build build 0; no_load
  done_case

  # -- build, struck id, smoke test
  world build-fails
  run load.sh FAKE_BUILD_FAIL=1
  want_rc 1; want_note normal "a compilação falhou"; want_calls smoke smoke 0; no_load
  done_case

  world build-bad-output
  run load.sh FAKE_SO="$W/so/not-a-build.so"
  want_rc 1; want_note normal "não deu um build válido"; want_calls smoke smoke 0; no_load
  done_case

  world struck-id
  echo $ID1 > "$ST/strikes"
  run load.sh
  want_rc 0; want_note normal "O build $ID1 está bloqueado"; want_calls smoke smoke 0; no_load
  done_case

  world smoke-fails
  run load.sh FAKE_SMOKE_RC=1
  want_rc 0; want_strike $ID1; want_note critical "falhou o teste no harness"; want_absent "$ST/smoke-ok"; no_load
  done_case

  world smoke-inconclusive
  run load.sh FAKE_SMOKE_RC=2
  want_rc 0; want_no_strike $ID1; want_note normal "Não foi possível testar o build $ID1 no harness (código 2)"; no_load
  done_case

  world smoke-timeout               # refused without a strike; the smoke instance is stopped
  run load.sh OMASPACES_SMOKE_TIMEOUT=1 FAKE_SMOKE_SLEEP=5
  want_rc 0; want_no_strike $ID1; want_note normal "(código 124)"; no_load
  si=$(sed -n 's/.* instance=\(smoke-[0-9]*\)$/\1/p' "$F/smoke.log" 2> /dev/null)
  [[ -n $si ]] || bad "the smoke test got no OMASPACES_SMOKE_INSTANCE"
  want_calls stop "stop instance=${si:-none}" 1
  done_case "smoke instance ${si:-?} stopped after the timeout"

  world fresh-load
  run load.sh
  want_rc 0; want_calls smoke "smoke $SO1" 1; want_file "$ST/smoke-ok" "$ID1"
  want_calls hyprctl "plugin load $SO1" 1; want_file "$F/session-at-load" "loading $ID1 $FSIG *"
  want_file "$ST/session" "loaded $ID1 $FSIG 6c0ffee0-0000-4000-8000-000000000001 *"
  want_file "$ST/loaded-path" "$FSIG $SO1"; want_note low "Build $ID1 carregado (passou o teste no harness)"
  want_calls smoke "instance=smoke-" 1; want_calls stop stop 0
  done_case

  world kill-switch-during-run      # touched while the smoke test ran: checked again before the load
  run load.sh FAKE_SMOKE_TOUCH="$ST/native-disabled"
  want_rc 0; want_file "$ST/smoke-ok" "$ID1"; want_note low "desligado"; want_log "set during this run"; no_load
  want_absent "$ST/session"
  done_case

  world clean-exit-stale-line       # an earlier load of this id into this instance left its line
  printf '%s %s\n%s %s\n' $ID1 $FSIG $ID2 $PSIG > "$ST/clean-exit"; echo $ID1 > "$ST/smoke-ok"
  run load.sh
  want_rc 0; want_calls hyprctl "plugin load $SO1" 1; want_file "$ST/clean-exit" "$ID2 $PSIG"; want_log "dropped the line"
  done_case

  world smoke-once-per-id
  echo $ID1 > "$ST/smoke-ok"
  run load.sh
  want_rc 0; want_calls smoke smoke 0; want_calls hyprctl "plugin load $SO1" 1; want_no_notes
  done_case

  # -- one instance
  world already-listed
  echo $ID1 > "$ST/smoke-ok"; listed_as "$SO1" $ID1
  run load.sh
  want_rc 0; want_note low "O build $ID1 já está carregado"; no_load; want_calls hyprctl "plugin unload" 0
  done_case

  world other-build-unknown-path
  echo $ID1 > "$ST/smoke-ok"; listed_as "$SOOLD" $IDOLD
  run load.sh
  want_rc 0; want_note normal "Outro build ($IDOLD) está carregado e o caminho é desconhecido"; no_load; want_calls hyprctl "plugin unload" 0
  done_case

  world other-build-path-of-old-session
  echo $ID1 > "$ST/smoke-ok"; listed_as "$SOOLD" $IDOLD; echo "$PSIG $SOOLD" > "$ST/loaded-path"
  run load.sh
  want_rc 0; want_note normal "caminho é desconhecido"; no_load; want_calls hyprctl "plugin unload" 0
  done_case

  world replace-recorded
  echo $ID1 > "$ST/smoke-ok"; listed_as "$SOOLD" $IDOLD; echo "$FSIG $SOOLD" > "$ST/loaded-path"
  run load.sh
  want_rc 0; want_calls hyprctl "plugin unload $SOOLD" 1; want_calls hyprctl "plugin load $SO1" 1
  [[ $(jq -r '[.[].path] | join(" ")' "$F/plugins.json") == "$SO1" ]] || bad "listed afterwards: $(jq -c . "$F/plugins.json")"
  want_file "$ST/loaded-path" "$FSIG $SO1"
  done_case

  world replace-old-stays
  echo $ID1 > "$ST/smoke-ok"; listed_as "$SOOLD" $IDOLD; echo "$FSIG $SOOLD" > "$ST/loaded-path"; touch "$F/stuck"
  run load.sh
  want_rc 1; want_note normal "O build anterior ($SOOLD) não foi descarregado"; no_load; want_no_strike $ID1
  want_file "$ST/loaded-path" "$FSIG $SOOLD"
  done_case

  # -- load and verify
  world load-not-listed
  touch "$F/refuse"
  run load.sh
  want_rc 1; want_strike $ID1; want_note critical "O build $ID1 não ficou carregado"
  want_absent "$ST/session"; want_absent "$ST/loaded-path"
  done_case

  world list-unreadable
  echo $ID1 > "$ST/smoke-ok"; touch "$F/listfail"
  run load.sh
  want_rc 1; want_note normal "o Hyprland não respondeu à lista de plugins"; no_load
  done_case

  # -- plumbing
  world no-instance
  run load.sh HYPRLAND_INSTANCE_SIGNATURE=
  want_rc 1; want_note normal "sem instância do Hyprland válida"; want_calls build build 0; want_calls hyprctl " " 0
  done_case

  world lock-busy
  exec {lockfd}> "$ST/load.lock"; flock -n "$lockfd"
  run load.sh
  exec {lockfd}>&-
  want_rc 0; want_note low "load.sh já está a correr"; want_calls build build 0; want_calls hyprctl " " 0
  done_case

  world err-trap                    # an unexpected failure (writing session fails): reported, no load
  mkdir "$ST/.session.tmp"
  run load.sh
  want_rc 1; want_note critical "load.sh falhou (linha"; no_load
  done_case

  world state-file-not-regular      # a broken state folder refuses everything (fail closed)
  mkdir "$ST/strikes"
  run load.sh
  want_rc 1; want_note critical "strikes não é um ficheiro normal"; want_calls build build 0; no_load
  done_case

  world log-rotation
  head -c 1100000 /dev/zero | tr '\0' x > "$ST/load.log"
  run load.sh
  want_rc 0
  [[ $(stat -c %s "$ST/load.log.1" 2> /dev/null) == 1100000 ]] || bad "load.log.1 is not the old log"
  (( $(stat -c %s "$ST/load.log" 2> /dev/null || echo 0) < 20000 )) || bad "load.log was not started anew"
  done_case

  world relative-state-dir
  run load.sh OMASPACES_STATE_DIR=relative/omaspaces
  want_rc 1; want_note normal "não é absoluta"; want_calls hyprctl " " 0
  done_case

  # -- unload.sh
  world unload-nothing-loaded
  echo "$FSIG $SO1" > "$ST/loaded-path"
  run unload.sh
  want_rc 0; want_calls hyprctl "plugin unload" 0; want_absent "$ST/loaded-path"; want_no_notes
  done_case

  world unload-recorded
  listed_as "$SO1" $ID1; echo "$FSIG $SO1" > "$ST/loaded-path"; session loaded $ID1 $FSIG
  run unload.sh
  want_rc 0; want_calls hyprctl "plugin unload $SO1" 1; want_absent "$ST/loaded-path"; want_absent "$ST/session"
  want_note low "Build $ID1 descarregado"; [[ $(jq length "$F/plugins.json") == 0 ]] || bad "still listed"
  done_case

  world unload-from-maps            # loaded by hand: the path comes from the compositor's maps
  listed_as "$SO1" $ID1; fake_maps 0.16.0 "" "$SO1" > "$P/$FPID/maps"
  run unload.sh
  want_rc 0; want_calls hyprctl "plugin unload $SO1" 1; want_note low "descarregado"
  done_case

  world unload-from-maps-deleted    # the build file was deleted since (build.sh keeps two)
  listed_as "$SO1" $ID1; fake_maps 0.16.0 "" "$SO1 (deleted)" > "$P/$FPID/maps"
  run unload.sh
  want_rc 0; want_calls hyprctl "plugin unload $SO1" 1; want_note low "descarregado"
  done_case

  world unload-unknown-path
  listed_as "$SO1" $ID1
  run unload.sh
  want_rc 1; want_note normal "caminho é desconhecido"; want_calls hyprctl "plugin unload" 0
  done_case

  world unload-stays-listed
  listed_as "$SO1" $ID1; echo "$FSIG $SO1" > "$ST/loaded-path"; touch "$F/stuck"
  run unload.sh
  want_rc 1; want_note normal "continua carregado"; want_file "$ST/loaded-path" "$FSIG $SO1"
  done_case

  world unload-from-tty             # no session environment: the instance comes from loaded-path
  listed_as "$SO1" $ID1; echo "$FSIG $SO1" > "$ST/loaded-path"
  run unload.sh HYPRLAND_INSTANCE_SIGNATURE= XDG_RUNTIME_DIR=
  want_rc 0; want_calls hyprctl "sig=$FSIG plugin unload $SO1" 1; want_absent "$ST/loaded-path"
  done_case

  world unload-path-of-old-session  # another instance's loaded-path is ignored (and kept)
  listed_as "$SO1" $ID1; echo "$PSIG $SOOLD" > "$ST/loaded-path"; fake_maps 0.16.0 "" "$SO1" > "$P/$FPID/maps"
  run unload.sh
  want_rc 0; want_calls hyprctl "plugin unload $SO1" 1; want_calls hyprctl "plugin unload $SOOLD" 0
  want_file "$ST/loaded-path" "$PSIG $SOOLD"
  done_case

  world unload-no-instance
  run unload.sh HYPRLAND_INSTANCE_SIGNATURE=
  want_rc 1; want_note normal "não sei qual é a instância"; want_calls hyprctl " " 0
  done_case
}

# ------------------------------------------------------------------ builds for parts 2 and 3
SO_MAIN="" ID_MAIN="" STUB="$T9C/stub/omaspaces-native-deadbeef0001.so" SALT=() BUILD_NOTE=""
id_of() { basename "$1" | sed -n 's/^omaspaces-native-\([0-9a-f]\{12\}\)\.so$/\1/p'; }
plugin_cc() {  # OUT SOURCE [flags]: a test plugin with the flags of build.sh (warnings are not ours)
  local out=$1 src=$2; shift 2
  # shellcheck disable=SC2046
  nice -n 10 g++ -shared -fPIC -std=c++26 -O1 -DWLR_USE_UNSTABLE -fno-gnu-unique -Wl,-z,now -Wl,-z,nodelete \
    "$@" $(pkg-config --cflags $PKGS) "$src" -o "$out.tmp" >> "$W/builds.log" 2>&1 && mv -f "$out.tmp" "$out"
}
build_main() {
  SO_MAIN=$(OMASPACES_JOBS=2 OMASPACES_BUILD_DIR="$T9C/builds" "$NATIVE/build.sh" 2>> "$W/builds.log" | tail -n1)
  [[ -f $SO_MAIN ]] || { SO_MAIN=""; return 1; }
  ID_MAIN=$(id_of "$SO_MAIN")
}
build_stub() {  # a plugin whose PLUGIN_INIT throws, under a fixed fake id
  [[ -f $STUB && $STUB -nt $SELF ]] && return 0
  mkdir -p "$T9C/stub"
  cat > "$T9C/stub/refuse.cpp" << 'EOF'
// T9 test plugin: PLUGIN_INIT throws, so Hyprland refuses it ("plugin crashed/threw in main").
#include <hyprland/src/plugins/PluginAPI.hpp>
#include <stdexcept>
APICALL EXPORT std::string PLUGIN_API_VERSION() { return HYPRLAND_API_VERSION; }
APICALL EXPORT PLUGIN_DESCRIPTION_INFO PLUGIN_INIT(HANDLE) {
    throw std::runtime_error("[omaspaces] t9 test build: PLUGIN_INIT refuses");
}
APICALL EXPORT void PLUGIN_EXIT() {}
EOF
  plugin_cc "$STUB" "$T9C/stub/refuse.cpp"
}
build_salted() {  # N: the current tree under N salted ids (OMASPACES_BUILD_SALT), each in its own folder
  local n so t0=$SECONDS
  rm -rf "$T9C/salt" "$T9C/ids"
  for (( n = 1; n <= $1; n++ )); do
    so=$(OMASPACES_BUILD_SALT="t9-$n" OMASPACES_JOBS=2 OMASPACES_BUILD_DIR="$T9C/ids/$n" "$NATIVE/build.sh" 2>> "$W/builds.log" | tail -n1)
    [[ -f $so ]] || return 1
    SALT[n]=$so
  done
  BUILD_NOTE="$1 salted builds in $((SECONDS - t0)) s"
}

# ------------------------------------------------------------------ part 3: symgate
part_symgate() {
  local out rc
  if [[ -z $SO_MAIN ]]; then res T9.symgate-build FAIL "no build of the current tree (see $W/builds.log)"; else
    out=$("$NATIVE/symgate.sh" "$SO_MAIN" 2>&1); rc=$?
    if (( rc == 0 )); then res T9.symgate-build PASS "symgate.sh passes $(basename "$SO_MAIN")"
    else res T9.symgate-build FAIL "exit $rc: ${out:0:200}"; fi
  fi
  mkdir -p "$T9C/vis"
  cat > "$T9C/vis/vis.cpp" << 'EOF'
// T9 test plugin for symgate.sh: it uses Hyprland's inline globals. Built with
// -fvisibility=hidden it gets private, zero-initialised copies of them (F20).
#include <hyprland/src/plugins/PluginAPI.hpp>
#include <hyprland/src/render/Renderer.hpp>
#include <hyprland/src/managers/SeatManager.hpp>
#include <hyprland/src/managers/SessionLockManager.hpp>
#include <hyprland/src/managers/input/InputManager.hpp>
#include <hyprland/src/managers/eventLoop/EventLoopManager.hpp>
#include <hyprland/src/event/EventBus.hpp>
namespace { HANDLE g_handle = nullptr; }
APICALL EXPORT std::string PLUGIN_API_VERSION() { return HYPRLAND_API_VERSION; }
APICALL EXPORT PLUGIN_DESCRIPTION_INFO PLUGIN_INIT(HANDLE h) {
    g_handle = h;
    bool locked = g_pSessionLockManager && g_pSessionLockManager->isSessionLocked();
    auto* r = g_pHyprRenderer.get();
    auto* s = g_pSeatManager.get();
    auto* i = g_pInputManager.get();
    auto* e = g_pEventLoopManager.get();
    (void)locked; (void)r; (void)s; (void)i; (void)e;
    (void)Event::bus();
    return {"vis", "vis", "x", "0"};
}
APICALL EXPORT void PLUGIN_EXIT() {}
EOF
  local v
  for v in hidden default; do
    if [[ ! -f $T9C/vis/vis-$v.so || $T9C/vis/vis-$v.so -ot $SELF ]]; then
      if [[ $v == hidden ]]; then plugin_cc "$T9C/vis/vis-$v.so" "$T9C/vis/vis.cpp" -fvisibility=hidden -fvisibility-inlines-hidden
      else plugin_cc "$T9C/vis/vis-$v.so" "$T9C/vis/vis.cpp"; fi
    fi
  done
  if [[ ! -f $T9C/vis/vis-hidden.so ]]; then res T9.symgate-vis-hidden FAIL "the test plugin did not build (see $W/builds.log)"; else
    out=$("$NATIVE/symgate.sh" "$T9C/vis/vis-hidden.so" 2>&1); rc=$?
    if (( rc != 0 )) && grep -q 'private copies' <<< "$out"; then
      res T9.symgate-vis-hidden PASS "symgate.sh fails vis-hidden.so: $(grep -v '^symgate' <<< "$out" | tr -s ' ' | tr '\n' ',' | cut -c1-160)"
    else res T9.symgate-vis-hidden FAIL "exit $rc: ${out:0:200}"; fi
  fi
  if [[ ! -f $T9C/vis/vis-default.so ]]; then res T9.symgate-vis-default FAIL "the test plugin did not build"; else
    out=$("$NATIVE/symgate.sh" "$T9C/vis/vis-default.so" 2>&1); rc=$?
    if (( rc == 0 )); then res T9.symgate-vis-default PASS "the same plugin without -fvisibility=hidden passes"
    else res T9.symgate-vis-default FAIL "exit $rc: ${out:0:200}"; fi
  fi
}

# ------------------------------------------------------------------ part 2: the nested instance
NSIG="" NEXT_SO="" TB="" CLOG="$W/b/conflog.log"
BF="$W/b/fake"
hc() { timeout 10 "$HS/hctl.sh" "$@"; }
mono() { python3 -Ic 'import time; print(time.monotonic_ns())'; }
keys() { timeout 15 "$HS/run-client.sh" -f "$TB/vkbd" "$@" >> "$W/b/vkbd.log" 2>&1; }
state_json() { hc omaspaces state 2> /dev/null; }
state_now() { state_json | jq -r '.state // empty' 2> /dev/null || true; }
draws_now() { state_json | jq -r '.draws // 0' 2> /dev/null || echo 0; }
LAST_STATE=""
wait_state() {  # STATE SECONDS
  local end=$(( ${EPOCHREALTIME/./} + $2 * 1000000 )) s
  while :; do
    s=$(state_now); LAST_STATE=$s
    [[ $s == "$1" ]] && return 0
    (( ${EPOCHREALTIME/./} < end )) || return 1
    sleep 0.03
  done
}
listed_ids_now() { hc -j plugin list 2> /dev/null | jq -r '.[]? | select(.name == "omaspaces-native") | .description' 2> /dev/null | sed -n 's/.*build \([0-9a-f]\{12\}\).*/\1/p' | tr '\n' ' ' | sed 's/ $//'; }
want_listed() { local l; l=$(listed_ids_now); [[ $l == "$1" ]] || bad "listed: '$l', want '$1'"; }
hypr_pid() { local p; p=$(read_state hypr.pid) && pid_is "$p" "$HYPR_CONF" && echo "$p"; }
pstat() {  # PID: "<VmRSS> <threads> <RssAnon> <RssFile>" (kB)
  awk '/^VmRSS:/ { r = $2 } /^Threads:/ { t = $2 } /^RssAnon:/ { a = $2 } /^RssFile:/ { f = $2 }
    END { print r + 0, t + 0, a + 0, f + 0 }' "/proc/$1/status" 2> /dev/null
}
nfds() { find "/proc/$1/fd" -mindepth 1 -maxdepth 1 2> /dev/null | wc -l; }
tnames() { cat "/proc/$1"/task/*/comm 2> /dev/null | sort; }   # thread names, one per line
# The thread names of list $2 that list $1 lacks ("+name") and the reverse ("-name"), on one line.
tdiff() { diff <(printf '%s\n' "$1") <(printf '%s\n' "$2") | sed -n 's/^> /+/p; s/^< /-/p' | tr '\n' ' ' | sed 's/ $//'; }
nmapped() { grep -oE '/omaspaces-native-[0-9a-f]{12}\.so' "/proc/$1/maps" 2> /dev/null | sort -u | wc -l; }   # builds mapped
lines() { if [[ -f $1 ]]; then wc -l < "$1"; else echo 0; fi; }
fsize() { stat -c %s "$1" 2> /dev/null || echo 0; }
presses() {  # FROM TO (CLOCK_MONOTONIC ns): "<count> <syms>" of the key presses conflog logged
  awk -v a="$1" -v b="$2" '$2 == "key" && $1 + 0 > a + 0 && $1 + 0 <= b + 0 && / state=pressed/ {
      n++; for (i = 3; i <= NF; i++) if ($i ~ /^sym=/) s = s " " substr($i, 5) }
    END { printf "%d%s\n", n, s }' "$CLOG" 2> /dev/null || echo "0 (no log)"
}
want_clean_exit() { grep -qxF "$1 ${2:-$NSIG}" "$ST/clean-exit" 2> /dev/null || bad "clean-exit lacks '$1 ${2:-$NSIG}'"; }
# The build's own count of what it registered in Hyprland and took out again, written at its
# unload (gap d of M1, src/hooks.hpp; the same counts as the "hooks" line of hyprctl omaspaces
# dump): nothing of it may stay registered. ID [SIG]; the line read goes into UNLOAD_COUNTS.
UNLOAD_COUNTS=""
want_unload_counts() {
  local l why
  l=$(grep -F "$1 ${2:-$NSIG} " "$ST/unload-counts" 2> /dev/null | tail -n1)
  if [[ -z $l ]]; then bad "unload-counts lacks a line of '$1 ${2:-$NSIG}'"; return; fi
  why=$(awk '{
      for (i = 3; i <= NF; i++) { k = $i; sub(/=.*/, "", k); v = $i; sub(/^[^=]*=/, "", v); c[k] = v }
      if (c["listeners_added"] + 0 == 0) w = w " listeners_added=0 (no count?)"
      split("listeners_live timers_live dolaters_pending grabs_live", z, " ")
      for (i in z) if (c[z[i]] != "0") w = w " " z[i] "=" c[z[i]]
      split("handler_pushes:handler_removes lua_added:lua_removed hyprctl_added:hyprctl_removed events_added:events_removed dolaters_queued:dolaters_ran", p, " ")
      for (i in p) { split(p[i], ab, ":"); if (c[ab[1]] != c[ab[2]] && !(ab[1] == "dolaters_queued" && c[ab[1]] + 0 >= c[ab[2]] + 0))
          w = w " " ab[1] "=" c[ab[1]] "/" ab[2] "=" c[ab[2]] }
      print w }' <<< "$l")
  [[ -z $why ]] || bad "unload counts of $1:$why"
  UNLOAD_COUNTS=${l#* * }
}
want_unknown_request() {
  local o; o=$(hc omaspaces state 2>&1)
  grep -qi 'unknown request' <<< "$o" || bad "hyprctl omaspaces state answers '${o:0:80}'"
}
want_alive() { hypr_pid > /dev/null || bad "the nested Hyprland is gone"; }
want_no_crash() {
  local r; r=$(ls "$XDGR/cache/hyprland/"hyprlandCrashReport*.txt 2> /dev/null | head -n1)
  [[ -z $r ]] || bad "crash report $r"
}
# The plugin's own view of the seat (hyprctl omaspaces dump, "input ..." line): the keyboard
# handler stack, the keys it owns and the seat grab. A handler or grab left by an earlier build
# (or by an earlier open) shows up here in the next build. INPUT_SEEN counts the dumps read.
INPUT_SEEN=0
input_field() { awk -v k="$1" '{ for (i = 1; i <= NF; i++) { n = index($i, "="); if (n && substr($i, 1, n - 1) == k) { print substr($i, n + 1); exit } } }' <<< "$2"; }
want_input() {  # prefix when: "idle" (nothing of ours or anyone's) or "held" (only ours)
  local l h o g ours og
  l=$(hc omaspaces dump 2> /dev/null | grep -m1 '^input ')
  [[ -n $l ]] || { bad "$1no input line in hyprctl omaspaces dump"; return 0; }
  INPUT_SEEN=$((INPUT_SEEN + 1))
  h=$(input_field stack_handlers "$l"); o=$(input_field owned_keys "$l"); g=$(input_field seat_grab "$l")
  ours=$(input_field ours_in_stack "$l"); og=$(input_field our_grab "$l")
  if [[ $2 == idle ]]; then
    [[ $h == 0 && $o == 0 && $g == 0 ]] || bad "$1$3: stack_handlers=$h owned_keys=$o seat_grab=$g, want 0 0 0"
  else
    [[ $h == 1 && $ours == 1 && $g == 1 && $og == 1 ]] || bad "$1open: stack_handlers=$h ours_in_stack=$ours seat_grab=$g our_grab=$og, want 1 1 1 1"
  fi
  return 0
}
toggle_check() {  # [prefix]: open -> OPEN, close -> CLOSED, frames drawn meanwhile, input taken and given back
  local p=${1:-} d0 d1
  d0=$(draws_now)
  want_input "$p" idle "before open"
  hc omaspaces open > /dev/null 2>&1
  if ! wait_state OPEN 3; then
    bad "${p}open: state '$LAST_STATE'"; hc omaspaces close > /dev/null 2>&1; wait_state CLOSED 3; return 0
  fi
  want_input "$p" held
  hc omaspaces close > /dev/null 2>&1
  wait_state CLOSED 3 || bad "${p}close: state '$LAST_STATE'"
  sleep 0.1
  want_input "$p" idle "after close"
  d1=$(draws_now)
  (( d1 > d0 )) || bad "${p}no frame drawn (draws $d0 -> $d1)"
  return 0
}
rl() {  # SCRIPT [VAR=value]...: native/SCRIPT against the nested instance with the real gates; RC
  local script=$1; shift
  env -i HOME="$W/b/home" XDG_STATE_HOME="$XDGR/state" XDG_CACHE_HOME="$XDGR/cache" XDG_RUNTIME_DIR="$RUNTIME" \
    PATH="$W/tripwire:/usr/local/bin:/usr/bin:/bin" LANG=C.UTF-8 DBUS_SESSION_BUS_ADDRESS="unix:path=$W/no-bus-here" \
    HYPRLAND_INSTANCE_SIGNATURE="$NSIG" \
    OMASPACES_HYPRCTL="$W/bin/t9-hctl" OMASPACES_NOTIFY="$W/bin/fake-notify" \
    OMASPACES_BUILD="$W/bin/t9-build" OMASPACES_SMOKE="$W/bin/fake-smoke" OMASPACES_SMOKE_STOP="$W/bin/fake-stop" \
    FAKE_DIR="$BF" T9_NEXT_SO="$NEXT_SO" T9_REAL_HOME="$REAL_HOME" T9_INSTANCE="$HARNESS_INSTANCE" \
    T9_HS="$HS" T9_STATE="$STATE" \
    "$@" "$NATIVE/$script" >> "$W/b/scripts.out" 2>&1
  RC=$?
}
bcase() { CASE="real-$1" PROB=() RC=""; : > "$BF/notify.log"; : > "$BF/hyprctl.log"; : > "$BF/build.log"; : > "$BF/smoke.log"; : > "$W/tripwire.log"; }
bstart() {  # the T9 instance ("scripts"), 1 output; one retry (start.sh can misjudge a Hyprland not yet exec'ed)
  local i
  for i in 1 2; do
    if HARNESS_NO_KEEPER=1 HARNESS_EXTRA="$W/b/extra.lua" "$HS/start.sh" 1 >> "$W/b/start.log" 2>&1; then   # its own keeper
      STARTED=1; NSIG=$(read_state sig); return 0
    fi
    STARTED=1
    "$HS/stop.sh" >> "$W/b/start.log" 2>&1
  done
  return 1
}

part_real() {
  F="$BF" ST="$XDGR/state/omaspaces"
  local n id prev rss thr fd t0 b0 tl0 o sig_old pid_old
  if [[ -z $SO_MAIN || ! -f $STUB || ${#SALT[@]} -lt $((NREL + 1)) ]]; then
    res T9.real FAIL "could not run: a build is missing (main '${SO_MAIN:-none}', stub, ${#SALT[@]} of $((NREL + 1)) salted; see $W/builds.log)"
    return 0
  fi
  TB=$("$NATIVE/test/tools/build.sh" vkbd conflog 2>> "$W/b/tools.log" | tail -n1)
  [[ -x $TB/vkbd && -x $TB/conflog ]] || { res T9.real FAIL "could not run: vkbd or conflog did not build"; return 0; }
  if [[ -d $H ]]; then   # a previous run of this instance: stop it and start from nothing
    "$HS/stop.sh" > "$W/b/stop-old.log" 2>&1
    rm -rf -- "${HROOT:?}/$HARNESS_INSTANCE"
  fi
  cat > "$W/b/extra.lua" << 'LUA'
-- t9_load.sh: ALT + Up also calls hl.plugin.omaspaces.toggle() (looked up per press), and the
-- test client goes to workspace 11.
HARNESS_ALT_UP = "omaspaces"
hl.window_rule({ name = "t9-conflog-ws11", match = { class = "^t9-conflog$" }, workspace = "11" })
hl.config({ cursor = { invisible = true } })
LUA
  sed 's/^\(#define AQUAMARINE_VERSION *\)"\([0-9]*\.[0-9]*\)\.[0-9]*"/\1"\2.999"/' /usr/include/hyprland/src/version.h > "$W/b/version-aq.h"
  sed 's/^\(#define GIT_COMMIT_HASH *\)"[0-9a-f]*"/\1"0000000000000000000000000000000000000000"/' /usr/include/hyprland/src/version.h > "$W/b/version-commit.h"
  bstart || { res T9.real FAIL "could not run: start.sh failed twice (see $W/b/start.log)"; return 0; }
  "$HS/run-client.sh" kbd "$TB/vkbd" --idle --log "$W/b/vkbd-idle.log" > /dev/null 2>&1
  "$HS/run-client.sh" clog "$TB/conflog" --app-id t9-conflog --title t9-conflog --no-frame-log --log "$CLOG" > /dev/null 2>&1
  for _ in $(seq 100); do grep -q ' kbd_enter ' "$CLOG" 2> /dev/null && break; sleep 0.05; done
  local npid; npid=$(hypr_pid)
  local fd0 thr0 rss0 anon0 file0 tn0 thr1 tn1 anon file nm tn tdv
  read -r rss0 thr0 anon0 file0 < <(pstat "$npid"); fd0=$(nfds "$npid"); tn0=$(tnames "$npid")

  bcase kill-switch                 # nothing loads while native-disabled exists
  NEXT_SO=$SO_MAIN; mkdir -p "$ST"; touch "$ST/native-disabled"
  rl load.sh
  want_rc 0; want_note low "desligado"; want_calls build build 0; no_load; want_listed ""
  rm -f "$ST/native-disabled"
  done_case

  bcase fresh-load                  # the real gates pass on the nested compositor
  NEXT_SO=$SO_MAIN; rl load.sh
  want_rc 0; want_calls smoke "smoke $SO_MAIN" 1; want_calls hyprctl "plugin load $SO_MAIN" 1; want_listed "$ID_MAIN"
  want_file "$ST/session" "loaded $ID_MAIN $NSIG *"; want_file "$ST/loaded-path" "$NSIG $SO_MAIN"
  want_note low "Build $ID_MAIN carregado"
  o=$(state_json | jq -r '.build // empty' 2> /dev/null); [[ $o == "$ID_MAIN" ]] || bad "omaspaces state build '$o'"
  done_case "gates ok: $(grep -m1 '^gates: ok' "$ST/load.log" | cut -c1-120)"

  bcase already-listed
  rl load.sh
  want_rc 0; want_note low "já está carregado"; no_load; want_listed "$ID_MAIN"
  done_case

  bcase open-close
  toggle_check
  done_case "draws $(draws_now)"

  bcase unload
  rl unload.sh
  want_rc 0; want_listed ""; want_unknown_request; want_clean_exit "$ID_MAIN"; want_unload_counts "$ID_MAIN"
  want_absent "$ST/loaded-path"; want_absent "$ST/session"; want_note low "descarregado"
  done_case "unload counts: $UNLOAD_COUNTS"

  bcase same-id-again               # the same path again: Hyprland loads it afresh
  rl load.sh
  want_rc 0; want_calls smoke smoke 0; want_calls hyprctl "plugin load $SO_MAIN" 1; want_listed "$ID_MAIN"
  want_log "dropped the line of an earlier load of $ID_MAIN"
  o=$(state_json | jq -c '{state, serial, toggles}' 2> /dev/null)
  [[ $o == '{"state":"CLOSED","serial":0,"toggles":0}' ]] || bad "fresh state expected, got $o"
  toggle_check
  done_case "state after the reload $o"

  bcase gate-version-h-patch        # version.h ahead of the running libraries (same abiHash)
  rl load.sh OMASPACES_VERSION_H="$W/b/version-aq.h"
  want_rc 0; want_note normal "aquamarine: pkg-config"; want_note normal "aquamarine: biblioteca carregada"
  want_no_note_text "abiHash"; want_calls build build 0; no_load; want_calls hyprctl "plugin unload" 0; want_listed "$ID_MAIN"
  done_case

  bcase gate-version-h-commit       # headers of another Hyprland commit
  rl load.sh OMASPACES_VERSION_H="$W/b/version-commit.h"
  want_rc 0; want_note normal "abiHash diferente"; want_calls build build 0; no_load; want_listed "$ID_MAIN"
  done_case

  bcase "reloads-$NREL"             # N successive ids, each replacing the previous one
  prev=$SO_MAIN
  echo "n id rss_kB threads fds anon_kB file_kB builds_mapped" > "$W/b/reloads.tsv"
  for (( n = 1; n <= NREL; n++ )); do
    NEXT_SO=${SALT[n]}; id=$(id_of "$NEXT_SO")
    rl load.sh
    [[ $RC == 0 ]] || bad "#$n: load.sh exit $RC ($(tail -n1 "$ST/load.log"))"
    o=$(listed_ids_now); [[ $o == "$id" ]] || bad "#$n: listed '$o', want $id"
    want_clean_exit "$(id_of "$prev")"; want_unload_counts "$(id_of "$prev")"
    hc eval 'hl.config({ plugin = { omaspaces = { debug_timing = 1 } } })' > /dev/null 2>&1
    toggle_check "#$n: "
    sleep 0.3
    read -r rss thr anon file < <(pstat "$npid"); fd=$(nfds "$npid"); nm=$(nmapped "$npid")
    echo "$n $id $rss $thr $fd $anon $file $nm" >> "$W/b/reloads.tsv"
    if (( n == 1 )); then thr1=$thr; tn1=$(tnames "$npid"); fi
    prev=$NEXT_SO
  done
  want_calls hyprctl "plugin load" "$NREL"; want_calls hyprctl "plugin unload" "$NREL"
  # RSS growth per reload, robust to the compositor freeing buffers now and then (a drop of tens
  # of MB): the median step and the least-squares slope over the N points, both <= 1 MB. The
  # slopes of anonymous memory (the heap: a leak of ours lands there) and of file-backed memory
  # (every id stays mapped, -z nodelete) say where the growth is.
  local r1 rN g gmed ganon gfile mx thrN
  r1=$(awk 'NR == 2 { print $3 }' "$W/b/reloads.tsv"); rN=$(awk 'END { print $3 }' "$W/b/reloads.tsv")
  thrN=$(awk 'END { print $4 }' "$W/b/reloads.tsv"); nm=$(awk 'END { print $8 }' "$W/b/reloads.tsv")
  read -r g gmed ganon gfile mx < <(awk '
    function slope(v,   i, sx, sy, sxx, sxy) {
      for (i = 1; i <= n; i++) { sx += x[i]; sy += v[i]; sxx += x[i] * x[i]; sxy += x[i] * v[i] }
      return (n * sxy - sx * sy) / (n * sxx - sx * sx)
    }
    NR > 1 { n++; x[n] = $1; y[n] = $3; a[n] = $6; f[n] = $7 }
    END {
      for (i = 2; i <= n; i++) { d[i - 1] = y[i] - y[i - 1]; if (i == 2 || d[i - 1] > m) m = d[i - 1] }
      k = n - 1
      for (i = 2; i <= k; i++) { v = d[i]; for (j = i - 1; j >= 1 && d[j] > v; j--) d[j + 1] = d[j]; d[j + 1] = v }
      med = (k % 2) ? d[(k + 1) / 2] : (d[k / 2] + d[k / 2 + 1]) / 2
      printf "%.0f %.0f %.0f %.0f %d\n", slope(y), med, slope(a), slope(f), m
    }' "$W/b/reloads.tsv")
  (( g <= 1024 )) || bad "RSS grows $g kB per reload (least-squares slope, > 1024)"
  (( gmed <= 1024 )) || bad "RSS grows $gmed kB per reload (median step, > 1024)"
  (( thrN <= thr1 )) || bad "threads grow over the reloads: $thr1 after the first, $thrN after the last"
  done_case "$NREL ids loaded, opened, closed and replaced; RSS per reload: median step $gmed kB, least-squares slope $g kB (anonymous $ganon kB, file-backed $gfile kB; $nm builds mapped at the end, -z nodelete), largest step $mx kB; RSS before the first load ${rss0} kB, after reload 1 ${r1} kB, after reload $NREL ${rN} kB; threads $thr0 before the first load, $thr1 after reload 1, $thrN after reload $NREL; fds $fd0 -> $(awk 'END { print $5 }' "$W/b/reloads.tsv") ($W/b/reloads.tsv)"

  bcase no-stale-after-unload       # listeners, handlers and grabs of all those builds are gone
  rl unload.sh
  want_rc 0; want_listed ""; want_clean_exit "$(id_of "$prev")"; want_unload_counts "$(id_of "$prev")"
  sleep 0.5
  want_unknown_request
  tl0=$(fsize "$ST/timing.log"); b0=$(lines "$STATE/binds.log")
  keys alt+up; sleep 0.3
  o=$(tail -n +$((b0 + 1)) "$STATE/binds.log" 2> /dev/null | tr '\n' ';')
  grep -q 'handled=false' <<< "$o" || bad "Alt+Up after the unload: '$o'"
  t0=$(mono); keys c; sleep 0.3
  o=$(presses "$t0" "$(mono)"); [[ $o == "1 c" ]] || bad "a key after the unload: conflog got '$o'"
  hc dispatch 'hl.dsp.focus({ workspace = 12 })' > /dev/null 2>&1; sleep 0.3
  hc dispatch 'hl.dsp.focus({ workspace = 11 })' > /dev/null 2>&1; sleep 1.0
  [[ $(fsize "$ST/timing.log") == "$tl0" ]] || bad "the timing log grew after the unload: $(tail -c 200 "$ST/timing.log" | tr '\n' ';')"
  want_alive; want_no_crash
  read -r rss thr anon file < <(pstat "$npid"); fd=$(nfds "$npid"); tn=$(tnames "$npid")
  # The plugin's own threads, the two wallpaper decoders, are joined at its unload; the
  # compositor and the GPU driver start some on first use (shader compilers, caches). So: no
  # more threads than while loaded, and the names of those that are new since before the first
  # load go into the report.
  tdv=$(tdiff "$tn0" "$tn")
  (( thr <= ${thr1:-$thr0} )) || bad "threads: $thr after the unload, $thr1 while loaded, $thr0 before the first load (${tdv:-same names})"
  (( fd - fd0 < NREL / 2 )) || bad "fds $fd0 -> $fd after $NREL reloads"
  done_case "before every open and after every close of the $NREL builds the plugin saw no keyboard handler, owned key or seat grab ($INPUT_SEEN dumps); every build's own unload counts: nothing left registered (the last: $UNLOAD_COUNTS); after the last unload: hyprctl command gone, Lua toggle unhandled, keys reach the client, no timing event on workspace switches, threads $thr0 before the first load, ${thr1:-?} while loaded, $thr after (new names since before the first load: ${tdv:-none}; while loaded: $(tdiff "$tn0" "${tn1:-}")), fds $fd0 -> $fd, RSS $rss0 -> $rss kB (anonymous $anon0 -> $anon)"

  bcase refusing-build              # PLUGIN_INIT throws: not listed -> strike, session removed
  NEXT_SO=$STUB; b0=$(lines "$LOGS/hyprland.stdout.log")
  rl load.sh
  want_rc 1; want_strike deadbeef0001; want_note critical "O build deadbeef0001 não ficou carregado"
  want_absent "$ST/session"; want_absent "$ST/loaded-path"; want_listed ""; want_alive; want_no_crash
  o=$(tail -n +$((b0 + 1)) "$LOGS/hyprland.stdout.log" | sed 's/\x1b\[[0-9;]*m//g' | grep -m1 -iE 'refuses|threw|crashed' | cut -c1-140)
  done_case "Hyprland: ${o:-no log line}"

  bcase guard-sigkill               # the compositor dies with a build loaded: strike at the next start
  NEXT_SO=$SO_MAIN; rl load.sh
  [[ $RC == 0 && $(listed_ids_now) == "$ID_MAIN" ]] || bad "precondition: load.sh exit $RC, listed '$(listed_ids_now)'"
  sig_old=$NSIG; pid_old=$(hypr_pid)
  if [[ -n $pid_old ]]; then
    kill -KILL "$pid_old"
    for _ in $(seq 50); do [[ -d /proc/$pid_old ]] || break; sleep 0.1; done
  fi
  "$HS/stop.sh" > "$W/b/stop-kill.log" 2>&1
  bstart || { bad "start.sh failed after the kill"; done_case; return 0; }
  : > "$BF/notify.log"; : > "$BF/hyprctl.log"; : > "$BF/smoke.log"
  rl load.sh
  want_rc 0; want_strike "$ID_MAIN"; want_note critical "sem relatório de crash"; want_note normal "O build $ID_MAIN está bloqueado"
  want_absent "$ST/session"; no_load; want_listed ""
  done_case "killed $sig_old (pid $pid_old), new instance $NSIG"

  bcase guard-sigterm               # a normal stop: the plugin writes clean-exit, no strike
  NEXT_SO=${SALT[NREL + 1]}; id=$(id_of "$NEXT_SO")
  rl load.sh
  [[ $RC == 0 && $(listed_ids_now) == "$id" ]] || bad "precondition: load.sh exit $RC, listed '$(listed_ids_now)'"
  sig_old=$NSIG
  "$HS/stop.sh" > "$W/b/stop-term.log" 2>&1
  want_clean_exit "$id" "$sig_old"
  bstart || { bad "start.sh failed after the stop"; done_case; return 0; }
  : > "$BF/notify.log"; : > "$BF/hyprctl.log"; : > "$BF/smoke.log"
  rl load.sh
  want_rc 0; want_log "the previous session ($sig_old) ended cleanly with $id"; want_no_strike "$id"
  want_calls smoke smoke 0; want_calls hyprctl "plugin load $NEXT_SO" 1; want_listed "$id"
  rl unload.sh
  want_rc 0; want_listed ""
  done_case "stopped $sig_old with SIGTERM (stop.sh): '$id $sig_old' in clean-exit; loaded again in $NSIG"
}

cleanup() {
  local rc left
  trap - EXIT INT TERM HUP
  if (( STARTED )); then
    "$HS/stop.sh" > "$W/b/stop-final.log" 2>&1
    left=$(pgrep -af -- "$H/" || true)
    if [[ -n $left ]]; then res T9.stop FAIL "processes left: $(tr '\n' ';' <<< "$left")"
    else res T9.stop PASS "stop.sh left no process of instance $HARNESS_INSTANCE"; fi
  fi
  if (( FAILS )); then rc=1; else rc=0; fi
  [[ ${INTERRUPTED:-0} == 1 ]] && rc=130
  {
    echo "Omaspaces native T9 (build, load, recovery), $(date -Is)"
    [[ -n $BUILD_NOTE ]] && echo "builds: ${SO_MAIN:-none}; $BUILD_NOTE"
    (( ${#RES[@]} )) && printf '  %s\n' "${RES[@]}"
    if (( rc == 0 )); then echo "RESULT: PASS (${#RES[@]} checks)"; else echo "RESULT: FAIL ($FAILS of ${#RES[@]})"; fi
  } > "$SUMMARY"
  echo; cat "$SUMMARY"
  exit "$rc"
}
trap cleanup EXIT
trap 'INTERRUPTED=1; exit 130' INT TERM HUP

(( DO_FAKE )) && part_fake
if (( DO_REAL || DO_SYM )); then
  echo "t9: building the current tree (main, stub$( (( DO_REAL )) && echo ", $((NREL + 1)) salted ids"))..."
  build_main || res T9.build FAIL "build.sh failed on the current tree (see $W/builds.log)"
  (( DO_REAL )) && { build_stub || res T9.build-stub FAIL "the refusing test plugin did not build (see $W/builds.log)"; }
  if (( DO_REAL )) && [[ -n $SO_MAIN ]]; then
    build_salted $((NREL + 1)) || res T9.build-salted FAIL "a salted build failed (see $W/builds.log)"
  fi
fi
(( DO_SYM )) && part_symgate
(( DO_REAL )) && part_real
exit 0
