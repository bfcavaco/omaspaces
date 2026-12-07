#!/usr/bin/env python3
"""framediff.py: per-region differences between the frames of a recording,
for ghost and liveness checks. ffmpeg decodes and does the pixel work; this
script only builds the filter graph and reads the per-frame statistics.

usage: python3 -I framediff.py [OPTIONS] VIDEO
       python3 -I framediff.py --selftest

For every region and every pair of consecutive frames (or every frame against
one reference frame, --against) it measures, on the luma plane:
  mean     mean absolute difference (8-bit levels)
  max      largest absolute difference
  changed  fraction of pixels whose difference is above --thresh
A pair "changed" when more than --min-pixels pixels are above --thresh.

Per region it prints the number of changed and static pairs, the longest run
of static pairs, the longest time without any change, and the time intervals
in which the region changed. --pairs adds one line per pair; --tsv FILE and
--json write everything for scripts.

Regions: --region [NAME=]X,Y,W,H in video pixels (repeatable); without any,
the whole frame ("full"). Regions are clipped to the frame.

Checks (exit status 1 when one fails; for test scripts):
  --expect NAME:static         no pair changed in the window
  --expect NAME:live[:MS]      the region changed in every pair, or, with MS,
                               never went more than MS ms without a change
  --expect NAME:changes=A[-B]  the number of changed pairs is A (or A..B)
The window is --from/--to (seconds of video time, pts), default all of it.

Recordings: rec.sh gives variable frame rate H.264 (one frame per compositor
frame with damage; -D for every refresh). Static pixels are encoded as skip
blocks and compare exactly equal; --thresh (default 4) absorbs the small
encoder noise next to moving content. Times are the frames' pts in seconds;
a pair is reported at the time of its later frame.
"""
import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile

SAFE_PATH = re.compile(r"^[A-Za-z0-9_./+-]+$")
REGION_RE = re.compile(r"^(?:([A-Za-z_][A-Za-z0-9_.-]*)=)?(-?\d+),(-?\d+),(\d+),(\d+)$")


def die(msg, code=2):
    print(f"framediff.py: {msg}", file=sys.stderr)
    sys.exit(code)


def run(cmd, what):
    p = subprocess.run(cmd, stdin=subprocess.DEVNULL, capture_output=True, text=True)
    if p.returncode != 0:
        die(f"{what} failed (exit {p.returncode}):\n  {' '.join(cmd)}\n{p.stderr.strip()[-2000:]}", 1)
    return p.stdout


def probe(video):
    """size, pixel format and the presentation times (s) of every frame."""
    out = run(["ffprobe", "-v", "error", "-select_streams", "v:0",
               "-show_entries", "stream=width,height,pix_fmt,codec_name",
               "-show_entries", "packet=pts_time,flags", "-of", "json", video], "ffprobe")
    j = json.loads(out)
    if not j.get("streams"):
        die(f"{video}: no video stream", 1)
    st = j["streams"][0]
    times = []
    for p in j.get("packets", []):
        t = p.get("pts_time")
        if t not in (None, "N/A"):
            times.append(float(t))
    times.sort()  # packets are in decode order
    return int(st["width"]), int(st["height"]), st.get("pix_fmt") or "yuv420p", times


def parse_region(spec, w, h, idx):
    m = REGION_RE.match(spec.strip())
    if not m:
        die(f"bad region '{spec}' (want [NAME=]X,Y,W,H)")
    name = m.group(1) or f"r{idx}"
    x, y, rw, rh = (int(m.group(i)) for i in range(2, 6))
    x0, y0 = max(0, x), max(0, y)
    x1, y1 = min(w, x + rw), min(h, y + rh)
    if x1 - x0 < 1 or y1 - y0 < 1:
        die(f"region {name} ({spec}) is outside the {w}x{h} frame")
    clipped = (x0, y0, x1 - x0, y1 - y0) != (x, y, rw, rh)
    return {"name": name, "x": x0, "y": y0, "w": x1 - x0, "h": y1 - y0, "clipped": clipped}


def read_metadata(path):
    """metadata=mode=print output: 'frame:N pts:P pts_time:T' then key=value lines."""
    frames, cur = [], None
    try:
        fh = open(path, encoding="utf-8", errors="replace")
    except OSError:
        return frames
    with fh:
        for line in fh:
            line = line.strip()
            if line.startswith("frame:"):
                cur = {}
                for tok in line.split():
                    if ":" in tok:
                        k, v = tok.split(":", 1)
                        cur[k] = v
                frames.append(cur)
            elif cur is not None and "=" in line:
                k, v = line.split("=", 1)
                cur[k.rsplit(".", 1)[-1]] = v
    return frames


def fnum(v, default=0.0):
    try:
        return float(v)
    except (TypeError, ValueError):
        return default


def ref_index(spec, n):
    if spec in ("first", "0"):
        return 0
    if spec == "last":
        return n - 1
    try:
        i = int(spec)
    except ValueError:
        die(f"bad --against '{spec}' (prev, first, last or a frame index)")
    if i < 0:
        i += n
    if not 0 <= i < n:
        die(f"--against {spec}: the recording has {n} frames")
    return i


def measure(video, regions, args, w, h, pix_fmt, nframes):
    tmp = tempfile.mkdtemp(prefix="framediff-")
    try:
        if not SAFE_PATH.match(tmp):
            die(f"temporary folder '{tmp}' has characters the filter graph cannot take; set TMPDIR")
        inputs = ["-i", video]
        graph, maps = [], []
        n = len(regions)
        against = args.against != "prev"
        if against:
            ri = ref_index(args.against, nframes)
            ref = os.path.join(tmp, "ref.raw")
            # The reference frame in the video's own pixel format: no conversion, exact values.
            run(["ffmpeg", "-hide_banner", "-nostdin", "-loglevel", "error", "-i", video,
                 "-vf", f"select=eq(n\\,{ri})", "-frames:v", "1", "-fps_mode", "passthrough",
                 "-f", "rawvideo", "-pix_fmt", pix_fmt, "-y", ref], "extracting the reference frame")
            if os.path.getsize(ref) == 0:
                die(f"could not extract frame {ri}", 1)
            inputs += ["-f", "rawvideo", "-pix_fmt", pix_fmt, "-video_size", f"{w}x{h}", "-i", ref]
            # Both start at pts 0 so the single reference frame covers every frame (blend
            # repeats the last bottom frame); frames are matched to times by order.
            graph.append(f"[0:v]setpts=PTS-STARTPTS,split={n}" + "".join(f"[i{k}]" for k in range(n)))
            graph.append(f"[1:v]setpts=0,split={n}" + "".join(f"[r{k}]" for k in range(n)))
        else:
            graph.append(f"[0:v]split={n}" + "".join(f"[i{k}]" for k in range(n)))
        lut = f"lutyuv=y='if(gt(val\\,{args.thresh})\\,255\\,0)'"
        for k, r in enumerate(regions):
            crop = f"crop=w={r['w']}:h={r['h']}:x={r['x']}:y={r['y']}:exact=1"
            if against:
                graph.append(f"[i{k}]{crop}[t{k}]")
                graph.append(f"[r{k}]{crop}[u{k}]")
                graph.append(f"[t{k}][u{k}]blend=all_mode=difference,split[a{k}][b{k}]")
            else:
                graph.append(f"[i{k}]{crop},tblend=all_mode=difference,split[a{k}][b{k}]")
            graph.append(f"[a{k}]signalstats,metadata=mode=print:file={tmp}/a{k}.txt[oa{k}]")
            graph.append(f"[b{k}]{lut},signalstats,metadata=mode=print:file={tmp}/b{k}.txt[ob{k}]")
            maps += ["-map", f"[oa{k}]", "-map", f"[ob{k}]"]
        cmd = (["ffmpeg", "-hide_banner", "-nostdin", "-loglevel", "error"] + inputs +
               ["-filter_complex", ";".join(graph)] + maps + ["-fps_mode", "passthrough", "-f", "null", "-"])
        if args.verbose:
            print("+ " + " ".join(cmd), file=sys.stderr)
        run(cmd, "ffmpeg")
        out = []
        for k in range(n):
            a = read_metadata(f"{tmp}/a{k}.txt")
            b = read_metadata(f"{tmp}/b{k}.txt")
            out.append((a, b))
        return out
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


def analyse(regions, raw, times, args):
    against = args.against != "prev"
    first = times[0] if times else 0.0
    report = {"frames": len(times), "span_s": (times[-1] - times[0]) if len(times) > 1 else 0.0,
              "against": args.against, "thresh": args.thresh, "min_pixels": args.min_pixels,
              "window": [args.t_from, args.t_to], "regions": {}}
    for r, (a, b) in zip(regions, raw):
        npix = r["w"] * r["h"]
        pairs = []
        offset = 0 if against else 1  # tblend: output k compares frames k and k+1
        expected = len(times) - offset
        if len(a) != expected or len(b) != len(a):
            print(f"framediff.py: warning: region {r['name']}: {len(a)}/{len(b)} measured frames, "
                  f"{expected} expected; times are matched by order", file=sys.stderr)
        for k, (fa, fb) in enumerate(zip(a, b)):
            i = k + offset
            if i < len(times):
                t = times[i]
            else:  # fall back to the printed pts
                t = fnum(fa.get("pts_time")) + (first if against else 0.0)
            prev = times[i - 1] if (not against and 0 < i <= len(times)) else None
            frac = fnum(fb.get("YAVG")) / 255.0
            changed_px = int(round(frac * npix))
            pairs.append({"frame": i, "t": t, "dt_ms": (t - prev) * 1e3 if prev is not None else None,
                          "mean": fnum(fa.get("YAVG")), "max": int(fnum(fa.get("YMAX"))),
                          "changed": frac, "changed_px": changed_px,
                          "is_changed": changed_px > args.min_pixels})
        win = [p for p in pairs if (args.t_from is None or p["t"] >= args.t_from) and
               (args.t_to is None or p["t"] <= args.t_to)]
        report["regions"][r["name"]] = summarise(r, win, times, args)
        report["regions"][r["name"]]["pairs"] = pairs if (args.pairs or args.tsv or args.json) else None
    return report


def summarise(r, win, times, args):
    s = {"x": r["x"], "y": r["y"], "w": r["w"], "h": r["h"], "clipped": r["clipped"],
         "pairs_in_window": len(win)}
    ch = [p for p in win if p["is_changed"]]
    s["changed_pairs"] = len(ch)
    s["static_pairs"] = len(win) - len(ch)
    run_s = best_s = run_c = best_c = 0
    for p in win:
        if p["is_changed"]:
            run_c += 1
            run_s = 0
        else:
            run_s += 1
            run_c = 0
        best_s, best_c = max(best_s, run_s), max(best_c, run_c)
    s["longest_static_run"] = best_s
    s["longest_changed_run"] = best_c
    # Longest time without a change, edges of the window (clipped to the recording) included.
    if win:
        first_t = times[0] if times else win[0]["t"]
        last_t = times[-1] if times else win[-1]["t"]
        lo = first_t if args.t_from is None else min(max(args.t_from, first_t), last_t)
        hi = last_t if args.t_to is None else max(min(args.t_to, last_t), lo)
        marks = [lo] + [p["t"] for p in ch] + [hi]
        s["longest_unchanged_ms"] = max(b - a for a, b in zip(marks, marks[1:])) * 1e3
    else:
        s["longest_unchanged_ms"] = None
    s["max_diff"] = max((p["max"] for p in win), default=0)
    s["max_changed"] = max((p["changed"] for p in win), default=0.0)
    s["mean_diff"] = sum(p["mean"] for p in win) / len(win) if win else 0.0
    # Intervals of consecutive changed pairs: [t of the first, t of the last, pairs].
    iv = []
    for p in win:
        if p["is_changed"]:
            if iv and iv[-1][3] == p["frame"] - 1:
                iv[-1][1], iv[-1][2], iv[-1][3] = p["t"], iv[-1][2] + 1, p["frame"]
            else:
                iv.append([p["t"], p["t"], 1, p["frame"]])
    s["change_intervals"] = [[a, b, n] for a, b, n, _ in iv]
    return s


def check(report, expects):
    fails = []
    for spec in expects:
        name, _, rule = spec.partition(":")
        r = report["regions"].get(name)
        if r is None:
            fails.append(f"--expect {spec}: no region named {name}")
            continue
        kind, _, arg = rule.partition(":")
        if kind == "static":
            if r["changed_pairs"]:
                first = r["change_intervals"][0]
                fails.append(f"{name}: expected static, {r['changed_pairs']} changed pairs "
                             f"(first at {first[0]:.3f} s, max diff {r['max_diff']}, "
                             f"max changed {r['max_changed'] * 100:.2f}%)")
        elif kind == "live":
            if arg:
                try:
                    lim = float(arg)
                except ValueError:
                    fails.append(f"--expect {spec}: bad milliseconds")
                    continue
                lu = r["longest_unchanged_ms"]
                if lu is None or lu > lim + 1e-6:
                    fails.append(f"{name}: expected a change at least every {lim:g} ms, longest without one "
                                 + ("-" if lu is None else f"{lu:.1f} ms"))
            elif r["static_pairs"] or not r["pairs_in_window"]:
                fails.append(f"{name}: expected a change in every pair, {r['static_pairs']} static "
                             f"of {r['pairs_in_window']} (longest static run {r['longest_static_run']})")
        elif kind.startswith("changes="):
            lo, _, hi = kind[len("changes="):].partition("-")
            try:
                lo_i = int(lo)
                hi_i = int(hi) if hi else lo_i
            except ValueError:
                fails.append(f"--expect {spec}: bad count")
                continue
            if not lo_i <= r["changed_pairs"] <= hi_i:
                fails.append(f"{name}: expected {lo_i}..{hi_i} changed pairs, got {r['changed_pairs']}")
        else:
            fails.append(f"--expect {spec}: unknown rule (static, live[:MS], changes=A[-B])")
    return fails


def fmt_iv(ivs, limit=12):
    parts = [f"{a:.3f}" + (f"-{b:.3f}" if n > 1 else "") + f" ({n})" for a, b, n in ivs[:limit]]
    if len(ivs) > limit:
        parts.append(f"... {len(ivs) - limit} more")
    return " ".join(parts) or "-"


def print_report(rep, file=sys.stdout):
    p = lambda *a: print(*a, file=file)
    what = "consecutive frames" if rep["against"] == "prev" else f"each frame against frame {rep['against']}"
    p(f"{rep['frames']} frames over {rep['span_s']:.3f} s; comparing {what}; changed = more than "
      f"{rep['min_pixels']} pixels with luma difference > {rep['thresh']}")
    if rep["window"][0] is not None or rep["window"][1] is not None:
        p(f"window: {rep['window'][0]} .. {rep['window'][1]} s")
    for name, r in rep["regions"].items():
        p(f"\n[{name}] {r['x']},{r['y']} {r['w']}x{r['h']}" + (" (clipped)" if r["clipped"] else ""))
        p(f"  pairs {r['pairs_in_window']}: changed {r['changed_pairs']}, static {r['static_pairs']}; "
          f"longest static run {r['longest_static_run']}, longest changed run {r['longest_changed_run']}")
        lu = r["longest_unchanged_ms"]
        p(f"  longest time without a change: {'-' if lu is None else f'{lu:.1f} ms'}; "
          f"max diff {r['max_diff']}, max changed {r['max_changed'] * 100:.3f}%, mean diff {r['mean_diff']:.3f}")
        p(f"  changes at (s): {fmt_iv(r['change_intervals'])}")


def print_pairs(rep, file):
    print("region\tframe\tt_s\tdt_ms\tmean\tmax\tchanged_pct\tchanged_px\tis_changed", file=file)
    for name, r in rep["regions"].items():
        for p in r["pairs"] or []:
            dt = "" if p["dt_ms"] is None else f"{p['dt_ms']:.3f}"
            print(f"{name}\t{p['frame']}\t{p['t']:.6f}\t{dt}\t{p['mean']:.4f}\t{p['max']}\t"
                  f"{p['changed'] * 100:.4f}\t{p['changed_px']}\t{int(p['is_changed'])}", file=file)

# ---------------------------------------------------------------- self-test


def selftest():
    """Synthetic videos with known changes: consecutive pairs, odd crops on
    yuv420p, VFR timestamps and --against."""
    tmp = tempfile.mkdtemp(prefix="framediff-selftest-")
    fails = []
    try:
        vid = os.path.join(tmp, "syn.mkv")
        # 12 frames at 10 fps, black 320x240:
        #  box A (40x40 at 10,10) only in frame 5        -> pairs 4-5 and 5-6 change
        #  box B (20x20 at 201,101) from frame 8 on      -> pair 7-8 changes
        #  a 1-pixel-wide line at x=301 moving down by one row per frame -> every pair
        #  a faint box C (luma +12, 30x30 at 100,150) in frames 9..10 -> ghost-like
        fc = ("[0:v]drawbox=x=10:y=10:w=40:h=40:c=white:t=fill:enable='eq(n,5)',"
              "drawbox=x=201:y=101:w=20:h=20:c=white:t=fill:enable='gte(n,8)'[b];"
              "[b][1:v]overlay=x=301:y='n*5':eval=frame,"
              "drawbox=x=100:y=150:w=30:h=30:c=0x0e0e0e:t=fill:enable='between(n,9,10)',format=yuv420p")
        subprocess.run(["ffmpeg", "-hide_banner", "-nostdin", "-loglevel", "error", "-y",
                        "-f", "lavfi", "-i", "color=c=black:s=320x240:r=10:d=1.2",
                        "-f", "lavfi", "-i", "color=c=white:s=1x4:r=10:d=1.2",
                        "-filter_complex", fc, "-c:v", "libx264", "-preset", "ultrafast", "-crf", "0",
                        vid], check=True)
        regions = ["A=10,10,40,40", "B=200,100,21,21", "line=300,0,3,240", "C=100,150,30,30",
                   "quiet=60,60,30,30", "edge=310,230,50,50"]
        base = [vid, "--json"] + sum((["--region", r] for r in regions), [])

        def go(extra):
            p = subprocess.run([sys.executable, "-I", os.path.abspath(__file__)] + base + extra,
                               capture_output=True, text=True)
            if p.returncode not in (0, 1):
                raise RuntimeError(p.stderr)
            return json.loads(p.stdout), p.returncode

        rep, _ = go([])
        R = rep["regions"]
        want = {"A": ([5, 6], None), "B": ([8], None), "C": ([9, 11], None), "quiet": ([], None)}
        for name, (frames, _) in want.items():
            got = [p["frame"] for p in R[name]["pairs"] if p["is_changed"]]
            if got != frames:
                fails.append(f"{name}: changed pairs at frames {got}, want {frames}")
        if R["line"]["changed_pairs"] != 11 or R["line"]["static_pairs"] != 0:
            fails.append(f"line: {R['line']['changed_pairs']} changed / {R['line']['static_pairs']} static")
        b8 = next(p for p in R["B"]["pairs"] if p["frame"] == 8)
        if b8["changed_px"] != 400:  # exact crop on yuv420p at odd x,y,w,h
            fails.append(f"B: frame 8 changed {b8['changed_px']} px, want 400")
        c9 = next(p for p in R["C"]["pairs"] if p["frame"] == 9)
        if not (9 <= c9["max"] <= 15 and c9["changed_px"] == 900):
            fails.append(f"C: faint box max {c9['max']} changed {c9['changed_px']} (want ~12 and 900)")
        if not R["edge"]["clipped"] or (R["edge"]["w"], R["edge"]["h"]) != (10, 10):
            fails.append(f"edge: clipping {R['edge']}")
        if abs(R["A"]["pairs"][0]["t"] - 0.1) > 1e-6 or abs(R["A"]["pairs"][0]["dt_ms"] - 100) > 1e-3:
            fails.append(f"A: first pair at {R['A']['pairs'][0]['t']} dt {R['A']['pairs'][0]['dt_ms']}")
        if abs(R["quiet"]["longest_unchanged_ms"] - 1100) > 1e-3:
            fails.append(f"quiet: longest unchanged {R['quiet']['longest_unchanged_ms']}")
        if R["A"]["change_intervals"] != [[0.5, 0.6, 2]]:
            fails.append(f"A: intervals {R['A']['change_intervals']}")

        # Checks and the window.
        _, rc = go(["--expect", "quiet:static", "--expect", "line:live", "--expect", "A:changes=2",
                    "--expect", "line:live:100"])
        if rc != 0:
            fails.append(f"--expect that should pass exited {rc}")
        _, rc = go(["--expect", "A:static"])
        if rc != 1:
            fails.append(f"--expect A:static should fail, exited {rc}")
        rep, rc = go(["--from", "0.65", "--to", "0.75", "--expect", "A:static", "--expect", "B:static"])
        if rc != 0:
            fails.append(f"window 0.65..0.75 should be static for A and B, exited {rc}")
        # A window reaching past the end is clipped to the recording.
        rep, rc = go(["--from", "-5", "--to", "99", "--expect", "line:live:100"])
        if rc != 0 or abs(rep["regions"]["quiet"]["longest_unchanged_ms"] - 1100) > 1e-3:
            fails.append(f"window -5..99: exit {rc}, quiet {rep['regions']['quiet']['longest_unchanged_ms']}")

        # Against the last frame: B and C differ before they appear/after C goes away.
        rep, _ = go(["--against", "last"])
        R = rep["regions"]
        got = [p["frame"] for p in R["B"]["pairs"] if p["is_changed"]]
        if got != list(range(0, 8)):
            fails.append(f"against last: B differs at {got}, want 0..7")
        got = [p["frame"] for p in R["C"]["pairs"] if p["is_changed"]]
        if got != [9, 10]:
            fails.append(f"against last: C differs at {got}, want [9, 10]")
        got = [p["frame"] for p in R["A"]["pairs"] if p["is_changed"]]
        if got != [5]:
            fails.append(f"against last: A differs at {got}, want [5]")

        # Variable frame rate: drop frames 3, 4 and 7 and keep the timestamps.
        vfr = os.path.join(tmp, "vfr.mkv")
        subprocess.run(["ffmpeg", "-hide_banner", "-nostdin", "-loglevel", "error", "-y", "-i", vid,
                        "-vf", "select='not(eq(n\\,3)+eq(n\\,4)+eq(n\\,7))'", "-fps_mode", "passthrough",
                        "-c:v", "libx264", "-preset", "ultrafast", "-crf", "0", vfr], check=True)
        p = subprocess.run([sys.executable, "-I", os.path.abspath(__file__), vfr, "--json",
                            "--region", "A=10,10,40,40"], capture_output=True, text=True, check=True)
        R = json.loads(p.stdout)["regions"]["A"]
        ts = [round(q["t"], 3) for q in R["pairs"]]
        if ts != [0.1, 0.2, 0.5, 0.6, 0.8, 0.9, 1.0, 1.1]:
            fails.append(f"vfr: pair times {ts}")
        got = [round(q["t"], 3) for q in R["pairs"] if q["is_changed"]]
        if got != [0.5, 0.6]:
            fails.append(f"vfr: A changed at {got}, want [0.5, 0.6]")
        dt = [round(q["dt_ms"]) for q in R["pairs"]]
        if dt != [100, 100, 300, 100, 200, 100, 100, 100]:
            fails.append(f"vfr: intervals {dt}")
    except (subprocess.CalledProcessError, RuntimeError, json.JSONDecodeError, KeyError, StopIteration) as e:
        fails.append(f"exception: {e!r}")
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
    if fails:
        print("SELFTEST FAILED:\n  " + "\n  ".join(fails))
        return 1
    print("selftest ok")
    return 0

# ---------------------------------------------------------------- main


def main():
    ap = argparse.ArgumentParser(description="Per-region frame differences of a recording (ffmpeg).",
                                 formatter_class=argparse.RawDescriptionHelpFormatter, epilog=__doc__)
    ap.add_argument("video", nargs="?")
    ap.add_argument("--region", "-r", action="append", default=[], metavar="[NAME=]X,Y,W,H")
    ap.add_argument("--against", default="prev", metavar="prev|first|last|N",
                    help="compare with the previous frame (default) or with one fixed frame")
    ap.add_argument("--thresh", type=int, default=4, metavar="LEVELS",
                    help="a pixel changed when its luma difference is above this (default 4)")
    ap.add_argument("--min-pixels", type=int, default=0, metavar="N",
                    help="a pair changed when more than N pixels changed (default 0)")
    ap.add_argument("--from", dest="t_from", type=float, metavar="S", help="window start (pts seconds)")
    ap.add_argument("--to", dest="t_to", type=float, metavar="S", help="window end (pts seconds)")
    ap.add_argument("--expect", action="append", default=[], metavar="NAME:RULE")
    ap.add_argument("--pairs", action="store_true", help="print one line per pair and region")
    ap.add_argument("--tsv", metavar="FILE", help="write the per-pair table (- for stdout)")
    ap.add_argument("--json", action="store_true", help="print the report as JSON")
    ap.add_argument("--verbose", "-v", action="store_true", help="show the ffmpeg command")
    ap.add_argument("--selftest", action="store_true")
    args = ap.parse_args()
    if args.selftest:
        return selftest()
    if not args.video:
        ap.error("VIDEO is required")
    if not os.path.isfile(args.video):
        die(f"{args.video}: no such file")
    if not 0 <= args.thresh <= 254:
        die("--thresh must be 0..254")
    for tool in ("ffmpeg", "ffprobe"):
        if shutil.which(tool) is None:
            die(f"{tool} not found", 1)
    w, h, pix_fmt, times = probe(args.video)
    if len(times) < 2 and args.against == "prev":
        die(f"{args.video}: {len(times)} frame(s), nothing to compare", 1)
    specs = args.region or [f"full=0,0,{w},{h}"]
    regions = [parse_region(s, w, h, i) for i, s in enumerate(specs)]
    names = [r["name"] for r in regions]
    if len(set(names)) != len(names):
        die("region names must be unique")
    raw = measure(args.video, regions, args, w, h, pix_fmt, len(times))
    rep = analyse(regions, raw, times, args)
    rep["video"] = {"path": args.video, "width": w, "height": h, "pix_fmt": pix_fmt}
    fails = check(rep, args.expect)
    rep["failures"] = fails
    if args.tsv:
        if args.tsv == "-":
            print_pairs(rep, sys.stdout)
        else:
            with open(args.tsv, "w", encoding="utf-8") as fh:
                print_pairs(rep, fh)
    if args.json:
        json.dump(rep, sys.stdout, indent=1)
        print()
    else:
        if args.pairs:
            print_pairs(rep, sys.stdout)
            print()
        print_report(rep)
        if fails:
            print("\nFAILED:\n  " + "\n  ".join(fails))
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
