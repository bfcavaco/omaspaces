#!/usr/bin/env python3
"""presented.py: frame timing of the Omaspaces native plugin, from its
debug_timing log ($XDG_STATE_HOME/omaspaces/timing.log; in the harness under
the instance's xdg/state).

usage: python3 -I presented.py [OPTIONS] LOG [LOG...]
       python3 -I presented.py --selftest

Prints, per output:
  * presented intervals in refresh periods (histogram; "1x" = no refresh
    missed), overall and inside zoom animations; each interval over 1.5
    refreshes inside an animation with its likely cause from the render lines
    (see classify_gap: plugin-draw, slow-render, busy, skipped, stall);
  * key -> first frame latency: for every Alt+Up that opened the overview, the
    time from the key's own timestamp to the presentation of the first frame
    with e <= 0.95 (--threshold), with p50/p95/max; also to that frame's
    predicted presentation time (begin t=), where the harness's "presented"
    (the commit) says nothing about the vblank;
  * the first presented frame after each key and its e against the curve, at
    its presentation time and at the time the plugin predicted (begin t=);
  * delta-e: for consecutive presented frames inside an animation, the change
    of e against the curve's change between their presentation times, and
    between their predicted times;
  * prediction error |predicted t - presented| when render lines carry t.
In the nested headless harness "presented" comes at the commit, about one
refresh before the predicted vblank (timer-paced frames): there only the
"predicted" checks and relative latencies mean anything.

Log format (tolerant): one event per line, "<CLOCK_MONOTONIC ns> <event>
key=value ...". Unknown events, keys and malformed lines are counted and
skipped; the design's other events (post_windows, wake, pump, preblur,
culled, fault, load, unload) are counted as "not analysed". Event names are
matched without case and punctuation:
  key stamp   key, key_stamp, keystamped, keypress   (time_ms=, ms=, key_ns=, kt=; at= the plugin's
                                                      stamp, used when within 1.05 ms after time_ms;
                                                      state=)
  toggle      toggle, anchor                         (anchor=/start= ns; state= before the toggle,
                                                      want=open|close|toggle, declined=<why>|-;
                                                      or dir=open|close)
  close       close, commit                          (a close at the last key stamped <= 5 ms before)
  cancel      cancel, cancelled                      (an instant close)
  segment     segment, seg, retarget, anim, zoom     (from= to= start= dur_ms=|dur= curve=)
  transition  transition, state                      (from= to= state names, may carry a segment)
  render      render_begin, begin, frame             (mon= t=|predicted= e= serial=)
  presented   presented, present, presentation      (mon= t=|when=|ts= [e=] [serial=])
  render end  render_post, post                      (mon= [serial=])
  draw        draw                                   (mon= cpu_us=: the plugin's draw, summed per frame)
Monitor keys: mon, monitor, m, output. Times are ns; values in ms or us are
converted by the unit that puts them closest to the line's own timestamp.
Any line may carry hz=, refresh_hz=, refresh_mhz= or period_ns= for its
monitor. A render is paired with the next presentation of its monitor (not
with one more than 250 ms later: a log cut into windows). Curves:
easeOutQuint (default, bezier 0.23,1,0.32,1), qml (0.3,0,0.15,1), outCubic,
linear, or bezier:x1,y1,x2,y2. When the log has no
segment lines (the plugin writes none), segments are inferred from the toggles
with the plugin's rules (open: 1 -> 0 in --open-ms from the anchor; a toggle
while opening/open reverses to 1 in max(refresh, --close-ms*(1-e0)); a toggle
while closing reverses to 0 in max(refresh, --open-ms*e0)); declined toggles
and toggles that change nothing are skipped.

Exit status: 0, or 1 when --max-p95-ms / --max-ms / --max-interval are
violated (for test scripts), 2 on usage errors.
"""
import argparse
import json
import math
import random
import re
import sys
from collections import Counter, defaultdict

DEFAULT_HZ = 59.951

# ---------------------------------------------------------------- curves


def bezier(x1, y1, x2, y2):
    def x_of(t):
        u = 1.0 - t
        return 3 * x1 * u * u * t + 3 * x2 * u * t * t + t * t * t

    def y_of(t):
        u = 1.0 - t
        return 3 * y1 * u * u * t + 3 * y2 * u * t * t + t * t * t

    def ease(x):
        if x <= 0.0:
            return 0.0
        if x >= 1.0:
            return 1.0
        lo, hi = 0.0, 1.0
        for _ in range(60):  # x(t) is monotonic for x1, x2 in [0, 1]
            mid = (lo + hi) / 2
            if x_of(mid) < x:
                lo = mid
            else:
                hi = mid
        return y_of((lo + hi) / 2)

    return ease


CURVES = {
    "easeoutquint": bezier(0.23, 1.0, 0.32, 1.0),
    "qml": bezier(0.3, 0.0, 0.15, 1.0),
    "outcubic": lambda x: 1 - (1 - min(max(x, 0.0), 1.0)) ** 3,
    "linear": lambda x: min(max(x, 0.0), 1.0),
}


def curve_by_name(name):
    if not name:
        return CURVES["easeoutquint"], "easeOutQuint"
    n = re.sub(r"[^a-z0-9.,:]", "", str(name).lower())
    if n.startswith("bezier:") or re.fullmatch(r"[0-9.]+,[0-9.]+,[0-9.]+,[0-9.]+", n):
        try:
            pts = [float(v) for v in n.split(":")[-1].split(",")]
            if len(pts) == 4:
                return bezier(*pts), "bezier:" + ",".join(f"{p:g}" for p in pts)
        except ValueError:
            pass
    for key, fn in CURVES.items():
        if n.replace(",", "") == key:
            return fn, name
    if n in ("default", "workspaces", "zoom", "easeout"):
        return CURVES["easeoutquint"], "easeOutQuint"
    return None, name


class Segment:
    def __init__(self, start, e_from, e_to, dur_ns, curve_name=None, source="log", seen=None):
        self.start = start
        # when the compositor knew of it (the line that started it): a render begun earlier, even
        # after the key's own time (start), still drew the previous timeline
        self.seen = start if seen is None else max(start, seen)
        self.e_from = e_from
        self.e_to = e_to
        self.dur = max(dur_ns, 0)
        self.ease, self.curve_name = curve_by_name(curve_name)
        if self.ease is None:
            self.ease = CURVES["easeoutquint"]
        self.source = source

    @property
    def end(self):
        return self.start + self.dur

    def value(self, t):
        if self.dur <= 0 or t >= self.end:
            return self.e_to
        if t <= self.start:
            return self.e_from
        return self.e_from + (self.e_to - self.e_from) * self.ease((t - self.start) / self.dur)

    def __repr__(self):
        return (f"Segment({self.e_from:.3f}->{self.e_to:.3f} at {self.start} "
                f"for {self.dur / 1e6:.1f} ms, {self.curve_name}, {self.source})")


class Model:
    """e(t) as a sequence of segments; each new segment starts from the
    previous one's value at its start (the plugin's retarget)."""

    def __init__(self):
        self.segs = []

    def add(self, seg):
        self.segs.append(seg)
        self.segs.sort(key=lambda s: s.start)

    def segment_at(self, t):
        cur = None
        for s in self.segs:
            if s.start <= t:
                cur = s
            else:
                break
        return cur

    def value(self, t):
        s = self.segment_at(t)
        return 1.0 if s is None else s.value(t)

    def animating(self, t, slack_ns=0):
        s = self.segment_at(t)
        return s is not None and s.start <= t <= s.end + slack_ns

# ---------------------------------------------------------------- parsing


EVENTS = {
    "key": {"key", "keystamp", "keystamped", "keypress", "stamp"},
    "toggle": {"toggle", "anchor"},
    "close": {"close", "commit"},
    "cancel": {"cancel", "cancelled"},
    "segment": {"segment", "seg", "retarget", "anim", "zoom"},
    "transition": {"transition", "state", "statechange"},
    "begin": {"renderbegin", "begin", "frame", "renderstart", "rb"},
    "post": {"renderpost", "post", "renderend"},
    "presented": {"presented", "present", "presentation"},
    "draw": {"draw"},
}
EVENT_OF = {alias: kind for kind, aliases in EVENTS.items() for alias in aliases}
# Other events of the design's log (section 11.1) that this script counts but does not analyse.
OTHER_EVENTS = {"postwindows", "wake", "pump", "pumps", "preblur", "nestedpreblur", "culled", "cull",
                "fault", "load", "unload", "reload", "config"}
MON_KEYS = ("mon", "monitor", "m", "output", "out")
NUM_RE = re.compile(r"^([-+]?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?)(ns|us|ms|s)?$")


def norm(s):
    return re.sub(r"[^a-z0-9]", "", s.lower())


def num(v):
    """number or None; a unit suffix (ns/us/ms/s) is applied (result in ns)."""
    m = NUM_RE.match(v)
    if not m:
        return None
    x = float(m.group(1))
    unit = m.group(2)
    if unit:
        return x * {"ns": 1, "us": 1e3, "ms": 1e6, "s": 1e9}[unit]
    return x


def as_ns(x, ref):
    """x is a CLOCK_MONOTONIC time in ns, us or ms: pick the unit that puts it
    closest to the line's own timestamp (within a day). The closest, not the
    first within a day: after a short uptime a time in ms is also "within a
    day" of the line's time when read as ns."""
    if x is None:
        return None
    mul = min((1.0, 1e6, 1e3), key=lambda m: abs(x * m - ref))
    if abs(x * mul - ref) < 86400e9:
        return int(x * mul)
    return int(x)


class Event:
    __slots__ = ("ns", "kind", "raw", "mon", "f", "lineno")

    def __init__(self, ns, kind, raw, mon, f, lineno):
        self.ns, self.kind, self.raw, self.mon, self.f, self.lineno = ns, kind, raw, mon, f, lineno

    def get(self, *keys):
        for k in keys:
            if k in self.f:
                return self.f[k]
        return None

    def getnum(self, *keys):
        v = self.get(*keys)
        return num(v) if v is not None else None

    def time(self, *keys):
        return as_ns(self.getnum(*keys), self.ns)


def parse(paths):
    events, skipped, unknown = [], 0, Counter()
    for path in paths:
        fh = sys.stdin if path == "-" else open(path, encoding="utf-8", errors="replace")
        with fh:
            for lineno, line in enumerate(fh, 1):
                parts = line.split()
                if len(parts) < 2:
                    skipped += bool(parts)
                    continue
                try:
                    ns = int(parts[0])
                except ValueError:
                    try:
                        ns = int(float(parts[0]))
                    except ValueError:
                        skipped += 1
                        continue
                kind = EVENT_OF.get(norm(parts[1]))
                if kind is None:
                    unknown[parts[1]] += 1
                    continue
                f = {}
                for tok in parts[2:]:
                    if "=" in tok:
                        k, v = tok.split("=", 1)
                        f[norm(k)] = v.strip(",;")
                mon = None
                for k in MON_KEYS:
                    if k in f:
                        mon = f[k]
                        break
                events.append(Event(ns, kind, parts[1], mon, f, lineno))
    events.sort(key=lambda e: (e.ns, e.lineno))
    return events, skipped, unknown

# ---------------------------------------------------------------- analysis


def quantum(t):
    """1 ms for a time that was logged in whole milliseconds (SKeyEvent::timeMs
    and anchors derived from it): the real event can be up to 1 ms later."""
    return 1e6 if t is not None and int(t) % 1_000_000 == 0 else 0.0


def pct(values, p):
    if not values:
        return None
    v = sorted(values)
    k = (len(v) - 1) * p / 100.0
    lo, hi = math.floor(k), math.ceil(k)
    return v[lo] + (v[hi] - v[lo]) * (k - lo)


def fmt_ms(x):
    return "-" if x is None else f"{x:.2f}"


def is_open_toggle(ev):
    d = norm(ev.get("dir", "direction", "to", "target") or "")
    if d in ("open", "opening", "mosaic", "0", "in"):
        return True
    if d in ("close", "closing", "desktop", "1", "out"):
        return False
    return None


def toggle_effect(ev):
    """'open', 'close', 'skip' (declined or no change) or None (unknown: alternate)
    for a toggle line. The plugin's toggle lines carry the state before the
    toggle (state=), want=open|close|toggle and declined=<why>|-; its close and
    commit lines are closes, its cancel lines an instant close."""
    if ev.kind == "close":
        return "close"
    if ev.kind == "cancel":
        return "cancel"
    declined = ev.get("declined")
    if declined is not None and norm(declined) not in ("", "0", "none", "false", "no"):
        return "skip"
    st = norm(ev.get("state") or "")
    want = norm(ev.get("want") or "")
    if st in ("closed", "closing", "opening", "open"):
        opening = st in ("closed", "closing")
        if (want == "open" and not opening) or (want == "close" and opening):
            return "skip"
        return "open" if opening else "close"
    if st == "cancelled":
        return "skip"
    d = is_open_toggle(ev)
    return None if d is None else ("open" if d else "close")


def segment_from_event(ev, model):
    """A segment when the line carries one (to= plus dur= or dur_ms=)."""
    to = ev.getnum("to", "eto", "target")
    dur = ev.getnum("durms", "dur", "duration", "durationms")
    if to is None or dur is None or not (-0.5 <= to <= 1.5):
        return None
    dur_ns = dur * 1e6 if "durms" in ev.f or "durationms" in ev.f or dur < 10000 else dur
    start = ev.time("start", "anchor", "t0", "begin") or ev.ns
    e_from = ev.getnum("from", "efrom", "e0")
    if e_from is None or not (-0.5 <= e_from <= 1.5):
        e_from = model.value(start)
    return Segment(start, e_from, to, dur_ns, ev.get("curve", "bezier"), "log", seen=ev.ns)


def build(events, args):
    mons = defaultdict(lambda: {"frames": [], "pending": None, "hz": None, "posts": []})
    keys, toggles, logged_segments = [], [], []
    model = Model()
    for ev in events:
        if ev.mon is not None:
            m = mons[ev.mon]
            hz = ev.getnum("hz", "refreshhz", "refresh")
            if hz is None and ev.getnum("refreshmhz") is not None:
                hz = ev.getnum("refreshmhz") / 1000.0
            if hz is None and ev.getnum("periodns", "period") is not None:
                hz = 1e9 / ev.getnum("periodns", "period")
            if hz and 10 < hz < 1000:
                m["hz"] = hz
        if ev.kind == "key":
            st = norm(ev.get("state", "pressed") or "pressed")
            if st in ("released", "release", "0", "up"):
                continue
            kt = ev.time("keyns", "kt", "timens", "t", "timems", "keyms", "ms", "time")
            at = ev.time("at", "stamp")  # the plugin's stamp: the key's ms time refined by its receipt
            if kt is None or not (ev.ns - 1e9 <= kt <= ev.ns + 5e6):
                kt, slack = (at if at is not None else ev.ns), 0.0  # not a key time (wtype sends 0)
            elif at is not None and kt <= at <= kt + 1.05e6:
                kt, slack = at, 0.0
            else:
                slack = quantum(kt)
            keys.append({"ns": kt, "line_ns": ev.ns, "at": at, "sym": ev.get("sym", "key", "keysym", "code"),
                         "slack": slack})
        elif ev.kind in ("toggle", "segment", "transition"):
            seg = segment_from_event(ev, model)
            if seg is not None:
                model.add(seg)
                logged_segments.append(seg)
            if ev.kind == "toggle":
                toggles.append(ev)
        elif ev.kind in ("close", "cancel"):
            toggles.append(ev)
        elif ev.kind == "begin" and ev.mon is not None:
            mons[ev.mon]["pending"] = {
                "begin": ev.ns,
                "pred": ev.time("t", "predicted", "pred", "pt", "target"),
                "e": ev.getnum("e", "zoom", "ez"),
                "serial": ev.get("serial", "seq", "n"),
            }
        elif ev.kind == "post" and ev.mon is not None:
            p = mons[ev.mon]["pending"]
            if p is not None and p.get("post") is None:
                p["post"] = ev.ns
        elif ev.kind == "draw" and ev.mon is not None:
            p = mons[ev.mon]["pending"]
            cpu = ev.getnum("cpuus", "cpu")
            if p is not None and cpu is not None:
                p["cpu_us"] = p.get("cpu_us", 0.0) + cpu
        elif ev.kind == "presented" and ev.mon is not None:
            m = mons[ev.mon]
            ts = ev.time("t", "when", "ts", "presented", "time") or ev.ns
            p = m["pending"]
            serial = ev.get("serial", "seq", "n")
            if p is not None and serial is not None and p["serial"] is not None and p["serial"] != serial:
                p = None  # the render that was presented is not the last one logged
            if p is not None and ts - p["begin"] > 250e6:
                p = None  # a render left without its presentation (a log cut into windows, an idle gap)
            e = ev.getnum("e", "zoom", "ez")
            if e is None and p is not None:
                e = p["e"]
            m["frames"].append({"ts": ts, "e": e, "pred": p["pred"] if p else None,
                                "begin": p["begin"] if p else None, "post": p.get("post") if p else None,
                                "cpu_us": p.get("cpu_us") if p else None})
            m["pending"] = None

    for m in mons.values():
        m["frames"].sort(key=lambda f: f["ts"])
        if m["hz"] is None:
            iv = [b["ts"] - a["ts"] for a, b in zip(m["frames"], m["frames"][1:]) if b["ts"] > a["ts"]]
            med = pct(iv, 50)
            if args.hz:
                m["hz"] = args.hz
            elif med and 1e9 / 240 < med < 1e9 / 30 and len(iv) > 5:
                m["hz"] = 1e9 / med
            else:
                m["hz"] = DEFAULT_HZ
        if args.hz:
            m["hz"] = args.hz

    # Toggles anchored at the key that caused them (a key stamp at most 50 ms
    # before the toggle line; the plugin clamps its anchor the same way).
    key_times = sorted(k["ns"] for k in keys)
    stamps = sorted((k["line_ns"], k["at"] if k["at"] is not None else k["ns"]) for k in keys)
    anchors = []
    for tg in toggles:
        a = tg.time("anchor", "start", "t0", "keyns", "kt")
        if a is None and tg.kind in ("close", "cancel"):
            if tg.kind == "close":
                cand = [at for seen, at in stamps if tg.ns - 5e6 <= seen <= tg.ns]
                a = cand[-1] if cand else tg.ns
            else:
                a = tg.ns
        if a is None:
            cand = [k for k in key_times if tg.ns - 50e6 <= k <= tg.ns]
            a = cand[-1] if cand else tg.ns
        anchors.append((a, tg))
    # In the order the toggles happened (their lines), each anchored no earlier than the one
    # before: key times in whole milliseconds (vkbd) can stamp the second press of a 0 ms double
    # press before the first one, and the plugin then reverses at e = 1 right at the open's start.
    anchors.sort(key=lambda x: x[1].ns)
    for i in range(1, len(anchors)):
        if anchors[i][0] < anchors[i - 1][0]:
            anchors[i] = (anchors[i - 1][0], anchors[i][1])

    if not logged_segments:  # infer from the toggles (design rules, see the docstring)
        target = 1.0
        open_ns, close_ns = args.open_ms * 1e6, args.close_ms * 1e6
        for a, tg in anchors:
            e0 = model.value(a)
            eff = toggle_effect(tg)
            if eff == "skip" or (eff == "close" and target == 1.0) or (eff == "cancel" and e0 >= 0.999):
                continue  # declined, no change, or a close of something not open
            period = 1e9 / DEFAULT_HZ
            if eff == "cancel":
                model.add(Segment(a, e0, 1.0, 0, None, "inferred", seen=tg.ns))
                target = 1.0
                continue
            want_open = (target == 1.0) if eff is None else eff == "open"
            if want_open:
                dur = open_ns if e0 >= 0.999 else max(open_ns * e0, period)
                model.add(Segment(a, e0, 0.0, dur, None, "inferred", seen=tg.ns))
                target = 0.0
            else:
                model.add(Segment(a, e0, 1.0, max(close_ns * (1 - e0), period), None, "inferred", seen=tg.ns))
                target = 1.0

    # Keys that opened the overview: a segment towards the mosaic starts at
    # the key (within 1 ms before, a key time logged in ms, and 50 ms after)
    # while e was ~1 (closed).
    # One key per opening segment: the last key at or before its start (chords such as Alt+Up
    # log both keys within microseconds; the second one is the bind's).
    opens = []
    for seg in model.segs:
        if not (seg.e_to < 0.5 and model.value(seg.start - 1) >= 0.999):
            continue
        cand = [k for k in keys if seg.start - 50e6 <= k["ns"] <= seg.start + 1e6]
        if cand:
            opens.append(max(cand, key=lambda k: (k["ns"], k["line_ns"])))
    if not model.segs:  # no toggles or segments at all: every key counts
        opens = list(keys)
    return mons, keys, opens, model, logged_segments


# A presented interval over 1.5 refreshes and what the log says about its cause, from the renders
# (begin -> post, every output: they share one thread) that overlap it:
#   plugin-draw  a plugin draw (the draw lines' cpu_us) of >= 2 ms, or plugin draws filling
#                >= 25 % of the interval
#   slow-render  one render took >= 0.75 refresh while the plugin's draw in it was short
#   busy         the renders of all outputs filled >= 50 % of the interval: the render thread was
#                saturated (with short plugin draws)
#   skipped      other outputs rendered in the interval, the thread was mostly idle, and this one
#                began no frame: no frame was asked for this output in time
#   stall        nothing was rendered on any output in the interval (the compositor or the host)
# In the nested headless harness, slow-render, busy and stall are the harness's rendering and
# scheduling (judged on real page flips); plugin-draw and skipped point at the plugin.
def classify_gap(name, a, b, renders, period):
    lo, hi = a["ts"], b["ts"]
    inside = [r for r in renders if r[0] < hi and r[1] > lo]  # (begin, post, mon, cpu_us)
    span = max(1, hi - lo)
    busy = sum(min(r[1], hi) - max(r[0], lo) for r in inside) / span
    plugin = sum((r[3] or 0) * 1e3 for r in inside) / span
    heavy = max(inside, key=lambda r: r[3] or 0, default=None)
    if heavy is not None and ((heavy[3] or 0) >= 2000 or plugin >= 0.25):
        return "plugin-draw", f"mon {heavy[2]}: plugin draw {heavy[3] / 1000:.2f} ms; plugin draws {100 * plugin:.0f}% of the interval"
    slow = [r for r in inside if r[1] - r[0] >= 0.75 * period]
    if slow:
        r = max(slow, key=lambda r: r[1] - r[0])
        return "slow-render", f"mon {r[2]}: render {(r[1] - r[0]) / 1e6:.1f} ms, plugin draw {(r[3] or 0) / 1000:.2f} ms"
    if busy >= 0.5:
        return "busy", f"renders filled {100 * busy:.0f}% of the interval, plugin draws {100 * plugin:.1f}%"
    if any(r[2] != name for r in inside):
        return "skipped", f"other outputs rendered, renders filled {100 * busy:.0f}% of the interval"
    return "stall", "no output rendered in the interval"


def analyse(mons, keys, opens, model, args):
    report = {"outputs": {}, "keys": len(keys), "open_keys": len(opens),
              "segments": [repr(s) for s in model.segs[:50]]}
    renders = sorted((f["begin"], f["post"], name, f.get("cpu_us")) for name, m in mons.items()
                     for f in m["frames"] if f.get("begin") and f.get("post"))
    for name in sorted(mons):
        m = mons[name]
        frames, period = m["frames"], 1e9 / m["hz"]
        r = {"hz": round(m["hz"], 3), "frames": len(frames)}
        iv = [(a, b) for a, b in zip(frames, frames[1:])]
        hist = Counter(max(1, round((b["ts"] - a["ts"]) / period)) for a, b in iv)
        def in_anim(a, b):  # both frames inside one animation, or across a reversal (not an idle gap)
            if not (model.animating(a["ts"], period) and model.animating(b["ts"], period)):
                return False
            sa, sb = model.segment_at(a["ts"]), model.segment_at(b["ts"])
            return sa is sb or sb.start <= sa.end
        anim = [(a, b) for a, b in iv if in_anim(a, b)]
        hist_anim = Counter(max(1, round((b["ts"] - a["ts"]) / period)) for a, b in anim)
        r["intervals"] = dict(sorted(hist.items()))
        r["intervals_in_animation"] = dict(sorted(hist_anim.items()))
        r["over_1_5_periods"] = sum(1 for a, b in iv if b["ts"] - a["ts"] > 1.5 * period)
        r["over_1_5_periods_in_animation"] = sum(1 for a, b in anim if b["ts"] - a["ts"] > 1.5 * period)
        gaps = []
        for a, b in anim:
            if b["ts"] - a["ts"] > 1.5 * period:
                cause, detail = classify_gap(name, a, b, renders, period)
                gaps.append({"from_ns": a["ts"], "to_ns": b["ts"], "ms": round((b["ts"] - a["ts"]) / 1e6, 2),
                             "cause": cause, "detail": detail})
        r["over_1_5_in_animation_gaps"] = gaps
        r["over_1_5_causes"] = dict(sorted(Counter(g["cause"] for g in gaps).items()))
        r["max_interval_ms"] = max(((b["ts"] - a["ts"]) / 1e6 for a, b in iv), default=None)

        lat, lat_pred, first_err, first_err_pred, missing = [], [], [], [], 0
        per_key = []
        for k in opens:
            hit = next((f for f in frames if f["ts"] >= k["ns"] and f["e"] is not None and f["e"] <= args.threshold
                        and f["ts"] - k["ns"] <= args.window_ms * 1e6), None)
            # the first frame that could react to the key: rendered after it (after the
            # compositor got it, when the plugin logged that: its key line's own time)
            earliest = k["ns"] + k["slack"]
            if k.get("at") is not None:
                earliest = max(earliest, k["line_ns"])
            first = next((f for f in frames if f["ts"] >= k["ns"] and f["e"] is not None
                          and (f["begin"] is None or f["begin"] >= earliest)), None)
            entry = {"key_ns": k["ns"]}
            if hit is None:
                missing += 1
                entry["latency_ms"] = None
            else:
                entry["latency_ms"] = (hit["ts"] - k["ns"]) / 1e6
                lat.append(entry["latency_ms"])
                if hit["pred"] is not None:  # to the presentation time the plugin predicted for it
                    entry["latency_pred_ms"] = (hit["pred"] - k["ns"]) / 1e6
                    lat_pred.append(entry["latency_pred_ms"])
            if first is not None and first["ts"] - k["ns"] <= args.window_ms * 1e6:
                exp = model.value(first["ts"]) if model.segs else None
                entry["first_frame_ms"] = (first["ts"] - k["ns"]) / 1e6
                entry["first_e"] = first["e"]
                entry["first_e_expected"] = exp
                if exp is not None:
                    seg = model.segment_at(first["ts"])
                    span = abs(seg.e_to - seg.e_from) if seg else 1.0
                    first_err.append(abs(first["e"] - exp) / (span or 1.0))
                if model.segs and first["pred"] is not None:
                    seg = model.segment_at(first["pred"])
                    span = abs(seg.e_to - seg.e_from) if seg else 1.0
                    first_err_pred.append(abs(first["e"] - model.value(first["pred"])) / (span or 1.0))
            per_key.append(entry)
        r["latency_ms"] = {"n": len(lat), "missing": missing, "p50": pct(lat, 50), "p95": pct(lat, 95),
                           "max": max(lat) if lat else None, "min": min(lat) if lat else None}
        r["latency_pred_ms"] = {"n": len(lat_pred), "p50": pct(lat_pred, 50), "p95": pct(lat_pred, 95),
                                "max": max(lat_pred) if lat_pred else None}
        r["first_frame_e_error"] = {"n": len(first_err), "max": max(first_err) if first_err else None,
                                    "within_10pct": sum(1 for x in first_err if x <= 0.10)}
        r["first_frame_e_error_at_predicted"] = {"n": len(first_err_pred), "max": max(first_err_pred) if first_err_pred else None,
                                                 "within_10pct": sum(1 for x in first_err_pred if x <= 0.10)}
        if args.per_key:
            r["per_key"] = per_key

        de_err, de_n, de_ok = [], 0, 0
        for a, b in iv:
            if a["e"] is None or b["e"] is None:
                continue
            sa, sb = model.segment_at(a["ts"]), model.segment_at(b["ts"])
            if sa is None or sa is not sb or not (sa.start <= a["ts"] and b["ts"] <= sa.end + period):
                continue
            if a["begin"] is not None and a["begin"] < max(sa.start + quantum(sa.start), sa.seen):
                continue  # rendered before the segment existed (the key came during its render)
            if b["begin"] is not None and b["begin"] < sa.seen:
                continue
            d_act = b["e"] - a["e"]
            d_exp = sa.value(b["ts"]) - sa.value(a["ts"])
            err = abs(d_act - d_exp)
            de_n += 1
            ok = err <= max(args.delta_tol * abs(d_exp), args.delta_floor)
            de_ok += ok
            if abs(d_exp) > args.delta_floor:  # relative errors of near-zero changes say nothing
                de_err.append(err / abs(d_exp))
        r["delta_e"] = {"pairs": de_n, "within_tolerance": de_ok, "worst_relative": max(de_err) if de_err else None}

        # The same at the renders' predicted presentation times: e is computed there, so this
        # checks the timeline (anchors, durations, reversals) independently of how presentation
        # is reported (in the nested headless harness "presented" is the commit, about a refresh
        # before the predicted vblank).
        dp_n, dp_ok, dp_err = 0, 0, []
        for a, b in iv:
            if a["e"] is None or b["e"] is None or a["pred"] is None or b["pred"] is None:
                continue
            sa, sb = model.segment_at(a["pred"]), model.segment_at(b["pred"])
            if sa is None or sa is not sb or not (sa.start <= a["pred"] and b["pred"] <= sa.end + period):
                continue
            if a["begin"] is not None and a["begin"] < max(sa.start + quantum(sa.start), sa.seen):
                continue
            if b["begin"] is not None and b["begin"] < sa.seen:
                continue
            d_act = b["e"] - a["e"]
            d_exp = sa.value(b["pred"]) - sa.value(a["pred"])
            err = abs(d_act - d_exp)
            dp_n += 1
            dp_ok += err <= max(args.delta_tol * abs(d_exp), args.delta_floor)
            if abs(d_exp) > args.delta_floor:
                dp_err.append(err / abs(d_exp))
        r["delta_e_at_predicted"] = {"pairs": dp_n, "within_tolerance": dp_ok,
                                     "worst_relative": max(dp_err) if dp_err else None}

        pe = [abs(f["pred"] - f["ts"]) / 1e6 for f in frames if f["pred"] is not None]
        r["prediction_error_ms"] = {"n": len(pe), "p50": pct(pe, 50), "p95": pct(pe, 95), "max": max(pe) if pe else None}
        rt = [(f["post"] - f["begin"]) / 1e6 for f in frames if f.get("post") and f.get("begin")]
        r["render_begin_to_post_ms"] = {"n": len(rt), "p50": pct(rt, 50), "p99": pct(rt, 99)}
        report["outputs"][name] = r
    return report


def print_report(rep, skipped, unknown, file=sys.stdout):
    p = lambda *a: print(*a, file=file)
    p(f"keys: {rep['keys']} pressed, {rep['open_keys']} opened the overview; segments: {len(rep['segments'])}")
    if unknown:
        known = [(k, v) for k, v in unknown.most_common() if norm(k) in OTHER_EVENTS]
        other = [(k, v) for k, v in unknown.most_common() if norm(k) not in OTHER_EVENTS]
        if known:
            p("not analysed: " + ", ".join(f"{k} x{v}" for k, v in known))
        if other:
            p("unknown events: " + ", ".join(f"{k} x{v}" for k, v in other[:8]) +
              (f" (+{len(other) - 8} more)" if len(other) > 8 else ""))
    if skipped:
        p(f"malformed lines skipped: {skipped}")
    for name, r in rep["outputs"].items():
        p(f"\n[{name}] {r['frames']} presented frames, refresh {r['hz']} Hz")
        fmt = lambda h: ", ".join(f"{k}x: {v}" for k, v in h.items()) or "-"
        p(f"  intervals in refresh periods: {fmt(r['intervals'])}   (max {fmt_ms(r['max_interval_ms'])} ms)")
        p(f"  ... inside animations:        {fmt(r['intervals_in_animation'])}   "
          f"(> 1.5 periods: {r['over_1_5_periods_in_animation']})")
        for g in r.get("over_1_5_in_animation_gaps", [])[:8]:
            p(f"      {g['ms']:.1f} ms at {g['from_ns']}: {g['cause']} ({g['detail']})")
        lat = r["latency_ms"]
        p(f"  key -> first frame with e <= threshold: n {lat['n']}, missing {lat['missing']}, "
          f"p50 {fmt_ms(lat['p50'])} ms, p95 {fmt_ms(lat['p95'])} ms, max {fmt_ms(lat['max'])} ms")
        lp = r.get("latency_pred_ms")
        if lp and lp["n"]:
            p(f"  ... to its predicted presentation: p50 {fmt_ms(lp['p50'])} ms, p95 {fmt_ms(lp['p95'])} ms, "
              f"max {fmt_ms(lp['max'])} ms")
        fe = r["first_frame_e_error"]
        if fe["n"]:
            p(f"  first frame after the key: e within 10% of the curve in {fe['within_10pct']}/{fe['n']} "
              f"(worst {fe['max'] * 100:.1f}% of the segment)")
        fp = r.get("first_frame_e_error_at_predicted")
        if fp and fp["n"]:
            p(f"  ... at its predicted time: e within 10% of the curve in {fp['within_10pct']}/{fp['n']} "
              f"(worst {fp['max'] * 100:.1f}% of the segment)")
        de = r["delta_e"]
        if de["pairs"]:
            worst = "-" if de["worst_relative"] is None else f"{de['worst_relative'] * 100:.1f}%"
            p(f"  delta-e vs curve: {de['within_tolerance']}/{de['pairs']} pairs within tolerance, worst relative {worst}")
        dp = r.get("delta_e_at_predicted")
        if dp and dp["pairs"]:
            worst = "-" if dp["worst_relative"] is None else f"{dp['worst_relative'] * 100:.1f}%"
            p(f"  delta-e vs curve at the predicted times: {dp['within_tolerance']}/{dp['pairs']} pairs within tolerance, "
              f"worst relative {worst}")
        pe = r["prediction_error_ms"]
        if pe["n"]:
            p(f"  prediction error: p50 {fmt_ms(pe['p50'])} ms, p95 {fmt_ms(pe['p95'])} ms, max {fmt_ms(pe['max'])} ms")
        rt = r["render_begin_to_post_ms"]
        if rt["n"]:
            p(f"  render begin -> post: p50 {fmt_ms(rt['p50'])} ms, p99 {fmt_ms(rt['p99'])} ms")
        if "per_key" in r:
            for k in r["per_key"]:
                p(f"    key at {k['key_ns']}: latency {fmt_ms(k.get('latency_ms'))} ms, first frame "
                  f"{fmt_ms(k.get('first_frame_ms'))} ms e={k.get('first_e')} expected="
                  f"{'-' if k.get('first_e_expected') is None else f'{k['first_e_expected']:.3f}'}")


def check_limits(rep, args):
    bad = []
    for name, r in rep["outputs"].items():
        lat = r["latency_ms"]
        if args.max_p95_ms is not None and lat["p95"] is not None and lat["p95"] > args.max_p95_ms:
            bad.append(f"{name}: latency p95 {lat['p95']:.2f} ms > {args.max_p95_ms}")
        if args.max_ms is not None and lat["max"] is not None and lat["max"] > args.max_ms:
            bad.append(f"{name}: latency max {lat['max']:.2f} ms > {args.max_ms}")
        if (args.max_p95_ms is not None or args.max_ms is not None) and lat["missing"]:
            bad.append(f"{name}: {lat['missing']} opening key(s) without a frame at e <= threshold")
        if args.max_interval is not None and r["over_1_5_periods_in_animation"] > args.max_interval:
            bad.append(f"{name}: {r['over_1_5_periods_in_animation']} animation intervals over 1.5 refreshes")
    return bad

# ---------------------------------------------------------------- self-test


def synth_log(seed=7, variant="A"):
    """A synthetic timing log with known answers: 3 outputs with different
    vblank phases; NESTED-3 is 'busy' (a pending flip takes the first vblank
    after each key, so that frame is one refresh late). Opens are anchored at
    the key's time with easeOutQuint over 300 ms; the last press pair is a
    double press 50 ms apart (a reversal). Returns (lines, presses, expected)
    where expected[mon] lists, per opening key, the latency in ms of the first
    presented frame with e <= 0.95."""
    rnd = random.Random(seed)
    period = 1e9 / DEFAULT_HZ
    t0 = 29_000_000_000_000
    phases = {"NESTED-1": 0.0, "NESTED-2": 0.37 * period, "NESTED-3": 0.81 * period}
    model = Model()
    presses = []
    t = t0 + 200e6
    for _ in range(12):
        k = int(t + rnd.uniform(0, period))
        presses += [(k, "open"), (k + 700_000_000, "close")]
        t += 1500e6
    dk = int(t + 300e6) + 123_457  # not on a whole millisecond
    presses += [(dk, "open"), (dk + 50_000_000, "close")]
    end = dk + 1200e6
    body = []
    for k, kind in presses:
        e0 = model.value(k)
        if kind == "open":
            model.add(Segment(k, e0, 0.0, 300e6 if e0 >= 0.999 else 300e6 * e0))
        else:
            model.add(Segment(k, e0, 1.0, max(220e6 * (1 - e0), period)))
        seg = model.segs[-1]
        body.append(f"{k + 150_000} key_stamped time_ms={k // 1_000_000} key_ns={k} sym=Up state=pressed")
        body.append(f"{k + 160_000} key_stamped time_ms={k // 1_000_000} sym=Up state=released")
        if variant == "A":    # toggles with anchor and direction; segments inferred
            body.append(f"{k + 400_000} toggle anchor={k} dir={kind}")
        elif variant == "B":  # explicit segment lines
            body.append(f"{k + 400_000} toggle")
            body.append(f"{k + 410_000} segment from={seg.e_from:.6f} to={seg.e_to:g} start={k} "
                        f"dur_ms={seg.dur / 1e6:.6f} curve=easeOutQuint")
        else:                 # bare toggles: anchor from the key stamp, direction by alternation
            body.append(f"{k + 400_000} Toggle")
    expected = {}
    for mon, ph in phases.items():
        frames = []
        skip = set()
        if mon == "NESTED-3":
            skip = {math.ceil((k - (t0 + ph)) / period) for k, _ in presses}
        idx, n = 0, 0
        while t0 + ph + idx * period < end:
            v = t0 + ph + idx * period
            if idx not in skip:
                begin = v - rnd.uniform(3e6, 6e6)
                pred = v + rnd.uniform(-0.5e6, 0.5e6)
                before_key = any(begin < k <= v for k, _ in presses)
                e = model.value(begin) if before_key else model.value(pred)  # a render cannot see a later key
                frames.append((v, round(e, 5)))
                body.append(f"{int(begin)} render_begin mon={mon} serial={n} now={int(begin)} t={int(pred)} e={e:.5f}")
                body.append(f"{int(begin + 1.2e6)} render_post mon={mon} serial={n}")
                body.append(f"{int(v + 0.3e6)} presented mon={mon} serial={n} t={int(v)}")
                n += 1
            idx += 1
        expected[mon] = []
        for k, kind in presses:
            if kind != "open":
                continue
            hit = next(v for v, e in frames if v >= k and e <= 0.95)
            expected[mon].append((hit - k) / 1e6)
    rnd.shuffle(body)  # the parser orders events by their timestamps
    lines = ["# junk header line", "garbage", "29000000000000 unknown_event a=b",
             "29000000000001 post_windows mon=NESTED-1", "29000000000002 wake pumps=1"] + body
    return lines, presses, expected


def selftest():
    rc = 0
    for variant, what in (("A", "toggles with anchor= and dir=, segments inferred"),
                          ("B", "explicit segment lines"),
                          ("C", "bare toggles: anchor from the key, direction by alternation")):
        print(f"==== variant {variant}: {what}")
        rc |= selftest_variant(variant, verbose=variant == "A")
    rc |= selftest_gaps()
    print("\nselftest ok" if rc == 0 else "\nSELFTEST FAILED")
    return rc


def selftest_gaps():
    """classify_gap on hand-made renders, one per cause (output "2" misses a refresh)."""
    print("==== long intervals: causes")
    period, ms, rc = 1e9 / DEFAULT_HZ, 1e6, 0
    def r(b, d, mon, cpu=50.0):
        return (int(b), int(b + d), mon, cpu)
    cases = {
        "skipped": [r(1 * ms, 1 * ms, "1"), r(3 * ms, 1 * ms, "3"), r(period + 1 * ms, 1 * ms, "1")],
        "slow-render": [r(1 * ms, 15 * ms, "1"), r(17 * ms, 1 * ms, "3")],
        "busy": [r(0.5 * ms, 9 * ms, "1"), r(10 * ms, 9 * ms, "3"), r(20 * ms, 9 * ms, "1")],
        "plugin-draw": [r(1 * ms, 4 * ms, "1", cpu=2500.0)],
        "stall": [],
    }
    for want, renders in cases.items():
        got, detail = classify_gap("2", {"ts": 0}, {"ts": int(2 * period)}, sorted(renders), period)
        ok = got == want
        rc |= 0 if ok else 1
        print(f"  {'ok ' if ok else 'BAD'} {want}: {got} ({detail})")
    return rc


def selftest_variant(variant, verbose):
    import os
    import tempfile
    lines, presses, expected = synth_log(variant=variant)
    fd, path = tempfile.mkstemp(prefix="presented-selftest-", suffix=".log")
    try:
        with os.fdopen(fd, "w") as f:
            f.write("\n".join(lines) + "\n")
        ns = argparse.Namespace(hz=None, threshold=0.95, window_ms=1000.0, delta_tol=0.10, delta_floor=0.002,
                                per_key=True, max_p95_ms=None, max_ms=None, max_interval=None, open_ms=300.0,
                                close_ms=220.0)
        events, skipped, unknown = parse([path])
        mons, keys, opens, model, logged = build(events, ns)
        rep = analyse(mons, keys, opens, model, ns)
    finally:
        os.unlink(path)
    n_open = sum(1 for _, kind in presses if kind == "open")
    fails = []
    if rep["keys"] != len(presses):
        fails.append(f"key presses {rep['keys']} != {len(presses)}")
    if rep["open_keys"] != n_open:
        fails.append(f"opening keys {rep['open_keys']} != {n_open}")
    for mon, exp in expected.items():
        r = rep["outputs"][mon]
        got = [k["latency_ms"] for k in r["per_key"]]
        if len(got) != len(exp) or any(g is None or abs(g - e) > 1e-3 for g, e in zip(got, exp)):
            fails.append(f"{mon}: latencies {got} != expected {exp}")
        de = r["delta_e"]
        if de["pairs"] < 100 or de["within_tolerance"] < 0.95 * de["pairs"]:
            fails.append(f"{mon}: delta-e {de}")
        fe = r["first_frame_e_error"]
        if fe["n"] != n_open:
            fails.append(f"{mon}: first-frame e checks {fe}")
        pe = r["prediction_error_ms"]
        if pe["max"] is None or pe["max"] > 0.51:
            fails.append(f"{mon}: prediction error {pe}")
        if mon != "NESTED-3" and set(r["intervals"]) != {1}:
            fails.append(f"{mon}: intervals {r['intervals']}")
        if mon == "NESTED-3" and r["intervals"].get(2) != len(presses):
            fails.append(f"{mon}: the busy output should show one 2x interval per key: {r['intervals']}")
        if r["render_begin_to_post_ms"]["n"] != r["frames"]:
            fails.append(f"{mon}: render begin->post pairs {r['render_begin_to_post_ms']}")
        if de["worst_relative"] is None or de["worst_relative"] > 0.10:
            fails.append(f"{mon}: worst relative delta-e {de['worst_relative']}")
    want_source = "log" if variant == "B" else "inferred"
    if any(s.source != want_source for s in model.segs) or len(model.segs) != len(presses):
        fails.append(f"segments: {len(model.segs)} (want {len(presses)} from {want_source})")
    if unknown.get("unknown_event") != 1 or skipped != 2:
        fails.append(f"tolerance: unknown={dict(unknown)} skipped={skipped}")
    if verbose:
        print_report(rep, skipped, unknown)
        print("\nexpected latencies (ms): " + "; ".join(
            f"{m}: " + " ".join(f"{x:.2f}" for x in v) for m, v in expected.items()))
    for mon, r in rep["outputs"].items():
        lat, de = r["latency_ms"], r["delta_e"]
        print(f"  {mon}: latency p50 {lat['p50']:.2f} p95 {lat['p95']:.2f} max {lat['max']:.2f} ms "
              f"(matches expected: {not any(mon in f and 'latencies' in f for f in fails)}); "
              f"delta-e {de['within_tolerance']}/{de['pairs']}")
    if fails:
        print("  FAILED:\n    " + "\n    ".join(fails))
        return 1
    print(f"  variant {variant} ok")
    return 0

# ---------------------------------------------------------------- main


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("logs", nargs="*", help="timing log(s), '-' for stdin")
    ap.add_argument("--hz", type=float, help="refresh rate (default: from the log, else measured, else 59.951)")
    ap.add_argument("--threshold", type=float, default=0.95, help="e of the 'first frame' (default 0.95)")
    ap.add_argument("--window-ms", type=float, default=1000.0, help="max key -> frame time considered (default 1000)")
    ap.add_argument("--delta-tol", type=float, default=0.10, help="relative delta-e tolerance (default 0.10)")
    ap.add_argument("--delta-floor", type=float, default=0.002, help="absolute delta-e tolerance floor (default 0.002)")
    ap.add_argument("--open-ms", type=float, default=300.0, help="the plugin's open_ms (default 300)")
    ap.add_argument("--close-ms", type=float, default=220.0, help="the plugin's close_ms (default 220)")
    ap.add_argument("--per-key", action="store_true", help="list every opening key")
    ap.add_argument("--json", action="store_true", help="print the report as JSON")
    ap.add_argument("--max-p95-ms", type=float, help="exit 1 if any output's latency p95 exceeds this")
    ap.add_argument("--max-ms", type=float, help="exit 1 if any output's latency max exceeds this")
    ap.add_argument("--max-interval", type=int, metavar="N",
                    help="exit 1 if more than N intervals inside animations exceed 1.5 refreshes (0: none allowed)")
    ap.add_argument("--selftest", action="store_true", help="run on a synthetic log with known answers")
    args = ap.parse_args()
    if args.selftest:
        return selftest()
    if not args.logs:
        ap.error("no log given")
    events, skipped, unknown = parse(args.logs)
    mons, keys, opens, model, logged = build(events, args)
    rep = analyse(mons, keys, opens, model, args)
    rep["segments_source"] = "log" if logged else ("inferred" if model.segs else "none")
    if args.json:
        json.dump(rep, sys.stdout, indent=1, default=str)
        print()
    else:
        print_report(rep, skipped, unknown)
    bad = check_limits(rep, args)
    for b in bad:
        print("FAIL " + b, file=sys.stderr)
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
