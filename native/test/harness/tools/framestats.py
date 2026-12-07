#!/usr/bin/env python3
"""Frame timing of a recording: one line per frame from ffprobe (pts_time).

usage: framestats.py VIDEO [EXPECTED_HZ]
Prints frame count, duration, mean fps and a histogram of frame intervals
in units of the expected refresh period (1 = every frame captured, 2 = one
refresh missed, ...). With wf-recorder's default damage-driven capture the
timestamps are the compositor's, so a continuously animating client should
give ~all intervals at 1 period.
"""
import subprocess
import sys
from collections import Counter

video = sys.argv[1]
hz = float(sys.argv[2]) if len(sys.argv) > 2 else 59.951
out = subprocess.run(
    ["ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries",
     "frame=pts_time", "-of", "csv=p=0", video],
    capture_output=True, text=True, check=True).stdout
ts = [float(x.strip().strip(",")) for x in out.split() if x.strip().strip(",") not in ("", "N/A")]
if len(ts) < 2:
    sys.exit(f"{video}: {len(ts)} frames")
ts.sort()
iv = [b - a for a, b in zip(ts, ts[1:])]
period = 1.0 / hz
hist = Counter(max(1, round(d / period)) for d in iv)
dur = ts[-1] - ts[0]
print(f"{video}")
print(f"  frames {len(ts)}, span {dur:.3f}s, mean {(len(ts) - 1) / dur:.2f} fps (refresh {hz} Hz)")
print(f"  interval min {min(iv) * 1000:.2f} ms, max {max(iv) * 1000:.2f} ms, "
      f"median {sorted(iv)[len(iv) // 2] * 1000:.2f} ms")
print("  intervals in refresh periods: " + ", ".join(f"{k}x: {v}" for k, v in sorted(hist.items())))
