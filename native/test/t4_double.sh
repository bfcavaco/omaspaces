#!/usr/bin/env bash
# T4 double press (design §11.2, R4): a second Alt+Up at 0, 8, 17, 50, 100, 150 and 300 ms, and
# a triple press at 0, 50 and 100 ms; --quick 2 runs each, --full 20 runs each (§11.2).
# Scene m1 (3 outputs, 5 tiles each), every client frozen (SIGSTOP), cursor invisible. Per run:
#   end      the run ends in the right state (CLOSED after a double, OPEN after a triple) within
#            the §6.4 time + 1 refresh, measured from the last toggle's key stamp to the transition
#            (double: max(refresh, close_ms·(1-e0)); triple: max(refresh, open_ms·e0); e0 = e at
#            that toggle)
#   screen   0.6 s after the end, all 3 outputs equal the reference shot of that state (closed
#            desktop, or the open overview) pixel for pixel; the open overview may differ by 1
#            level on at most 8 pixels (the corner flake, docs/status.md), reported in the line
#   no-draw  nothing is drawn after CLOSED (no later frame shows overview content)
#   e        e is continuous: delta-e between consecutive frames follows the curve at the plugin's
#            predicted times (presented.py), so no toggle makes e jump
# One PASS/FAIL line per case and check, with the worst run; the per-run table is in
# $EV/runs.tsv and the shots of failing runs are kept.
#   usage: t4_double.sh PLUGIN.so [--quick|--full]
set -uo pipefail
source "$(dirname "$(readlink -f "$0")")/lib/acc.sh"
acc_init T4 "$@"
RUNS=2; [[ $MODE == full ]] && RUNS=20

acc_scene m1
acc_load
move 3840 300 > /dev/null 2>&1    # pointer parked on NESTED-2's empty top (no tile, no hover)
hc dispatch 'hl.dsp.focus({ workspace = 11 })' > /dev/null
sleep 0.4
acc_freeze

acc_shot all "$EV/ref-closed.ppm" || acc_error "no reference shot"
sleep 0.5
acc_shot all "$EV/ref-closed2.ppm" || acc_error "no reference shot"
stab=$(acc_pixdiff "$EV/ref-closed.ppm" "$EV/ref-closed2.ppm" --threshold 0)
[[ $(acc_field over "$stab") == 0 ]] || acc_error "the closed desktop is not stable with the clients frozen: $stab"
hc omaspaces open > /dev/null
[[ $(acc_waitstate OPEN 3) == OPEN ]] || acc_error "the overview did not open for the reference"
sleep 0.6
acc_shot all "$EV/ref-open.ppm" || acc_error "no reference shot"
hc omaspaces close > /dev/null
[[ $(acc_waitstate CLOSED 3) == CLOSED ]] || acc_error "the overview did not close"
sleep 0.6
acc_shot all "$EV/ref-closed3.ppm"
d=$(acc_pixdiff "$EV/ref-closed.ppm" "$EV/ref-closed3.ppm" --threshold 0)
acc_check ref-open-close "$([[ $(acc_field over "$d") == 0 ]]; echo $?)" "a plain open and close leaves the desktop as it was: $d"

printf 'case\trun\texpect\tstate\tend_ms\tlimit_ms\te0\ttoggles\tdiff_over\tdiff_max\tdraws_after_closed\tde_pairs\tde_bad\n' > "$EV/runs.tsv"
run_case() {  # label expect steps...
  local label=$1 expect=$2; shift 2
  local r t0 shot ref d over mx s res
  for r in $(seq "$RUNS"); do
    t0=$(acc_now)
    kb --log "$EV/vkbd-$label-$r.log" "$@" > /dev/null 2>&1
    s=$(acc_waitstate "$expect" 3)
    sleep 0.6
    shot="$EV/$label-$r.ppm"
    ref="$EV/ref-closed.ppm"; [[ $expect == OPEN ]] && ref="$EV/ref-open.ppm"
    if acc_shot all "$shot"; then
      d=$(acc_pixdiff "$ref" "$shot" --threshold 0 --diff "$EV/$label-$r-diff.ppm")
      over=$(acc_field over "$d"); mx=$(acc_field max "$d")
    else
      over=-1; mx=-1
    fi
    t1=$(acc_now)
    acc_tl_since "$t0" "$t1" > "$EV/tl-$label-$r.log"
    res=$(python3 -I - "$EV/tl-$label-$r.log" "$expect" "$ACC_TOOLS_SRC/presented.py" "$HZ" <<'PY'
import json, subprocess, sys
log, expect, presented, hz = sys.argv[1], sys.argv[2], sys.argv[3], float(sys.argv[4])
refresh = 1000.0 / hz
toggles, end_t, closed_t, draws_after = [], None, None, 0
for line in open(log):
    p = line.split()
    if len(p) < 2:
        continue
    t, ev = int(p[0]), p[1]
    kv = dict(x.split("=", 1) for x in p[2:] if "=" in x)
    if ev == "toggle" and kv.get("declined", "-") == "-":
        toggles.append((int(kv.get("anchor", t)), kv.get("state"), float(kv.get("e", "nan"))))
    elif ev == "state":
        if kv.get("to") == expect:
            end_t = t
        if kv.get("to") == "CLOSED":
            closed_t = t
        elif kv.get("to") in ("OPENING", "OPEN"):
            closed_t = None
    elif ev == "draw" and closed_t is not None and t > closed_t:
        draws_after += 1
end_ms = limit = e0 = None
if toggles and end_t:
    a, st, e0 = toggles[-1]
    end_ms = (end_t - a) / 1e6
    if expect == "CLOSED":
        dur = 220.0 if st == "OPEN" else max(refresh, 220.0 * (1.0 - e0))
    else:
        dur = 300.0 if st == "CLOSED" else max(refresh, 300.0 * e0)
    limit = dur + refresh
pairs = bad = 0
try:
    out = subprocess.run([sys.executable, "-I", presented, "--hz", str(hz), "--json", log], capture_output=True, text=True, timeout=60)
    rep = json.loads(out.stdout)
    for o in rep.get("outputs", {}).values():
        de = o.get("delta_e_at_predicted") or {}
        pairs += de.get("pairs", 0)
        bad += de.get("pairs", 0) - de.get("within_tolerance", 0)
except Exception:
    pairs = bad = -1
f = lambda v: "-" if v is None else ("%.1f" % v)
print(f(end_ms), f(limit), "-" if e0 is None else "%.3f" % e0, len(toggles), draws_after, pairs, bad)
PY
)
    read -r end_ms limit e0 ntog draws pairs bad <<< "$res"
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$label" "$r" "$expect" "$s" "$end_ms" "$limit" "$e0" "$ntog" "$over" "$mx" "$draws" "$pairs" "$bad" >> "$EV/runs.tsv"
    if [[ $expect == OPEN ]]; then
      hc omaspaces close > /dev/null
      acc_waitstate CLOSED 3 > /dev/null
      sleep 0.5
    fi
    [[ $over == 0 ]] && rm -f "$shot" "$EV/$label-$r-diff.ppm"
  done
  python3 -I - "$EV/runs.tsv" "$label" <<'PY'
import sys
rows = [l.rstrip("\n").split("\t") for l in open(sys.argv[1])][1:]
rows = [r for r in rows if r[0] == sys.argv[2]]
n = len(rows)
def num(v):
    try: return float(v)
    except ValueError: return None
end_bad = [r for r in rows if r[3] != r[2] or num(r[4]) is None or num(r[5]) is None or num(r[4]) > num(r[5])]
# The open overview may differ by 1 level on at most 8 anti-aliased pixels: the corner flake (in
# about 1 of 100 triple presses the corners of the active tile's frame round 1 level apart for
# that whole open; the plugin's plan and e are identical; see docs/status.md). A ghost is never
# that small. The closed desktop is compared exactly.
def near(r):
    return r[2] == "OPEN" and r[8] not in ("0", "-1") and r[9] != "-1" and int(r[9]) <= 1 and int(r[8]) <= 8
nears = [r for r in rows if near(r)]
scr_bad = [r for r in rows if r[8] != "0" and not near(r)]
draw_bad = [r for r in rows if r[10] != "0"]
e_bad = [r for r in rows if r[12] != "0"]
worst_end = max((num(r[4]) - num(r[5]) for r in rows if num(r[4]) is not None and num(r[5]) is not None), default=None)
ends = sorted(num(r[4]) for r in rows if num(r[4]) is not None)
print("end", 0 if not end_bad else 1, f"{n - len(end_bad)}/{n} runs end {rows[0][2] if rows else '?'} in time; end-to-limit worst {worst_end:+.1f} ms; end ms {ends[0] if ends else '-'}..{ends[-1] if ends else '-'}; e0 {rows[0][6] if rows else '-'}" if worst_end is not None else f"0/{n} runs ended")
near_note = f", {len(nears)} within 1 level on at most 8 px (the corner flake)" if nears else ""
print("screen", 0 if not scr_bad else 1, f"{n - len(scr_bad) - len(nears)}/{n} runs equal the reference{near_note}; worst max={max((int(r[9]) for r in rows), default=-1)} over={max((int(r[8]) for r in rows), default=-1)} px")
print("no-draw", 0 if not draw_bad else 1, f"{n - len(draw_bad)}/{n} runs draw nothing after CLOSED")
print("e", 0 if not e_bad else 1, f"{n - len(e_bad)}/{n} runs: delta-e at the predicted times within tolerance ({sum(int(r[11]) for r in rows)} pairs)")
PY
}
report() {  # label: one line per check from run_case's summary
  local label=$1 name ok detail
  while read -r name ok detail; do
    acc_check "$label-$name" "$ok" "$detail"
  done
}
for gap in 0 8 17 50 100 150 300; do
  if [[ $gap == 0 ]]; then run_case "double-0" CLOSED alt+up alt+up | report "double-0"
  else run_case "double-$gap" CLOSED alt+up "$gap" alt+up | report "double-$gap"; fi
done
run_case "triple-0" OPEN alt+up alt+up alt+up | report "triple-0"
run_case "triple-50" OPEN alt+up 50 alt+up 50 alt+up | report "triple-50"
run_case "triple-100" OPEN alt+up 100 alt+up 100 alt+up | report "triple-100"

acc_thaw
acc_health health
acc_done
