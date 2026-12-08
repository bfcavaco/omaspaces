#!/usr/bin/env bash
# T8 performance (design §11.2, R6). Scene live (Google Chrome on 13, 22, 24, 26, 33, 34, 35 and
# 36: Chrome stands in for Chromium and Electron; those on hidden workspaces are the "hidden
# Chromium and Electron"), filled up to 3 outputs x 7 tiles x 3 windows: every workspace 11-17,
# 21-27 and 31-37 gets foot windows (one foot server, footclient windows running cat) until it
# has 3 windows. For backdrop_blur = 1 and then 2: open/close cycles (--quick 5, --full 20: Alt+Up,
# 0.4 s, Alt+Up, 0.4 s) and a mosaic (--quick 4 s, --full 10 s).
# Checks per backdrop_blur value b:
#   blur<b>-cpu        the plugin's draw CPU per monitor-frame (timing log "draw" cpu_us, wall time
#                      of its draw) p50 <= 0.5 ms and p99 <= 1.5 ms (PASS/FAIL)
#   blur<b>-intervals  presented intervals over 1.5 refreshes inside the animations, with the
#                      causes presented.py reads in the timing log (RELATIVE)
#   blur<b>-mosaic     share of the mosaic's presented intervals at 1 refresh, against 99.5 %
#                      (RELATIVE)
#   blur<b>-render     summed render time (begin -> post) of the 3 outputs per refresh, p99 against
#                      10 ms (RELATIVE)
# RELATIVE: in the harness, frames are paced by aquamarine's headless timer and rendered by a
# nested compositor; the absolute numbers are confirmed on real page flips (§11.3, a second VT).
# And: gpu (GPU time: not measured, the M1 build has no timer queries; RELATIVE) and blur-choice
# (blur 1 against 2: the §11.2 rule's inputs; RELATIVE).
# Evidence: windows.txt, runs.tsv, tl-blur<b>-<kind>.log, presented-blur<b>.json and .txt.
#   usage: t8_perf.sh PLUGIN.so [--quick|--full]
set -uo pipefail
source "$(dirname "$(readlink -f "$0")")/lib/acc.sh"
acc_init T8 "$@"
CYCLES=5 MOSAIC=4; [[ $MODE == full ]] && { CYCLES=20; MOSAIC=10; }
WSS="11 12 13 14 15 16 17 21 22 23 24 25 26 27 31 32 33 34 35 36 37"

extra=$(acc_extra t8 <<LUA
-- T8: footclient windows t8-<ws>-<k> on their workspaces.
for _, id in ipairs({ $(sed 's/ /, /g' <<< "$WSS") }) do
  hl.window_rule({ name = "t8-" .. id, match = { class = "^t8-" .. id .. "-[0-9]+\$" }, workspace = tostring(id) .. " silent" })
end
LUA
)
acc_scene live "$extra"
client t8foot foot --server
sleep 1.0
count() {  # WS -> windows on it
  hc -j clients | python3 -c 'import json,sys
print(sum(1 for c in json.load(sys.stdin) if str(c.get("workspace", {}).get("id")) == sys.argv[1]))' "$1"
}
want=0
for ws in $WSS; do
  have=$(count "$ws")
  for k in $(seq $(( have + 1 )) 3); do
    client "t8-$ws-$k" footclient --app-id="t8-$ws-$k" sh -c 'printf "%s\n" "$0"; exec cat > /dev/null' "t8-$ws-$k" \
      2>> "$EV/clients.log"   # run-client.sh's one line per client, kept out of the report
    want=$((want + 1))
  done
done
for _ in $(seq 150); do
  n=$(hc -j clients | python3 -c 'import json,sys; print(sum(1 for c in json.load(sys.stdin) if c["class"].startswith("t8-")))')
  [[ $n -ge $want ]] && break
  sleep 0.2
done
[[ $n -ge $want ]] || acc_error "only $n of $want footclient windows mapped"
for w in 11 24 35; do hc dispatch "hl.dsp.focus({ workspace = $w })" > /dev/null; done
sleep 2.0
hc -j clients | python3 -c 'import json,sys
from collections import Counter
# a client on no workspace yet (or a special one without an id) counts under its name
c = Counter(str(x.get("workspace", {}).get("id", x.get("workspace", {}).get("name"))) for x in json.load(sys.stdin))
print(" ".join("%s:%d" % (k, c[k]) for k in sorted(c)))' > "$EV/windows.txt"
acc_log "windows per workspace: $(cat "$EV/windows.txt"); active: $(acc_active)"
short=""
for ws in $WSS; do
  [[ " $(cat "$EV/windows.txt") " =~ \ $ws:([0-9]+)\  ]] && (( BASH_REMATCH[1] >= 3 )) || short+=" $ws"
done
[[ -z $short ]] || acc_error "workspaces with fewer than 3 windows:$short (see $EV/windows.txt)"
acc_load
sleep 1.0

printf 'blur\tkind\tn\tt0\tt1\n' > "$EV/runs.tsv"
for b in 1 2; do
  acc_opt backdrop_blur "$b"
  for i in $(seq "$CYCLES"); do
    t0=$(acc_now)
    kb alt+up > /dev/null 2>&1; acc_waitstate OPEN 3 > /dev/null
    sleep 0.4
    kb alt+up > /dev/null 2>&1; acc_waitstate CLOSED 3 > /dev/null
    t1=$(acc_now)
    printf '%s\tcycle\t%s\t%s\t%s\n' "$b" "$i" "$t0" "$t1" >> "$EV/runs.tsv"
    sleep 0.4
  done
  kb alt+up > /dev/null 2>&1; acc_waitstate OPEN 3 > /dev/null
  sleep 0.5
  t0=$(acc_now); sleep "$MOSAIC"; t1=$(acc_now)
  printf '%s\tmosaic\t1\t%s\t%s\n' "$b" "$t0" "$t1" >> "$EV/runs.tsv"
  kb alt+up > /dev/null 2>&1; acc_waitstate CLOSED 3 > /dev/null
  sleep 0.6
done
acc_opt backdrop_blur 1
sleep 0.5   # the timing log is flushed 250 ms after a write

python3 -I - "$EV" "$TL" "$ACC_TOOLS_SRC/presented.py" "$HZ" <<'PY' > "$EV/summary.txt"
import json, subprocess, sys
ev, tl, presented, hz = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
period = 1e9 / float(hz)
rows = [l.rstrip("\n").split("\t") for l in open(f"{ev}/runs.tsv")][1:]
lines = open(tl).read().splitlines()
def ns(l):
    try: return int(l.split()[0])
    except (ValueError, IndexError): return -1
def kv(l):
    return dict(x.split("=", 1) for x in l.split()[2:] if "=" in x)
def pct(v, p):
    v = sorted(v)
    return v[min(len(v) - 1, int(p / 100 * len(v)))] if v else None
f = lambda v, d=2: "-" if v is None else f"{v:.{d}f}"
summ = {}
for b in ("1", "2"):
    out = {}
    for kind in ("cycle", "mosaic"):
        win = [(int(r[3]), int(r[4])) for r in rows if r[0] == b and r[1] == kind]
        sel = [l for l in lines if any(a <= ns(l) <= e for a, e in win)]
        open(f"{ev}/tl-blur{b}-{kind}.log", "w").write("\n".join(sel) + "\n")
        out[kind] = sel
    args = [sys.executable, "-I", presented, "--hz", hz, f"{ev}/tl-blur{b}-cycle.log"]
    js = subprocess.run(args + ["--json"], capture_output=True, text=True, timeout=120).stdout
    open(f"{ev}/presented-blur{b}.json", "w").write(js)
    open(f"{ev}/presented-blur{b}.txt", "w").write(subprocess.run(args, capture_output=True, text=True, timeout=120).stdout)
    allsel = out["cycle"] + out["mosaic"]
    cpu = [float(kv(l)["cpu_us"]) for l in allsel if l.split()[1:2] == ["draw"] and "cpu_us" in kv(l)]
    p50, p99 = pct(cpu, 50), pct(cpu, 99)
    ok = p50 is not None and p50 <= 500 and p99 <= 1500
    print(f"blur{b}-cpu {0 if ok else 1} plugin draw CPU per monitor-frame (us): p50 {f(p50, 1)} p99 {f(p99, 1)} max {f(max(cpu) if cpu else None, 1)} "
          f"over {len(cpu)} draws (limits p50 <= 500, p99 <= 1500)")
    try:
        rep = json.loads(js)
        over = {m: o["over_1_5_periods_in_animation"] for m, o in rep["outputs"].items()}
        hist = "; ".join(f"mon {m}: " + ", ".join(f"{k}x {v}" for k, v in o["intervals_in_animation"].items()) for m, o in sorted(rep["outputs"].items()))
        causes = {}  # presented.py's reading of each long interval (slow-render, skipped, ...)
        for o in rep["outputs"].values():
            for k, v in o.get("over_1_5_causes", {}).items():
                causes[k] = causes.get(k, 0) + v
        cz = (" (" + ", ".join(f"{k} {v}" for k, v in sorted(causes.items())) + ")") if causes else ""
        print(f"blur{b}-intervals 2 intervals inside the open/close animations: {hist}; over 1.5 refreshes: "
              + ", ".join(f"mon {m}: {v}" for m, v in sorted(over.items())) + cz + " (want 0)")
        summ[b] = sum(over.values())
    except ValueError:
        print(f"blur{b}-intervals 1 presented.py gave no report")
        summ[b] = None
    # the mosaic: presented intervals per output
    per = {}
    for l in out["mosaic"]:
        if l.split()[1:2] == ["presented"]:
            d = kv(l)
            per.setdefault(d.get("mon"), []).append(int(d.get("t", ns(l))))
    parts = []
    for m, ts in sorted(per.items()):
        ts.sort()
        iv = [y - x for x, y in zip(ts, ts[1:])]
        one = sum(1 for x in iv if round(x / period) <= 1)
        parts.append(f"mon {m}: {one}/{len(iv)} at 1x ({100 * one / max(1, len(iv)):.1f}%), max {max(iv) / 1e6 if iv else 0:.1f} ms")
    print(f"blur{b}-mosaic 2 " + "; ".join(parts) + " (want >= 99.5% at 1x)")
    # summed render time per refresh: begin -> post per output, grouped by the predicted refresh;
    # each run's window on its own (a begin just before a window's end has its post outside it)
    sums = {}
    for a, e in [(int(r[3]), int(r[4])) for r in rows if r[0] == b]:
        open_begin = {}
        for l in lines:
            t = ns(l)
            if not a <= t <= e:
                continue
            p = l.split()
            if p[1:2] == ["begin"]:
                d = kv(l)
                open_begin[d.get("mon")] = (t, int(d.get("t", t)))
            elif p[1:2] == ["post"]:
                bg = open_begin.pop(kv(l).get("mon"), None)
                if bg:
                    slot = round(bg[1] / period)
                    sums[slot] = sums.get(slot, 0) + (t - bg[0]) / 1e6
    s = list(sums.values())
    print(f"blur{b}-render 2 summed render time (begin -> post) of the outputs per refresh, ms: p50 {f(pct(s, 50))} "
          f"p99 {f(pct(s, 99))} max {f(max(s) if s else None)} over {len(s)} refreshes (want p99 <= 10)")
print("gpu 2 GPU time not measured: the M1 build has no GPU timer queries (design §11.1, M2 debug builds)")
print(f"blur-choice 2 intervals over 1.5 refreshes in the animations: backdrop_blur 1: {summ.get('1')}, 2: {summ.get('2')} "
      "(§11.2: the default becomes 2 if live blur costs > 0.5 ms GPU or causes any interval over 1.5 refreshes; GPU cost not measured)")
PY
while read -r name ok detail; do
  case $ok in
    0) acc_pass "$name" "$detail" ;;
    2) acc_rel "$name" "$detail" ;;
    *) acc_fail "$name" "$detail" ;;
  esac
done < "$EV/summary.txt"
[[ -s $EV/summary.txt ]] || acc_error "no analysis (see $EV)"
acc_health health
acc_done
