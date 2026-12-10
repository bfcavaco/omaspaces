#!/usr/bin/env bash
# load.sh: load Omaspaces native into the running Hyprland at login (design 5.3, 5.4, 10.11, A.7).
#
# Started in the background by the Hyprland autostart:
#   o.exec_on_start("/home/bfcavaco/Work/OMASPACES/native/load.sh")
# Every refusal sends a desktop notification and leaves Alt+Up without an overview. Nothing
# is loaded unless every step below passes. Log: $ST/load.log (rotated at 1 MB, one old copy).
#
#   0. One load.sh at a time (flock on $ST/load.lock; a second one exits). The state files
#      must be plain readable and writable files (a broken state folder refuses everything).
#   1. Crash-loop guard. $ST/session holds "<loading|loaded> <id> <instance> <boot-id> <time>",
#      written around the load (step 7). The plugin appends "<id> <instance>" to
#      $ST/clean-exit when it is unloaded and when Hyprland exits. If session names another
#      (previous) instance and clean-exit has no such line, that session ended uncleanly with
#      our build in it. Then the newest Hyprland crash report newer than session decides, by
#      its Backtrace: section only (the "Log tail:" after it may mention our file):
#        - a frame names omaspaces-native-, the report has no backtrace, or there is no
#          report at all (a hang, a forced power-off)  -> the id goes into $ST/strikes;
#        - a frame names another plugin (an unversioned .so outside /usr and /lib that is
#          not ours: titlebars.so in report 1364, for example)  -> someone else crashed: no
#          strike;
#        - only Hyprland and system frames  -> the crash may still be ours (a render element
#          or texture we released early, drawn later by Hyprland, unwinds through Hyprland
#          only): "<id> <instance>" goes into $ST/hl-crashes, and the second such crash of
#          the same id strikes it (IN-04).
#      A struck id is never loaded again; a new id gets a new chance. Clear a strike with:
#        sed -i '/^<id>$/d' ~/.local/state/omaspaces/strikes
#      This runs before the kill switch (unlike the order in design 5.3), so the verdict is
#      about the session that just ended even when the kill switch was on in between; it only
#      updates strikes and removes session, and never loads anything.
#   2. Kill switch: $ST/native-disabled exists -> nothing is loaded (also from a TTY:
#      touch ~/.local/state/omaspaces/native-disabled). Checked again right before the load,
#      so touching it while the build or the smoke test runs also stops this run.
#   3. Staleness gates, with the compositor's pid from its hyprland.lock (the autostart can run
#      before Hyprland writes it, so it is waited for): /proc/<pid>/exe is
#      $HYPRLAND_BIN and not "(deleted)"; no libaquamarine/libhypr* mapping is "(deleted)";
#      the GNU build-id of the running exe equals the installed one; hyprctl's abiHash equals
#      the one built from version.h; pkg-config and the mapped library file names carry the
#      exact versions of version.h.
#   4. Build (build.sh rebuilds only when the id changed); a struck id stops here.
#   5. Smoke test in a fresh nested harness (test/smoke.sh, instance smoke-<this pid>), once
#      per id: exit 0 records the id in $ST/smoke-ok, exit 1 strikes it, any other exit (the
#      harness could not run, a timeout) refuses this time without a strike. After a timeout
#      the smoke instance is stopped with the harness's stop.sh.
#   6. One instance: if omaspaces-native is listed with this id, stop; with another id, unload
#      it only by the path $ST/loaded-path records for this instance, and check it is gone.
#   7. Load and verify: a stale "<id> <instance>" line is dropped from clean-exit, session =
#      "loading ...", hyprctl plugin load, then the plugin list must show this id. Only then
#      session = "loaded ..." and loaded-path = "<instance> <so>". If it is not listed
#      (PLUGIN_INIT refused, or dlopen failed) the id is struck at once and session is
#      removed, so the next login does not read it as a crash.
#
# Every external effect can be replaced, for tests (native/test/t9_load.sh). The defaults are
# the ones for the real login:
#   OMASPACES_STATE_DIR      state folder              ${XDG_STATE_HOME:-$HOME/.local/state}/omaspaces
#   OMASPACES_CRASH_DIR      Hyprland crash reports    ${XDG_CACHE_HOME:-$HOME/.cache}/hyprland
#   OMASPACES_INSTANCE       Hyprland instance         $HYPRLAND_INSTANCE_SIGNATURE
#   OMASPACES_HYPRLAND_LOCK  its lock file (pid)       ${XDG_RUNTIME_DIR:-/run/user/<uid>}/hypr/<instance>/hyprland.lock
#   OMASPACES_PROC           proc file system          /proc
#   OMASPACES_HYPRLAND_BIN   the installed compositor  /usr/bin/Hyprland
#   OMASPACES_VERSION_H      the headers' version.h    /usr/include/hyprland/src/version.h
#   OMASPACES_HYPRCTL        hyprctl, run with HYPRLAND_INSTANCE_SIGNATURE=<instance>    hyprctl
#   OMASPACES_NOTIFY         notifier, called with notify-send's arguments               notify-send
#   OMASPACES_READELF        readelf                                                     readelf
#   OMASPACES_PKG_CONFIG     pkg-config                                                  pkg-config
#   OMASPACES_BUILD          build command, prints the .so path last                     <here>/build.sh
#   OMASPACES_SMOKE          smoke test command, gets the .so path                       <here>/test/smoke.sh
#   OMASPACES_SMOKE_STOP     stops the smoke instance after a timeout                    <here>/test/harness/stop.sh
#   OMASPACES_SMOKE_TIMEOUT  seconds before the smoke test is stopped                    900
#   OMASPACES_LOAD_WAIT      seconds to wait for the plugin to be listed after the load  3
#   OMASPACES_LOCK_WAIT      seconds to wait for the compositor's lock file at login     15
# The smoke command gets OMASPACES_SMOKE_INSTANCE=smoke-<pid of this script> (the harness
# instance it must use) and HARNESS_INSTANCE of the same value for the stop command.
# Exit status: 0 loaded, already loaded, or refused by a rule; 1 an error.
set -Eeuo pipefail

SRC="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
ST="${OMASPACES_STATE_DIR:-${XDG_STATE_HOME:-${HOME:?}/.local/state}/omaspaces}"
CRASH_DIR="${OMASPACES_CRASH_DIR:-${XDG_CACHE_HOME:-${HOME:?}/.cache}/hyprland}"
PROC="${OMASPACES_PROC:-/proc}"
HYPRLAND_BIN="${OMASPACES_HYPRLAND_BIN:-/usr/bin/Hyprland}"
VERSION_H="${OMASPACES_VERSION_H:-/usr/include/hyprland/src/version.h}"
HYPRCTL="${OMASPACES_HYPRCTL:-hyprctl}"
NOTIFY="${OMASPACES_NOTIFY:-notify-send}"
READELF="${OMASPACES_READELF:-readelf}"
PKG_CONFIG="${OMASPACES_PKG_CONFIG:-pkg-config}"
BUILD="${OMASPACES_BUILD:-$SRC/build.sh}"
SMOKE="${OMASPACES_SMOKE:-$SRC/test/smoke.sh}"
SMOKE_STOP="${OMASPACES_SMOKE_STOP:-$SRC/test/harness/stop.sh}"
SMOKE_TIMEOUT="${OMASPACES_SMOKE_TIMEOUT:-900}"
LOAD_WAIT="${OMASPACES_LOAD_WAIT:-3}"
LOCK_WAIT="${OMASPACES_LOCK_WAIT:-15}"
HIS="${OMASPACES_INSTANCE:-${HYPRLAND_INSTANCE_SIGNATURE:-}}"
SMOKE_INSTANCE="smoke-$$"
LOG="$ST/load.log"
MAINPID=$BASHPID
SIG_RE='^[0-9a-f]{40}_[0-9]+_[0-9]+$'

# fd 3: the caller's stderr (a terminal when run by hand: the notes are printed there too).
if [[ -e /dev/fd/2 ]]; then exec 3>&2; else exec 3> /dev/null; fi

# Notification and log line; $1 = low|normal|critical. Never fails, never waits long.
note() {
  local urgency=$1; shift
  echo "note[$urgency]: $*"
  timeout 10 "$NOTIFY" -a Omaspaces -u "$urgency" "Omaspaces nativo" "$*" > /dev/null 2>&1 || echo "   (the notification failed)"
  if [[ -t 3 ]]; then echo "load.sh: $*" >&3; fi
  return 0
}
on_err() {
  local rc=$? line=$1
  trap - ERR
  [[ $BASHPID == "$MAINPID" ]] || exit "$rc"   # only the main shell reports
  note critical "load.sh falhou (linha $line, código $rc); ver $LOG. Alt+Up fica sem o mosaico."
  exit "$rc"
}
trap 'on_err $LINENO' ERR

[[ $ST == /* ]] || { note normal "load.sh: a pasta de estado '$ST' não é absoluta; nada feito."; exit 1; }
[[ $SMOKE_TIMEOUT =~ ^[1-9][0-9]*$ && $LOAD_WAIT =~ ^[0-9]+$ && $LOCK_WAIT =~ ^[0-9]+$ ]] \
  || { note normal "load.sh: OMASPACES_SMOKE_TIMEOUT, OMASPACES_LOAD_WAIT ou OMASPACES_LOCK_WAIT inválido; nada feito."; exit 1; }
for t in jq flock timeout awk sed grep stat date; do
  command -v "$t" > /dev/null || { note normal "load.sh: falta o programa $t; nada feito."; exit 1; }
done
mkdir -p "$ST"
if [[ -f $LOG && $(stat -c %s "$LOG") -gt 1000000 ]]; then mv -f "$LOG" "$LOG.1"; fi
exec >> "$LOG" 2>&1
echo "== $(date -Is) load.sh pid $$ instance ${HIS:-?}"
echo "   state=$ST crash_dir=$CRASH_DIR proc=$PROC hyprctl=$HYPRCTL notify=$NOTIFY build=$BUILD smoke=$SMOKE"

# Writes "$2" as the whole content of $ST/$1, atomically.
put() { printf '%s\n' "$2" > "$ST/.$1.tmp"; mv -f "$ST/.$1.tmp" "$ST/$1"; }
# 0 when file $1 has the exact line $2; 1 when not, or when the file does not exist.
has_line() { [[ -e $1 ]] || return 1; grep -qxF -- "$2" "$1"; }
strike() {  # id why
  has_line "$ST/strikes" "$1" || echo "$1" >> "$ST/strikes"
  echo "strike: $1 ($2)"
}
hctl() { HYPRLAND_INSTANCE_SIGNATURE="$HIS" "$HYPRCTL" "$@"; }
bid() { "$READELF" -n "$1" 2> /dev/null | sed -n 's/.*Build ID: //p' | head -n1 || true; }
# Prints the ids of the listed omaspaces-native builds, one per line ("unknown" when the
# description carries none). Status 2 if the list cannot be read.
listed_ids() {
  local out descs d
  out=$(hctl -j plugin list 2>&1) || { echo "   hyprctl -j plugin list failed: ${out:0:200}" >&2; return 2; }
  descs=$(jq -r 'if type == "array" then .[] | select(.name == "omaspaces-native") | (.description // "") else error("not a list") end' <<< "$out" 2> /dev/null) \
    || { echo "   unreadable plugin list: ${out:0:200}" >&2; return 2; }
  [[ -n $descs ]] || return 0
  while IFS= read -r d; do
    if [[ $d =~ build\ ([0-9a-f]{12}) ]]; then echo "${BASH_REMATCH[1]}"; else echo unknown; fi
  done <<< "$descs"
}
kill_switch() {
  if [[ -e $ST/native-disabled ]]; then
    echo "kill switch: $ST/native-disabled${1:+ ($1)}"
    note low "Omaspaces nativo desligado ($ST/native-disabled existe); Alt+Up fica sem o mosaico."
    exit 0
  fi
}

# 0. One load.sh at a time. The lock fd (and fd 3) are closed for the long-running children.
exec 9> "$ST/load.lock"
if ! flock -n 9; then
  note low "load.sh já está a correr; esta execução não faz nada."
  exit 0
fi
for f in session clean-exit strikes smoke-ok loaded-path hl-crashes unload-counts; do
  if [[ -e $ST/$f || -L $ST/$f ]] && ! [[ -f $ST/$f && ! -L $ST/$f && -r $ST/$f && -w $ST/$f ]]; then
    note critical "Não carregado: $ST/$f não é um ficheiro normal com leitura e escrita; corrige-o à mão."
    exit 1
  fi
done

if [[ ! $HIS =~ $SIG_RE ]]; then
  note normal "Não carregado: sem instância do Hyprland válida (HYPRLAND_INSTANCE_SIGNATURE='$HIS')."
  exit 1
fi

# 1. Crash-loop guard.
if [[ -s $ST/session ]]; then
  s_kind="" s_id="" s_his=""
  read -r s_kind s_id s_his _ < "$ST/session" || true
  if [[ ! $s_kind =~ ^(loading|loaded)$ || ! $s_id =~ ^[0-9a-f]{12}$ || ! $s_his =~ $SIG_RE ]]; then
    echo "guard: unreadable session file ($(head -c 200 "$ST/session" | tr '\n' ' ')), removed"
    rm -f "$ST/session"
  elif [[ $s_his == "$HIS" ]]; then
    echo "guard: the session file is this instance's ($s_kind $s_id): a rerun, nothing to judge"
  else
    if has_line "$ST/clean-exit" "$s_id $s_his"; then
      echo "guard: the previous session ($s_his) ended cleanly with $s_id"
    else
      newest=""
      for r in "$CRASH_DIR"/hyprlandCrashReport*.txt; do
        if [[ -f $r && $r -nt $ST/session ]] && [[ -z $newest || $r -nt $newest ]]; then newest=$r; fi
      done
      # Only the Backtrace: section counts: its frames are indented, and the next section
      # ("Log tail:", the compositor's last log lines) may well mention our file name. A frame
      # is "<tab>#N | MODULE(symbol+off) [addr]"; another plugin's MODULE is an unversioned .so
      # outside /usr and /lib (a GPU driver there, such as libgallium-*.so, counts as system).
      # Status 0 a frame names us, 3 a frame names another plugin, 1 Hyprland and system
      # frames only, 2 no backtrace section.
      verdict=0
      if [[ -n $newest ]]; then
        awk '/^Backtrace:/ { s = 1; b = 1; next }
             b && /^[^ \t]/ { b = 0 }
             b && /omaspaces-native-/ { f = 1; exit }
             b && /^[ \t]+#[0-9]+ \| / { m = $0; sub(/^[ \t]+#[0-9]+ \| /, "", m); sub(/[( ].*$/, "", m); if (m ~ /\.so$/ && m !~ /^\/(usr|lib)/) o = 1 }
             END { exit f ? 0 : (o ? 3 : (s ? 1 : 2)) }' "$newest" || verdict=$?
      fi
      if (( verdict == 3 )); then
        echo "guard: the previous session ($s_his) crashed; the backtrace of $newest names another plugin, not us: no strike"
        note low "A sessão anterior terminou com um crash noutro plugin ($(basename "$newest")); o build $s_id não foi bloqueado."
      elif (( verdict == 1 )) && ! grep -q "^$s_id " "$ST/hl-crashes" 2> /dev/null; then
        echo "$s_id $s_his" >> "$ST/hl-crashes"
        echo "guard: the previous session ($s_his) crashed; the backtrace of $newest has Hyprland frames only: first for $s_id, no strike"
        note normal "A sessão anterior terminou com um crash ($(basename "$newest")) cujo backtrace não mostra o Omaspaces nativo; se voltar a acontecer com o build $s_id, esse build fica bloqueado."
      else
        if [[ -z $newest ]]; then why="sem relatório de crash"
        elif (( verdict == 0 )); then why="o relatório $(basename "$newest") aponta para ele"
        elif (( verdict == 1 )); then why="segundo crash só com o Hyprland no backtrace ($(basename "$newest"))"
        else why="o relatório $(basename "$newest") não tem backtrace"; fi
        if (( verdict == 1 )); then echo "$s_id $s_his" >> "$ST/hl-crashes"; fi
        strike "$s_id" "the previous session $s_his ended without clean-exit: $why"
        note critical "A sessão anterior terminou sem fecho limpo com o build $s_id ($why); esse build não volta a ser carregado."
      fi
    fi
    rm -f "$ST/session"
  fi
fi
# clean-exit and unload-counts get a line per unload, hl-crashes one per Hyprland-only crash;
# keep them short.
for f in clean-exit hl-crashes unload-counts; do
  if [[ -f $ST/$f && $(wc -l < "$ST/$f") -gt 1000 ]]; then
    tail -n 200 "$ST/$f" > "$ST/.$f.tmp"; mv -f "$ST/.$f.tmp" "$ST/$f"
  fi
done

# 2. Kill switch.
kill_switch

# 3. Staleness gates.
LOCK="${OMASPACES_HYPRLAND_LOCK:-${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/hypr/$HIS/hyprland.lock}"
for (( i = 0; i <= LOCK_WAIT * 10; i++ )); do
  pid=$(sed -n 1p "$LOCK" 2> /dev/null || true)
  if [[ $pid =~ ^[0-9]+$ && -d $PROC/$pid ]]; then break; fi
  if (( i == 0 )); then echo "gates: waiting up to ${LOCK_WAIT}s for $LOCK"; fi
  if (( i < LOCK_WAIT * 10 )); then sleep 0.1; fi
done
if [[ ! $pid =~ ^[0-9]+$ || ! -d $PROC/$pid ]]; then
  note normal "Não carregado: o processo do Hyprland não foi encontrado ($LOCK)."
  exit 1
fi
ver() { sed -n "s/^#define $1 *\"\(.*\)\".*/\1/p" "$VERSION_H" | head -n1; }
mm() { ver "$1" | cut -d. -f1,2; }
stale=()
exe=$(readlink "$PROC/$pid/exe" 2> /dev/null || true)
if [[ $exe == "$HYPRLAND_BIN (deleted)" ]]; then
  stale+=("o executável do Hyprland foi atualizado")
elif [[ $exe != "$HYPRLAND_BIN" ]]; then
  stale+=("o compositor não é $HYPRLAND_BIN (${exe:-?})")
fi
maps=$(cat "$PROC/$pid/maps" 2> /dev/null || true)
[[ -n $maps ]] || stale+=("sem acesso a $PROC/$pid/maps")
deleted=$(grep -oE '/[^ ]*/lib(aquamarine|hypr[a-z]*)\.so[^ ]* \(deleted\)$' <<< "$maps" | sed 's/ (deleted)$//' | sort -u | tr '\n' ' ' || true)
[[ -z $deleted ]] || stale+=("bibliotecas do Hyprland atualizadas: ${deleted% }")
b_run=$(bid "$PROC/$pid/exe")
b_inst=$(bid "$HYPRLAND_BIN")
[[ -n $b_run && $b_run == "$b_inst" ]] || stale+=("build-id diferente (${b_run:-?} != ${b_inst:-?})")
abi="?"
if [[ ! -r $VERSION_H ]]; then
  stale+=("$VERSION_H não existe")
else
  abi="$(ver GIT_COMMIT_HASH)_aq_$(mm AQUAMARINE_VERSION)_hu_$(mm HYPRUTILS_VERSION)_hg_$(mm HYPRGRAPHICS_VERSION)_hc_$(mm HYPRCURSOR_VERSION)_hlg_$(mm HYPRLANG_VERSION)"
  got=$(hctl -j version 2> /dev/null | jq -r '.abiHash // empty' 2> /dev/null || true)
  [[ -n $got && $got == "$abi" ]] || stale+=("abiHash diferente (${got:-sem resposta} != $abi)")
  for d in aquamarine:AQUAMARINE hyprutils:HYPRUTILS hyprgraphics:HYPRGRAPHICS hyprlang:HYPRLANG hyprcursor:HYPRCURSOR; do
    name=${d%%:*}
    v=$(ver "${d#*:}_VERSION")
    if [[ ! $v =~ ^[0-9]+(\.[0-9]+)+$ ]]; then stale+=("$name: versão em falta em version.h"); continue; fi
    pv=$("$PKG_CONFIG" --modversion "$name" 2> /dev/null || true)
    [[ $pv == "$v" ]] || stale+=("$name: pkg-config ${pv:-?} != version.h $v")
    grep -qE "/lib$name\.so\.${v//./\\.}\$" <<< "$maps" || stale+=("$name: biblioteca carregada != version.h $v")
  done
fi
if (( ${#stale[@]} )); then
  printf 'stale: %s\n' "${stale[@]}"
  joined=$(printf '%s; ' "${stale[@]}")
  note normal "Não carregado: ${joined%; }. Entra de novo na sessão depois da atualização."
  exit 0
fi
echo "gates: ok (pid $pid, abiHash $abi, build-id $b_run)"

# 4. Build (only when the id changed); a struck id stops here.
echo "build: $BUILD"
if ! so_out=$(env -u OMASPACES_BUILD_SALT "$BUILD" 9>&- 3>&-); then   # the real id, never a test salt
  note normal "Não carregado: a compilação falhou; ver $LOG. Alt+Up fica sem o mosaico."
  exit 1
fi
so=$(tail -n1 <<< "$so_out")
if [[ ! -f $so || ! $(basename "$so") =~ ^omaspaces-native-([0-9a-f]{12})\.so$ ]]; then
  note normal "Não carregado: a compilação não deu um build válido ('$so'); ver $LOG."
  exit 1
fi
id=${BASH_REMATCH[1]}
echo "build: $so"
if has_line "$ST/strikes" "$id"; then
  note normal "O build $id está bloqueado ($ST/strikes, ver o README); não foi carregado. Alt+Up fica sem o mosaico."
  exit 0
fi

# 5. Smoke test in a fresh nested harness, once per id.
fresh=0
if has_line "$ST/smoke-ok" "$id"; then
  echo "smoke: $id passed before"
else
  echo "smoke: $SMOKE $so (instance $SMOKE_INSTANCE, timeout ${SMOKE_TIMEOUT} s)"
  rc=0
  OMASPACES_SMOKE_INSTANCE=$SMOKE_INSTANCE timeout --kill-after=30 "$SMOKE_TIMEOUT" "$SMOKE" "$so" 9>&- 3>&- || rc=$?
  echo "smoke: exit $rc"
  if (( rc == 124 || rc == 137 )); then   # timed out: its own cleanup may not have run
    echo "smoke: stopping instance $SMOKE_INSTANCE"
    HARNESS_INSTANCE=$SMOKE_INSTANCE timeout 120 "$SMOKE_STOP" 9>&- 3>&- || echo "   stop exit $?"
  fi
  case $rc in
    0) echo "$id" >> "$ST/smoke-ok"; fresh=1 ;;
    1) strike "$id" "the smoke test failed"
       note critical "O build $id falhou o teste no harness e foi bloqueado; não foi carregado. Ver $LOG. Alt+Up fica sem o mosaico."
       exit 0 ;;
    *) note normal "Não foi possível testar o build $id no harness (código $rc); não foi carregado. Ver $LOG."
       exit 0 ;;
  esac
fi

# The build and the smoke test take a while: the kill switch may have been set meanwhile.
kill_switch "set during this run"

# 6. One instance: an older build of ours is unloaded only by a path recorded for this instance.
if ! ids=$(listed_ids); then
  note normal "Não carregado: o Hyprland não respondeu à lista de plugins."
  exit 1
fi
if [[ -n $ids ]]; then
  if grep -qxF "$id" <<< "$ids"; then
    echo "already loaded: $id"
    note low "O build $id já está carregado."
    exit 0
  fi
  lp_his="" lp_path=""
  if [[ -s $ST/loaded-path ]]; then read -r lp_his lp_path < "$ST/loaded-path" || true; fi
  if [[ $lp_his != "$HIS" || -z $lp_path ]]; then
    note normal "Outro build ($(tr '\n' ' ' <<< "$ids" | sed 's/ $//')) está carregado e o caminho é desconhecido; nada feito."
    exit 0
  fi
  out=$(hctl plugin unload "$lp_path" 2>&1 || true)
  echo "unload $lp_path: $out"   # its PLUGIN_EXIT writes clean-exit
  if ! ids=$(listed_ids) || [[ -n $ids ]]; then
    note normal "O build anterior ($lp_path) não foi descarregado (${out:-sem resposta}); nada feito."
    exit 1
  fi
  rm -f "$ST/loaded-path"
fi

# 7. Load and verify; the session marker brackets the load. A "<id> <instance>" line already
#    in clean-exit is from an earlier load of this id into this instance: only this load's
#    exit may write it now.
if has_line "$ST/clean-exit" "$id $HIS"; then
  grep -vxF -- "$id $HIS" "$ST/clean-exit" > "$ST/.clean-exit.tmp" || true
  mv -f "$ST/.clean-exit.tmp" "$ST/clean-exit"
  echo "clean-exit: dropped the line of an earlier load of $id into this instance"
fi
boot=$(cat "$PROC/sys/kernel/random/boot_id" 2> /dev/null || echo unknown)
put session "loading $id $HIS $boot $(date +%s)"
out=$(hctl plugin load "$so" 2>&1 || true)
echo "load $so: $out"
listed=0 readable=0
for (( i = 0; i <= LOAD_WAIT * 10; i++ )); do
  if ids=$(listed_ids); then
    readable=1
    if grep -qxF "$id" <<< "$ids"; then listed=1; break; fi
  fi
  if (( i < LOAD_WAIT * 10 )); then sleep 0.1; fi
done
if (( ! listed )); then
  if (( ! readable )); then
    note normal "Não foi possível confirmar o carregamento do build $id (o Hyprland não respondeu)."
    exit 1
  fi
  strike "$id" "not listed after the load: $out"
  rm -f "$ST/session"
  note critical "O build $id não ficou carregado (${out:0:160}); foi bloqueado. Ver o log do Hyprland. Alt+Up fica sem o mosaico."
  exit 1
fi
put session "loaded $id $HIS $boot $(date +%s)"
put loaded-path "$HIS $so"
echo "loaded: $id ($so)"
if (( fresh )); then note low "Build $id carregado (passou o teste no harness)."; fi
if [[ -t 3 ]]; then echo "load.sh: build $id carregado" >&3; fi
exit 0
