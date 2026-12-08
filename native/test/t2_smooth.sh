#!/usr/bin/env bash
# T2 smoothness (design §11.2, R1; O24). Scene m1 with its clients running (mpv on 21, moving
# layers on 11 and 31) plus a small floating conflog on 11 that redraws every frame: its frame
# callbacks give the compositor's own pacing with the overview closed (the baseline, reported).
# Runs (--quick 4, --full 20): Alt+Up, 2 s of mosaic, Alt+Up (the 300 ms open and the 220 ms
# close); then a double press (Alt+Up, a gap of 50, 100 or 150 ms in turn, Alt+Up).
# Per kind (open-close, double), presented.py on the timing log of its runs:
#   <kind>-intervals  no presented interval over 1.5 refreshes inside an animation, on any output.
#                     PASS when there is none. presented.py classifies each one from the timing
#                     log: FAIL when the plugin's draws took >= 2 ms (or a quarter of it), or when
#                     the output began no frame while the render thread was mostly idle (no frame
#                     was asked for); RELATIVE when each one comes with a slow render of the nested
#                     compositor (one begin -> post >= 0.75 refresh, any output: they share one
#                     thread), a saturated render thread (renders filling half the interval) or
#                     nothing rendered at all (a stall of the compositor or the host), with short
#                     plugin draws: the harness's rendering, not the plugin's pacing
#   <kind>-delta-e    delta-e between consecutive frames within 10 % of the curve's change between
#                     their predicted presentation times (PASS/FAIL; at the presented times for
#                     reference)
#   <kind>-prediction prediction error p95 per output, against 2 ms (O24). RELATIVE: the harness
#                     presents at aquamarine's headless timer, not at a vblank
# And mosaic: the share of the 2 s mosaic's intervals at 1 refresh (RELATIVE; T8 judges it).
# Evidence: runs.tsv, baseline.tsv, tl-<kind>.log, presented-<kind>.json and .txt.
#   usage: t2_smooth.sh PLUGIN.so [--quick|--full]
set -uo pipefail
source "$(dirname "$(readlink -f "$0")")/lib/acc.sh"
acc_init T2 "$@"
RUNS=4; [[ $MODE == full ]] && RUNS=20

extra=$(acc_extra t2 <<'LUA'
-- T2: a small conflog on 11 that redraws every frame (the compositor's pacing, overview closed).
hl.window_rule({ name = "t2-clog", match = { class = "^t2-clog$" }, workspace = "11 silent", float = true,
                 size = { 400, 240 }, move = { 2100, 1150 } })
LUA
)
acc_scene m1 "$extra"
client t2clog "$T/conflog" --app-id t2-clog --log "$EV/clog.log"
[[ -n $(acc_wait_class t2-clog 10) ]] || acc_error "t2-clog did not map"
hc dispatch 'hl.dsp.focus({ workspace = 11 })' > /dev/null
move 3840 300 > /dev/null 2>&1    # the pointer parked on NESTED-2's empty top (no tile, no hover)
sleep 0.5
acc_load

# Baseline: 3 s with the overview closed.
b0=$(acc_now); sleep 3; b1=$(acc_now)

printf 'kind\trun\tgap_ms\tt0\tt1\tmosaic0\tmosaic1\tstate\n' > "$EV/runs.tsv"
gaps=(50 100 150)
for r in $(seq "$RUNS"); do
  t0=$(acc_now)
  kb --log "$EV/vkbd-oc-$r.log" alt+up > /dev/null 2>&1
  s=$(acc_waitstate OPEN 3)
  m0=$(acc_now); sleep 2; m1=$(acc_now)
  kb --log "$EV/vkbd-oc-$r-close.log" alt+up > /dev/null 2>&1
  acc_waitstate CLOSED 3 > /dev/null
  sleep 0.3; t1=$(acc_now)
  printf 'open-close\t%s\t-\t%s\t%s\t%s\t%s\t%s\n' "$r" "$t0" "$t1" "$m0" "$m1" "$s" >> "$EV/runs.tsv"
  sleep 0.4
  g=${gaps[$(( (r - 1) % 3 ))]}
  t0=$(acc_now)
  kb --log "$EV/vkbd-double-$r.log" alt+up "$g" alt+up > /dev/null 2>&1
  s=$(acc_waitstate CLOSED 3)
  sleep 0.3; t1=$(acc_now)
  printf 'double\t%s\t%s\t%s\t%s\t-\t-\t%s\n' "$r" "$g" "$t0" "$t1" "$s" >> "$EV/runs.tsv"
  sleep 0.4
done
sleep 0.5   # the timing log is flushed 250 ms after a write

python3 -I - "$EV" "$TL" "$ACC_TOOLS_SRC/presented.py" "$HZ" "$b0" "$b1" <<'PY' > "$EV/summary.txt"
import json, subprocess, sys
ev, tl, presented, hz, b0, b1 = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4], int(sys.argv[5]), int(sys.argv[6])
period = 1e9 / float(hz)
rows = [l.rstrip("\n").split("\t") for l in open(f"{ev}/runs.tsv")][1:]
lines = open(tl).readlines()
def ns(l):
    try: return int(l.split()[0])
    except (ValueError, IndexError): return -1

# Baseline: t2-clog's frame callbacks with the overview closed.
cb = []
for l in open(f"{ev}/clog.log"):
    p = l.split()
    if len(p) > 1 and p[1] == "frame" and p[0].isdigit() and b0 <= int(p[0]) <= b1:
        cb.append(int(p[0]))
iv = [b - a for a, b in zip(cb, cb[1:])]
base_over = sum(1 for x in iv if x > 1.5 * period)
with open(f"{ev}/baseline.tsv", "w") as f:
    f.write("interval_ms\n" + "".join(f"{x / 1e6:.3f}\n" for x in iv))
base = f"baseline (overview closed, t2-clog frame callbacks on NESTED-1, 3 s): {len(iv)} intervals, {base_over} over 1.5 refreshes"
print(f"baseline 3 {base}; max {max(iv) / 1e6 if iv else 0:.1f} ms")

# Mosaic pacing: presented intervals of the 2 s OPEN windows (the same tiles as the animations,
# no animation: what the harness renders on time).
mos = [(int(r[5]), int(r[6])) for r in rows if r[0] == "open-close"]
per = {}
for l in lines:
    p = l.split()
    if len(p) > 2 and p[1] == "presented" and any(a <= int(p[0]) <= b for a, b in mos):
        kv = dict(x.split("=", 1) for x in p[2:] if "=" in x)
        per.setdefault(kv.get("mon"), []).append(int(kv.get("t", p[0])))
parts, mos_over, mos_n = [], 0, 0
for m, ts in sorted(per.items()):
    ts.sort()
    ivs = [b - a for a, b in zip(ts, ts[1:]) if b - a < 0.5e9]
    one = sum(1 for x in ivs if round(x / period) <= 1)
    mos_over += sum(1 for x in ivs if x > 1.5 * period)
    mos_n += len(ivs)
    parts.append(f"mon {m}: {one}/{len(ivs)} at 1x ({100 * one / max(1, len(ivs)):.1f}%)")
mosaic_txt = f"{mos_over} intervals over 1.5 refreshes in {mos_n}"

for kind in ("open-close", "double"):
    win = [(int(r[3]), int(r[4])) for r in rows if r[0] == kind]
    sel = [l for l in lines if any(a <= ns(l) <= b for a, b in win)]
    open(f"{ev}/tl-{kind}.log", "w").writelines(sel)
    args = [sys.executable, "-I", presented, "--hz", hz, f"{ev}/tl-{kind}.log"]
    out = subprocess.run(args + ["--json"], capture_output=True, text=True, timeout=120)
    open(f"{ev}/presented-{kind}.json", "w").write(out.stdout)
    open(f"{ev}/presented-{kind}.txt", "w").write(subprocess.run(args, capture_output=True, text=True, timeout=120).stdout)
    try:
        rep = json.loads(out.stdout)
    except ValueError:
        print(f"{kind}-intervals 1 presented.py gave no report: {out.stderr.strip()[:200]}")
        continue
    outs = sorted(rep["outputs"].items())
    over = sum(o["over_1_5_periods_in_animation"] for _, o in outs)
    hist = "; ".join(f"mon {m}: " + ", ".join(f"{k}x {v}" for k, v in o["intervals_in_animation"].items()) for m, o in outs)
    gaps = [(m, g) for m, o in outs for g in o.get("over_1_5_in_animation_gaps", [])]
    judged = [x for x in gaps if x[1]["cause"] in ("plugin-draw", "skipped")]
    causes = {}
    for _, g in gaps:
        causes[g["cause"]] = causes.get(g["cause"], 0) + 1
    status = 0 if over == 0 else (1 if judged or len(gaps) != over else 2)
    why = ""
    if gaps:
        why = (" (" + ", ".join(f"{k} {v}" for k, v in sorted(causes.items())) + "; "
               + "; ".join(f"mon {m} {g['ms']:.1f} ms: {g['cause']}, {g['detail']}" for m, g in (judged or gaps)[:3]) + ")")
    print(f"{kind}-intervals {status} {len(win)} runs; intervals inside animations: {hist}; over 1.5 refreshes: {over}{why}; "
          f"mosaic (the same tiles, no animation): {mosaic_txt}")
    dp = {m: o["delta_e_at_predicted"] for m, o in outs}
    da = {m: o["delta_e"] for m, o in outs}
    ok = all(v["pairs"] > 0 and v["pairs"] == v["within_tolerance"] for v in dp.values()) and len(dp) == 3
    w = lambda v: "-" if v["worst_relative"] is None else f"{100 * v['worst_relative']:.1f}%"
    print(f"{kind}-delta-e {0 if ok else 1} delta-e within 10% of the curve at the predicted times: "
          + ", ".join(f"mon {m}: {v['within_tolerance']}/{v['pairs']} (worst {w(v)})" for m, v in dp.items())
          + "; at the presented times: " + ", ".join(f"mon {m}: {v['within_tolerance']}/{v['pairs']}" for m, v in da.items()))
    pe = {m: o["prediction_error_ms"] for m, o in outs}
    f = lambda v: "-" if v is None else f"{v:.2f}"
    print(f"{kind}-prediction 2 prediction error |predicted - presented| ms: "
          + ", ".join(f"mon {m}: p50 {f(v['p50'])} p95 {f(v['p95'])} max {f(v['max'])}" for m, v in pe.items())
          + " (target p95 <= 2 ms on real page flips)")

print("mosaic 2 presented intervals in the 2 s mosaics: " + "; ".join(parts) + " (target >= 99.5% at 1x, judged in T8)")
PY
while read -r name ok detail; do
  case $ok in
    0) acc_pass "$name" "$detail" ;;
    2) acc_rel "$name" "$detail" ;;
    3) acc_log "$name: $detail" ;;
    *) acc_fail "$name" "$detail" ;;
  esac
done < "$EV/summary.txt"
[[ -s $EV/summary.txt ]] || acc_error "no analysis (see $EV)"
acc_health health
acc_done
