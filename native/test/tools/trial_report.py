#!/usr/bin/env python3
"""trial_report.py: T1, T2 and T8 verdicts from a timing log taken on real page flips.

    python3 -I trial_report.py --now                      # CLOCK_MONOTONIC ns: a mark for --from/--to
    python3 -I trial_report.py LOG [--from NS] [--to NS] [--kind idle|busy|cold] [--hz HZ] [--json]

For the live trial (native/docs/live-trial.md) and the second-VT run: there a frame's
"presented" time is a real vblank, so the limits of design §11.2 are judged here, unlike in
the nested harness (where "presented" is the commit; see native/docs/status.md, "Headless
timing"). LOG is the plugin's debug_timing log ($XDG_STATE_HOME/omaspaces/timing.log); only
its lines whose CLOCK_MONOTONIC stamp lies in [--from, --to] count. presented.py (same
folder) does the frame analysis; this script adds the T8 numbers and the verdicts:

  T1 latency      per output, the key's own time -> the presented time of the first frame
                  with e <= 0.95: --kind idle: p95 <= 1 refresh + 4 ms and max <= 2 refreshes
                  + 4 ms; busy (a 60 fps video on every active workspace) and cold (the first
                  press after a load or a config reload): p95 and max <= 2 refreshes + 4 ms.
                  Every opening key must have such a frame on every output.
  T1 first-e      the first frame's e within 10 % of the curve at its presented time
  T2 intervals    no presented interval over 1.5 refreshes inside the 300/220 ms animations
                  (each listed with the cause presented.py reads in the log)
  T2 delta-e      e between consecutive presented frames within 10 % of the curve's change
  O24 prediction  |predicted - presented| p95 <= 2 ms per output
  T8 cpu          the plugin's draw CPU per monitor-frame p50 <= 0.5 ms, p99 <= 1.5 ms
  T8 render       the outputs' render time (begin -> post) summed per refresh, p99 <= 10 ms
  T8 mosaic       presented intervals while OPEN: >= 99.5 % at 1 refresh
  health          no fault, broken or watchdog event; cancels and declined toggles listed

--hz is the monitors' refresh rate (default 59.951, this machine's; the live trial passes the
value of hyprctl -j monitors). It is never measured from the log: frames presented only on every
other vblank would halve it and double every limit above.

Each line is PASS, FAIL or INFO (nothing to judge in the window, or a number with no limit).
Exit status: 0 nothing failed, 1 a check failed, 2 the log could not be read.
GPU time is not measured (M1 has no timer queries).
"""
import argparse
import json
import math
import os
import re
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
DEFAULT_HZ = 59.951


def pct(values, p):  # as presented.py: linear between the closest ranks
    if not values:
        return None
    v = sorted(values)
    k = (len(v) - 1) * p / 100.0
    lo, hi = math.floor(k), math.ceil(k)
    return v[lo] + (v[hi] - v[lo]) * (k - lo)


def f(x, d=1):
    return "-" if x is None else f"{x:.{d}f}"


def kv(parts):
    out = {}
    for x in parts:
        if "=" in x:
            k, v = x.split("=", 1)
            out[k] = v
    return out


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("log", nargs="?", help="the plugin's timing.log")
    ap.add_argument("--now", action="store_true", help="print CLOCK_MONOTONIC in ns and exit")
    ap.add_argument("--from", dest="t_from", type=int, default=None, help="first CLOCK_MONOTONIC ns counted")
    ap.add_argument("--to", dest="t_to", type=int, default=None, help="last CLOCK_MONOTONIC ns counted")
    ap.add_argument("--kind", choices=("idle", "busy", "cold"), default="idle", help="which T1 limits apply (default idle)")
    ap.add_argument("--hz", type=float, default=DEFAULT_HZ, help=f"the monitors' refresh rate (default {DEFAULT_HZ})")
    ap.add_argument("--json", action="store_true", help="print the checks as JSON")
    args = ap.parse_args()
    if args.now:
        print(time.monotonic_ns())
        return 0
    if not args.log:
        ap.error("no log given")
    lo = args.t_from if args.t_from is not None else -1
    hi = args.t_to if args.t_to is not None else 1 << 62

    try:
        with open(args.log, encoding="utf-8", errors="replace") as fh:
            lines = []
            for line in fh:
                p = line.split(None, 1)
                if p and p[0].isdigit() and lo <= int(p[0]) <= hi:
                    lines.append(line if line.endswith("\n") else line + "\n")
    except OSError as e:
        print(f"trial_report.py: cannot read {args.log}: {e}", file=sys.stderr)
        return 2
    if not lines:
        print(f"trial_report.py: no line of {args.log} in the window", file=sys.stderr)
        return 2

    if not 10 < args.hz < 1000:
        ap.error(f"implausible --hz {args.hz}")
    # An explicit rate always: presented.py would otherwise measure it from the presented
    # intervals, which a slow machine stretches.
    cmd = [sys.executable, "-I", os.path.join(HERE, "presented.py"), "--json", "--hz", str(args.hz), "-"]
    run = subprocess.run(cmd, input="".join(lines), capture_output=True, text=True, timeout=300)
    try:
        rep = json.loads(run.stdout)
    except ValueError:
        print(f"trial_report.py: presented.py gave no report: {run.stderr.strip()[:300]}", file=sys.stderr)
        return 2
    outs = rep.get("outputs", {})
    hz = args.hz
    refresh = 1000.0 / float(hz)
    period = 1e9 / float(hz)

    checks = []

    def check(name, ok, detail):  # ok: True, False or None (INFO)
        checks.append({"check": name, "result": "INFO" if ok is None else ("PASS" if ok else "FAIL"), "detail": detail})

    # ---- the window and its health
    ev = {}
    cancels, declined = {}, {}
    toggles = opens = 0
    for line in lines:
        p = line.split()
        if len(p) < 2:
            continue
        ev[p[1]] = ev.get(p[1], 0) + 1
        if p[1] == "cancel":
            m = re.search(r" why=(.*?) inline=", line)
            w = m.group(1) if m else "?"
            cancels[w] = cancels.get(w, 0) + 1
        elif p[1] == "toggle":
            toggles += 1
            d = kv(p[2:]).get("declined", "-")
            if d != "-":
                declined[d] = declined.get(d, 0) + 1
        elif p[1] == "state" and kv(p[2:]).get("to") == "OPENING" and kv(p[2:]).get("from") == "CLOSED":
            opens += 1
    t0, t1 = int(lines[0].split()[0]), int(lines[-1].split()[0])
    check("window", None, f"{len(lines)} lines over {(t1 - t0) / 1e9:.1f} s; {toggles} toggles, {opens} opens from CLOSED, "
          f"{rep.get('keys', 0)} keys stamped, {rep.get('open_keys', 0)} opening keys; outputs {', '.join(sorted(outs)) or '-'}; "
          f"refresh {refresh:.2f} ms")
    bad = {k: ev.get(k, 0) for k in ("fault", "broken", "watchdog")}
    check("health", not any(bad.values()), ", ".join(f"{k} {v}" for k, v in bad.items())
          + "; cancels: " + (", ".join(f"{k} x{v}" for k, v in sorted(cancels.items())) or "none")
          + "; declined toggles: " + (", ".join(f"{k} x{v}" for k, v in sorted(declined.items())) or "none"))

    # ---- T1
    p95lim = (1 if args.kind == "idle" else 2) * refresh + 4
    maxlim = 2 * refresh + 4
    nkeys = rep.get("open_keys", 0)
    if not nkeys:
        check("T1-latency", None, "no key opened the overview in the window")
    else:
        parts, ok = [], True
        for m, o in sorted(outs.items()):
            lat = o["latency_ms"]
            ok &= lat["missing"] == 0 and lat["n"] == nkeys
            ok &= lat["p95"] is not None and lat["p95"] <= p95lim and lat["max"] <= maxlim
            parts.append(f"mon {m}: n {lat['n']} missing {lat['missing']} p50 {f(lat['p50'])} p95 {f(lat['p95'])} max {f(lat['max'])}")
        check(f"T1-latency-{args.kind}", ok, f"{nkeys} opening keys; ms " + "; ".join(parts)
              + f"; limits p95 <= {p95lim:.1f}, max <= {maxlim:.1f}, a frame on every output for every key")
        parts, ok = [], True
        for m, o in sorted(outs.items()):
            fe = o["first_frame_e_error"]
            ok &= fe["n"] > 0 and fe["within_10pct"] == fe["n"]
            parts.append(f"mon {m}: {fe['within_10pct']}/{fe['n']} (worst {f((fe['max'] or 0) * 100)}%)")
        check("T1-first-e", ok, "first frame's e within 10% of the curve at its presented time: " + "; ".join(parts))

    # ---- T2 and O24
    over = {m: o["over_1_5_periods_in_animation"] for m, o in outs.items()}
    nanim = sum(sum(o["intervals_in_animation"].values()) for o in outs.values())
    if nanim == 0:
        check("T2-intervals", None, "no presented interval inside an animation in the window")
    else:
        causes = {}
        for o in outs.values():
            for k, v in o.get("over_1_5_causes", {}).items():
                causes[k] = causes.get(k, 0) + v
        check("T2-intervals", sum(over.values()) == 0,
              f"{nanim} intervals inside the animations; over 1.5 refreshes: "
              + ", ".join(f"mon {m}: {v}" for m, v in sorted(over.items()))
              + (" (" + ", ".join(f"{k} {v}" for k, v in sorted(causes.items())) + ")" if causes else "") + " (want 0)")
        pairs = sum(o["delta_e"]["pairs"] for o in outs.values())
        okp = sum(o["delta_e"]["within_tolerance"] for o in outs.values())
        worst = max((o["delta_e"]["worst_relative"] or 0) for o in outs.values())
        check("T2-delta-e", None if pairs == 0 else okp == pairs,
              f"{okp}/{pairs} consecutive presented frames within 10% of the curve's change (worst {f(worst * 100)}%)")
    parts, ok, n = [], True, 0
    for m, o in sorted(outs.items()):
        pe = o["prediction_error_ms"]
        n += pe["n"]
        ok &= pe["p95"] is None or pe["p95"] <= 2.0
        parts.append(f"mon {m}: p50 {f(pe['p50'], 2)} p95 {f(pe['p95'], 2)} max {f(pe['max'], 2)}")
    check("O24-prediction", ok if n else None, "|predicted - presented| ms " + "; ".join(parts) + " (limit p95 <= 2)")

    # ---- T8: draw CPU, summed render time per refresh, the mosaic
    cpu, per_mon_cpu = [], {}
    begin, sums = {}, {}
    pres = {}
    for line in lines:
        p = line.split()
        if len(p) < 3:
            continue
        t, name, d = int(p[0]), p[1], kv(p[2:])
        mon = d.get("mon")
        if name == "draw" and "cpu_us" in d:
            try:
                c = float(d["cpu_us"])
            except ValueError:
                continue
            cpu.append(c)
            per_mon_cpu.setdefault(mon, []).append(c)
        elif name == "begin":
            begin[mon] = (t, int(d.get("t", t)), d.get("state"))
        elif name == "post":
            b = begin.pop(mon, None)
            if b and b[2] != "CLOSED":
                slot = round(b[1] / period)
                sums[slot] = sums.get(slot, 0.0) + (t - b[0]) / 1e6
        elif name == "presented":
            pres.setdefault(mon, []).append((int(d.get("t", t)), d.get("state")))
    if not cpu:
        check("T8-cpu", None, "no plugin draw in the window")
    else:
        check("T8-cpu", pct(cpu, 50) <= 500 and pct(cpu, 99) <= 1500,
              f"plugin draw CPU per monitor-frame, us: p50 {f(pct(cpu, 50))} p99 {f(pct(cpu, 99))} max {f(max(cpu))} over {len(cpu)} draws; "
              + "; ".join(f"mon {m}: p50 {f(pct(v, 50))} p99 {f(pct(v, 99))}" for m, v in sorted(per_mon_cpu.items()))
              + " (limits p50 <= 500, p99 <= 1500)")
    s = list(sums.values())
    if not s:
        check("T8-render", None, "no render while the overview was up in the window")
    else:
        check("T8-render", pct(s, 99) <= 10.0,
              f"render time (begin -> post) of the outputs summed per refresh while the overview was up, ms: "
              f"p50 {f(pct(s, 50), 2)} p99 {f(pct(s, 99), 2)} max {f(max(s), 2)} over {len(s)} refreshes (limit p99 <= 10)")
    parts, one_all, n_all = [], 0, 0
    for m, ts in sorted(pres.items()):
        ts.sort()
        iv = [(b[0] - a[0]) for a, b in zip(ts, ts[1:]) if a[1] == "OPEN" and b[1] == "OPEN"]
        if not iv:
            continue
        one = sum(1 for x in iv if round(x / period) <= 1)
        one_all += one
        n_all += len(iv)
        parts.append(f"mon {m}: {one}/{len(iv)} at 1x, max {max(iv) / 1e6:.1f} ms")
    if not n_all:
        check("T8-mosaic", None, "no two consecutive presented frames while OPEN in the window")
    else:
        share = 100.0 * one_all / n_all
        check("T8-mosaic", share >= 99.5, f"presented intervals while OPEN: {share:.2f}% at 1 refresh; " + "; ".join(parts)
              + " (want >= 99.5%)")
    rt = "; ".join(f"mon {m}: p50 {f(o['render_begin_to_post_ms']['p50'], 2)} p99 {f(o['render_begin_to_post_ms']['p99'], 2)}"
                   for m, o in sorted(outs.items()) if o["render_begin_to_post_ms"]["n"])
    check("render-per-output", None, "render begin -> post per output, ms: " + (rt or "-"))
    check("gpu", None, "GPU time is not measured (M1 has no timer queries)")

    if args.json:
        json.dump({"log": args.log, "from": args.t_from, "to": args.t_to, "kind": args.kind, "hz": hz, "checks": checks},
                  sys.stdout, indent=1)
        print()
    else:
        for c in checks:
            print(f"{c['result']:<5} {c['check']}: {c['detail']}")
    return 1 if any(c["result"] == "FAIL" for c in checks) else 0


if __name__ == "__main__":
    sys.exit(main())
