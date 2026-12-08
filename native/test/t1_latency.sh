#!/usr/bin/env bash
# T1 latency (design §11.2, R1): Alt+Up presses via vkbd at random phases (a random 0-33 ms pause
# in vkbd before the press), on scene m1 (3 outputs, 5 tiles each) with a 60 fps mpv on every
# active workspace (11 and 31 get one each; 21 has the scene's). Presses:
#   cold-load    the first press after a load (--quick 1: the test's own load; --full 3: then
#                two more, each after an unload and a load of a copy of the build)
#   cold-reload  the first press after a config reload (--quick 1, --full 3)
#   idle         every client frozen (SIGSTOP): no frame of anyone else pending (--quick 6, --full 25)
#   busy         the mpvs playing: a flip pending on every output (--quick 6, --full 25)
# Each press opens the overview; it is closed (hyprctl) 250 ms after OPEN, then a pause of
# 300-600 ms. Per kind, presented.py --per-key on the timing log of its presses gives, per output,
# the time from the key's own timestamp to the first presented frame with e <= 0.95.
# Checks per kind:
#   <kind>-frames    every press opened the overview and every output presented a frame with
#                    e <= 0.95 within 1 s (PASS/FAIL)
#   <kind>-next      on every output, the first frame rendered after the plugin took the key
#                    already shows the overview (e < 1): no frame is lost to the plugin (PASS/FAIL)
#   <kind>-first-e   the first frame's e is within 10 % of the curve at the time the plugin
#                    predicted for its presentation (PASS/FAIL)
#   <kind>-latency   key -> first frame with e <= 0.95: p50, p95, max per output, against the
#                    limits (idle p95 <= 20.7 ms and max <= 37.4 ms; busy and cold p95 and max
#                    <= 37.4 ms). RELATIVE: in the harness frames are paced by aquamarine's
#                    headless timer and "presented" is the commit; the absolute numbers are
#                    confirmed on real page flips (§11.3, a second VT)
# Evidence: presses.tsv, tl-<kind>.log, presented-<kind>.json and .txt.
#   usage: t1_latency.sh PLUGIN.so [--quick|--full]
set -uo pipefail
source "$(dirname "$(readlink -f "$0")")/lib/acc.sh"
acc_init T1 "$@"
NIDLE=6 NBUSY=6 NCOLD=1
[[ $MODE == full ]] && { NIDLE=25; NBUSY=25; NCOLD=3; }

extra=$(acc_extra t1 <<'LUA'
-- T1: a 60 fps mpv on the active workspaces 11 and 31 (21 has the scene's own).
hl.window_rule({ name = "t1-mpv-11", match = { class = "^t1-mpv-11$" }, workspace = "11 silent" })
hl.window_rule({ name = "t1-mpv-31", match = { class = "^t1-mpv-31$" }, workspace = "31 silent" })
LUA
)
acc_scene m1 "$extra"
MPV=(mpv --no-config --no-audio --loop-file=inf --hwdec=no 'av://lavfi:testsrc2=size=1280x720:rate=60')
client t1mpv11 "${MPV[0]}" --wayland-app-id=t1-mpv-11 "${MPV[@]:1}"
client t1mpv31 "${MPV[0]}" --wayland-app-id=t1-mpv-31 "${MPV[@]:1}"
[[ -n $(acc_wait_class t1-mpv-11 15) && -n $(acc_wait_class t1-mpv-31 15) ]] || acc_error "the T1 mpv windows did not map"
hc dispatch 'hl.dsp.focus({ workspace = 31 })' > /dev/null
hc dispatch 'hl.dsp.focus({ workspace = 11 })' > /dev/null
move 3840 300 > /dev/null 2>&1    # the pointer parked on NESTED-2's empty top (no tile, no hover)
sleep 0.5
acc_log "active workspaces: $(acc_active)"
acc_load

printf 'kind\tn\tpause_ms\tt0\tt1\tstate\n' > "$EV/presses.tsv"
copies=0
press() {  # KIND N
  local pause t0 t1 s
  pause=$(( RANDOM % 34 ))
  t0=$(acc_now)
  kb --log "$EV/vkbd-$1-$2.log" "$pause" alt+up > /dev/null 2>&1
  s=$(acc_waitstate OPEN 3)
  sleep 0.25
  hc omaspaces close > /dev/null
  acc_waitstate CLOSED 3 > /dev/null
  t1=$(acc_now)
  printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$1" "$2" "$pause" "$t0" "$t1" "$s" >> "$EV/presses.tsv"
  sleep "0.$(( 30 + RANDOM % 30 ))"
}

# The first press after the load, then the others.
press cold-load 1
for i in $(seq 2 "$NCOLD"); do
  "$HS/unload-plugin.sh" > "$EV/unload-$i.log" 2>&1 || acc_error "unload $i failed (see $EV/unload-$i.log)"
  copies=$((copies + 1)); mkdir -p "$H/plugin-copies"
  cp "$SO" "$H/plugin-copies/$(basename "$SO" .so)-$copies.so"
  "$HS/load-plugin.sh" --opt debug_timing=1 "$H/plugin-copies/$(basename "$SO" .so)-$copies.so" > "$EV/load-$i.log" 2>&1 \
    || acc_error "load $i failed (see $EV/load-$i.log)"
  sleep 1.0
  press cold-load "$i"
done
for i in $(seq "$NCOLD"); do
  hc reload > /dev/null
  sleep 1.5
  press cold-reload "$i"
done
acc_freeze
for i in $(seq "$NIDLE"); do press idle "$i"; done
acc_thaw
sleep 1.0
for i in $(seq "$NBUSY"); do press busy "$i"; done
sleep 0.5   # the timing log is flushed 250 ms after a write

python3 -I - "$EV" "$TL" "$ACC_TOOLS_SRC/presented.py" "$HZ" <<'PY' > "$EV/summary.txt"
import json, subprocess, sys
ev, tl, presented, hz = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
refresh = 1000.0 / float(hz)
rows = [l.rstrip("\n").split("\t") for l in open(f"{ev}/presses.tsv")][1:]
lines = [l for l in open(tl)]
def ns(l):
    try: return int(l.split()[0])
    except (ValueError, IndexError): return -1
limits = {"idle": (1 * refresh + 4, 2 * refresh + 4)}
for kind in ("cold-load", "cold-reload", "idle", "busy"):
    win = [(int(r[3]), int(r[4]), r[5]) for r in rows if r[0] == kind]
    if not win:
        continue
    sel = [l for l in lines if any(a <= ns(l) <= b for a, b, _ in win)]
    open(f"{ev}/tl-{kind}.log", "w").writelines(sel)
    out = subprocess.run([sys.executable, "-I", presented, "--hz", hz, "--json", "--per-key", f"{ev}/tl-{kind}.log"],
                         capture_output=True, text=True, timeout=120)
    open(f"{ev}/presented-{kind}.json", "w").write(out.stdout)
    txt = subprocess.run([sys.executable, "-I", presented, "--hz", hz, "--per-key", f"{ev}/tl-{kind}.log"],
                         capture_output=True, text=True, timeout=120)
    open(f"{ev}/presented-{kind}.txt", "w").write(txt.stdout)
    try:
        rep = json.loads(out.stdout)
    except ValueError:
        print(f"{kind}-frames 1 presented.py gave no report: {out.stderr.strip()[:200]}")
        continue
    n = len(win)
    opened = sum(1 for w in win if w[2] == "OPEN")
    # frames: every press opened, a frame with e <= 0.95 on every output
    miss = {m: (o["latency_ms"]["missing"], o["latency_ms"]["n"]) for m, o in rep["outputs"].items()}
    ok = opened == n and rep["open_keys"] == n and len(miss) == 3 and all(v[0] == 0 and v[1] == n for v in miss.values())
    print(f"{kind}-frames {0 if ok else 1} {opened}/{n} presses opened; plugin key lines that opened: {rep['open_keys']}; "
          "frames with e <= 0.95 per output: " + ", ".join(f"mon {m}: {v[1]} (missing {v[0]})" for m, v in sorted(miss.items())))
    # next: the first frame begun after the toggle line on each output shows e < 1
    lost = []
    for a, b, _ in win:
        tog = next((l for l in lines if a <= ns(l) <= b and l.split()[1:2] == ["toggle"] and " state=CLOSED " in l and "declined=-" in l), None)
        if tog is None:
            lost.append("no toggle")
            continue
        t = ns(tog)
        for mon in ("1", "2", "3"):
            first = next((l for l in lines if t < ns(l) <= b and l.split()[1:2] == ["begin"] and f" mon={mon} " in l), None)
            e = None
            if first:
                kv = dict(x.split("=", 1) for x in first.split()[2:] if "=" in x)
                e = float(kv.get("e", "nan"))
            if e is None or not e < 1.0:
                lost.append(f"mon {mon} e={e}")
    print(f"{kind}-next {0 if not lost else 1} {n * 3 - len(lost)}/{n * 3} press-outputs: the first frame begun after the plugin took the key shows the overview"
          + (f"; not: {', '.join(lost[:6])}" if lost else ""))
    # first-e at the predicted time
    fe = {m: o["first_frame_e_error_at_predicted"] for m, o in rep["outputs"].items()}
    fa = {m: o["first_frame_e_error"] for m, o in rep["outputs"].items()}
    ok = all(v["n"] == n and v["within_10pct"] == n for v in fe.values()) and len(fe) == 3
    print(f"{kind}-first-e {0 if ok else 1} first frame's e within 10% of the curve at its predicted time: "
          + ", ".join(f"mon {m}: {v['within_10pct']}/{v['n']} (worst {100 * (v['max'] or 0):.1f}%)" for m, v in sorted(fe.items()))
          + "; at the presented time (for reference): "
          + ", ".join(f"mon {m}: worst {100 * (v['max'] or 0):.1f}%" for m, v in sorted(fa.items())))
    # latency: RELATIVE
    p95lim, maxlim = limits.get(kind, (2 * refresh + 4, 2 * refresh + 4))
    f = lambda v: "-" if v is None else f"{v:.1f}"
    parts, over = [], []
    for m, o in sorted(rep["outputs"].items()):
        l, lp = o["latency_ms"], o.get("latency_pred_ms") or {}
        parts.append(f"mon {m}: p50 {f(l['p50'])} p95 {f(l['p95'])} max {f(l['max'])} (to predicted p95 {f(lp.get('p95'))} max {f(lp.get('max'))})")
        if (l["p95"] or 0) > p95lim or (l["max"] or 0) > maxlim:
            over.append(m)
    print(f"{kind}-latency 2 n={n} ms " + "; ".join(parts) + f"; limits p95 <= {p95lim:.1f} max <= {maxlim:.1f}"
          + (f"; over the limits in the harness on mon {', '.join(over)}" if over else "; within the limits in the harness"))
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
