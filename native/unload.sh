#!/usr/bin/env bash
# unload.sh: unload the Omaspaces native build from the running Hyprland (rollback, design 5.4).
# Alt+Up falls back to the QML overview at once (the bind looks the Lua function up per press).
#
#   native/unload.sh            from the session, or from a TTY (the instance then comes from
#                               $ST/loaded-path, the one load.sh loaded into)
#
# It unloads the path load.sh recorded in $ST/loaded-path for this instance. Without one (a
# build loaded by hand), it finds the listed build's file among the compositor's mappings
# (/proc/<pid>/maps, omaspaces-native-<listed id>.so). Then it checks that the build is no
# longer listed, and removes loaded-path and this instance's session marker. The plugin's
# PLUGIN_EXIT appends "<id> <instance>" to $ST/clean-exit, so the next login does not read this
# session as a crash. Stopping loads at the next login is the kill switch, not this script:
#   touch ~/.local/state/omaspaces/native-disabled
# (load.sh also checks it again right before it loads, so it stops a load.sh still running.)
#
# The same knobs as load.sh replace the external effects in tests: OMASPACES_STATE_DIR,
# OMASPACES_INSTANCE, OMASPACES_HYPRLAND_LOCK, OMASPACES_PROC, OMASPACES_HYPRCTL, OMASPACES_NOTIFY.
# Log: appended to $ST/load.log. Exit status: 0 unloaded or nothing loaded; 1 failed.
set -Eeuo pipefail

ST="${OMASPACES_STATE_DIR:-${XDG_STATE_HOME:-${HOME:?}/.local/state}/omaspaces}"
PROC="${OMASPACES_PROC:-/proc}"
HYPRCTL="${OMASPACES_HYPRCTL:-hyprctl}"
NOTIFY="${OMASPACES_NOTIFY:-notify-send}"
LOG="$ST/load.log"
MAINPID=$BASHPID
SIG_RE='^[0-9a-f]{40}_[0-9]+_[0-9]+$'

if [[ -e /dev/fd/2 ]]; then exec 3>&2; else exec 3> /dev/null; fi   # the caller's stderr
say() { echo "$*"; { echo "unload.sh: $*" >&3; } 2> /dev/null || true; return 0; }
notify() { timeout 10 "$NOTIFY" -a Omaspaces -u "$1" "Omaspaces nativo" "$2" > /dev/null 2>&1 || echo "   (the notification failed)"; return 0; }
fail() { say "$1"; notify normal "unload.sh: $1"; exit 1; }
on_err() {
  local rc=$? line=$1
  trap - ERR
  [[ $BASHPID == "$MAINPID" ]] || exit "$rc"
  fail "falhou na linha $line (código $rc); ver $LOG"
}
trap 'on_err $LINENO' ERR

[[ $ST == /* ]] || fail "a pasta de estado '$ST' não é absoluta"
command -v jq > /dev/null || fail "falta o programa jq"
mkdir -p "$ST"
exec >> "$LOG" 2>&1
echo "== $(date -Is) unload.sh pid $$"

lp_his="" lp_path=""
if [[ -s $ST/loaded-path ]]; then read -r lp_his lp_path < "$ST/loaded-path" || true; fi
HIS="${OMASPACES_INSTANCE:-${HYPRLAND_INSTANCE_SIGNATURE:-$lp_his}}"
[[ $HIS =~ $SIG_RE ]] || fail "não sei qual é a instância do Hyprland (sem HYPRLAND_INSTANCE_SIGNATURE nem $ST/loaded-path)"
if [[ -n $lp_his && $lp_his != "$HIS" ]]; then
  echo "loaded-path belongs to another instance ($lp_his): ignored"
  lp_path=""
fi
export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
hctl() { HYPRLAND_INSTANCE_SIGNATURE="$HIS" "$HYPRCTL" "$@"; }
listed_ids() {   # as in load.sh
  local out descs d
  out=$(hctl -j plugin list 2>&1) || { echo "   hyprctl -j plugin list failed: ${out:0:200}" >&2; return 2; }
  descs=$(jq -r 'if type == "array" then .[] | select(.name == "omaspaces-native") | (.description // "") else error("not a list") end' <<< "$out" 2> /dev/null) \
    || { echo "   unreadable plugin list: ${out:0:200}" >&2; return 2; }
  [[ -n $descs ]] || return 0
  while IFS= read -r d; do
    if [[ $d =~ build\ ([0-9a-f]{12}) ]]; then echo "${BASH_REMATCH[1]}"; else echo unknown; fi
  done <<< "$descs"
}
# Removes loaded-path if it is this instance's, and session if it names this instance.
forget() {
  if [[ $lp_his == "$HIS" || -z $lp_his ]]; then rm -f "$ST/loaded-path"; fi
  local kind="" sid="" shis=""
  if [[ -s $ST/session ]]; then read -r kind sid shis _ < "$ST/session" || true; fi
  if [[ $shis == "$HIS" ]]; then rm -f "$ST/session"; fi
  return 0
}

ids=$(listed_ids) || fail "o Hyprland ($HIS) não respondeu"
if [[ -z $ids ]]; then
  forget
  say "nenhum build do Omaspaces nativo está carregado; nada feito"
  exit 0
fi
path=$lp_path
if [[ -z $path ]]; then
  # A build loaded without load.sh: its file among the compositor's mappings (a file deleted
  # since, by build.sh keeping only two builds, shows as "<path> (deleted)").
  lock="${OMASPACES_HYPRLAND_LOCK:-$XDG_RUNTIME_DIR/hypr/$HIS/hyprland.lock}"
  pid=$(sed -n 1p "$lock" 2> /dev/null || true)
  if [[ $pid =~ ^[0-9]+$ && -r $PROC/$pid/maps && $(wc -l <<< "$ids") -eq 1 && $ids != unknown ]]; then
    mapfile -t cand < <(awk -v want="omaspaces-native-$ids.so" '{
        p = $0; sub(/ \(deleted\)$/, "", p); sub(/^[^\/]*/, "", p)
        n = split(p, a, "/"); if (n > 1 && a[n] == want) print p }' "$PROC/$pid/maps" | sort -u)
    if (( ${#cand[@]} == 1 )); then path=${cand[0]}; echo "path from $PROC/$pid/maps: $path"; fi
  fi
  [[ -n $path ]] || fail "o build $(tr '\n' ' ' <<< "$ids" | sed 's/ $//') está carregado mas o caminho é desconhecido (sem $ST/loaded-path)"
fi
out=$(hctl plugin unload "$path" 2>&1 || true)
echo "unload $path: $out"
if ! ids2=$(listed_ids); then fail "o Hyprland não respondeu depois de descarregar"; fi
[[ -z $ids2 ]] || fail "o build $(tr '\n' ' ' <<< "$ids2" | sed 's/ $//') continua carregado (${out:-sem resposta})"
forget
say "build $(tr '\n' ' ' <<< "$ids" | sed 's/ $//') descarregado; Alt+Up usa o QML"
notify low "Build $(tr '\n' ' ' <<< "$ids" | sed 's/ $//') descarregado; Alt+Up usa o QML."
exit 0
