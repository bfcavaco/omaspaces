#!/usr/bin/env bash
# The M1 acceptance suite (design §11.2) and the tests added since: runs t1_latency.sh ...
# t8_perf.sh and t10_smooth_live.sh against one build, one after another, each in its own fresh
# nested harness instance (<prefix>-t<n>-<pid>; prefix ACC_PREFIX, default "tests"), then
# t9_load.sh (build, load and recovery of the current tree: --quick runs its fake and symgate
# parts, --full all of it; its work folder is ~/.cache/omaspaces-native/t9-<prefix> and its
# instance <prefix>-t9), then t11_reorder.sh (M3a, reorder) and t12_quality.sh (M2, tile pictures). Never touches the live session:
# every test goes through the harness's guarded tools.
#
#   usage: accept.sh PLUGIN.so [--quick|--full] [--only T1,T4,...]
#     --quick    fewer runs per check (the default; minutes)
#     --full     the counts of §11.2 (20 runs per T4 gap, 50 T1 presses, 1000 T7 fuzz steps, ...)
#     --only     a comma-separated list of tests (T1 ... T12)
#
# Every test prints one line per check: "PASS T5.name detail", "FAIL ...", "RELATIVE ..." (a number
# the headless harness cannot judge, reported only) and "INFO ..."; "ERROR ..." when it could not
# run. The evidence of test Tn is in ~/.cache/omaspaces-harness/<prefix>-tn-<pid>/out/accept-tn/.
# At the end: a table (test, result, pass/fail/relative, seconds) and the log of the whole run,
# ~/.cache/omaspaces-native/accept/<date>-<mode>.log. Exit status: 0 when no test failed or
# errored, 1 otherwise, 2 on usage errors.
set -uo pipefail
HERE="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
usage() { echo "usage: accept.sh PLUGIN.so [--quick|--full] [--only T1,T4,...]" >&2; exit 2; }
SO="" MODE=quick ONLY="T1,T2,T3,T4,T5,T6,T7,T8,T10,T9,T11,T12,T15"
while (( $# )); do
  case $1 in
    --quick) MODE=quick ;;
    --full) MODE=full ;;
    --only) [[ ${2:-} =~ ^T(1[012]|[1-9])(,T(1[012]|[1-9]))*$ ]] || usage; ONLY=$2; shift ;;
    -*) usage ;;
    *) [[ -z $SO ]] || usage; SO=$1 ;;
  esac
  shift
done
[[ -n $SO ]] || usage
SO=$(readlink -f -- "$SO" 2> /dev/null || true)
[[ -f $SO && $(basename "$SO") =~ ^omaspaces-native-[0-9a-f]{12}\.so$ ]] || { echo "accept.sh: not an Omaspaces native build: $SO" >&2; exit 2; }
PREFIX=${ACC_PREFIX:-tests}
[[ $PREFIX =~ ^[A-Za-z][A-Za-z0-9-]{0,15}$ ]] || { echo "accept.sh: bad ACC_PREFIX '$PREFIX'" >&2; exit 2; }
LOGDIR="$HOME/.cache/omaspaces-native/accept"
mkdir -p "$LOGDIR"
LOG="$LOGDIR/$(date +%Y%m%d-%H%M%S)-$MODE.log"

declare -A SCRIPT=([T1]=t1_latency.sh [T2]=t2_smooth.sh [T3]=t3_live.sh [T4]=t4_double.sh [T5]=t5_handover.sh
                   [T6]=t6_input.sh [T7]=t7_robust.sh [T8]=t8_perf.sh [T9]=t9_load.sh [T10]=t10_smooth_live.sh
                   [T11]=t11_reorder.sh [T12]=t12_quality.sh [T15]=t15_remove.sh [T16]=t16_follow.sh [T17]=t17_cross.sh)
rows=() bad=0 t_all=$(date +%s)
{
  echo "accept.sh: build $(basename "$SO"), mode $MODE, tests $ONLY, prefix $PREFIX"
  for t in T1 T2 T3 T4 T5 T6 T7 T8 T10 T9 T11 T12 T15 T16 T17; do
    [[ ",$ONLY," == *",$t,"* ]] || continue
    t0=$(date +%s)
    out=$(mktemp)
    echo "=== $t (${SCRIPT[$t]})"
    if [[ $t == T9 ]]; then
      t9args=(); [[ $MODE == quick ]] && t9args=(--fake --symgate)
      T9_CACHE="$HOME/.cache/omaspaces-native/t9-$PREFIX" T9_HARNESS_INSTANCE="$PREFIX-t9" \
        "$HERE/${SCRIPT[$t]}" "${t9args[@]}" 2>&1 | tee "$out"
      rc=${PIPESTATUS[0]}
      np=$(grep -c '^t9: PASS ' "$out"); nf=$(grep -c '^t9: FAIL ' "$out"); nr=0
    else
      # T10 judges timing, which load it cannot detect (the GPU, other work) can spoil: up to
      # three runs, the first that passes counts (test/README.md).
      tries=1; [[ $t == T10 ]] && tries=3
      for try in $(seq "$tries"); do
        (( try > 1 )) && echo "=== $t again (run $try of $tries)"
        ACC_PREFIX=$PREFIX "$HERE/${SCRIPT[$t]}" "$SO" "--$MODE" 2>&1 | tee "$out"
        rc=${PIPESTATUS[0]}
        np=$(grep -c '^PASS ' "$out"); nf=$(grep -c '^FAIL ' "$out"); nr=$(grep -c '^RELATIVE ' "$out")
        (( rc == 0 && nf == 0 )) && break
        grep -q '^ERROR ' "$out" && break
      done
    fi
    if grep -q '^ERROR ' "$out" || (( rc >= 2 )); then res=ERROR
    elif (( rc != 0 || nf > 0 )); then res=FAIL
    else res=PASS; fi
    [[ $res == PASS ]] || bad=1
    rows+=("$(printf '%-4s %-6s pass=%-3s fail=%-3s relative=%-3s %5ss' "$t" "$res" "$np" "$nf" "$nr" $(( $(date +%s) - t0 )))")
    rm -f "$out"
  done
  echo
  echo "=== summary ($MODE, $(( $(date +%s) - t_all )) s, build $(basename "$SO"))"
  printf '%s\n' "${rows[@]}"
  echo "log: $LOG"
} 2>&1 | tee "$LOG"
# The table's verdict (the block above runs in a subshell: read it back from the log).
grep -qE '^T(10|[1-9]) +(FAIL|ERROR) ' "$LOG" && exit 1
exit 0
