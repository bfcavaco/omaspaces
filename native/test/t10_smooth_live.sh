#!/usr/bin/env bash
# T10 smoothness in the live-like scene (Round A; smooth.md and activezoom.md, review sections).
# The user's trial ran 3 outputs at 2560x1440 with blur 12 x 4 and the Omasense cards (a bottom
# layer with a blur rule) redrawing all the time. T2 runs on the m1 scene (blur 8 x 2, one
# unblurred card) and missed what that costs: one live blur of the whole output per blurred
# bottom-layer copy, one copy per tile, about 30 frames per second per output while the overview
# was open. Here: scene live-light (blur 12 x 4, 3 outputs) whose Omasense stand-ins redraw on
# every frame (layerclient --moving, namespace bfcavaco-omasense, blurred by the scene's rule).
# Clients run, except in the last case. The pointer rests on NESTED-3's top edge (no tile; with
# follow_mouse 1 a pointer on another output would move the focus there).
#
# Cases, in order (focus on NESTED-3, active 35 of 32-36):
#   open          Alt+Up and 0.6 s of OPEN
#   nav           single arrows 350 ms apart: Left x3, Right x2, Left x2, Right (8 selections)
#   repeat        Left held 1.5 s (the plugin's key repeat, 40/s after 250 ms; it crosses into
#                 NESTED-2 and NESTED-1), then Escape
#   switch        open, Left (34), 0.6 s, Return: a close with a switch; focus back to 35
#   fast-commit   open, Left (34), 60 ms, Return: the commit comes before the selection settles
#   open-arrow    Alt+Up, then Left (34, the origin's neighbour in its row) 150, 200 and 250 ms
#                 later, while the origin still settles into its slot (review C3); Escape after each
#   switch-open   clients frozen, framecap on NESTED-3: open, then a switch to 34 while open with
#                 the selection still on the origin 35 (Super+number; review C2)
#   switch-close  clients frozen, framecap on NESTED-3: open, Left (34), 0.6 s, Return; a strip
#                 of the frames around the commit for the eye (the target's cards frost in)
# CPU: every thread of the nested Hyprland from /proc/<pid>/task/*/stat at the start and end of
# nav + repeat, per presented output frame of those cases (all outputs counted).
#
# Checks (PASS/FAIL unless said):
#   intervals-<case>  presented intervals over 1.5 refreshes, all outputs, during open, nav,
#                     repeat, the two closes: at most 2 %
#   The checks of timing (intervals, first-frame, settle, close-first-e, gdrv-cpu, main-cpu,
#   open-tail, origin-overlap) turn RELATIVE instead of FAIL when the host was contended during
#   the case: another nested Hyprland ran, or the load average was over half the cores, sampled
#   every 0.25 s through each case (host.tsv) and at its end. Load the detector cannot see (the
#   GPU of the live session, other work of other agents) still slows every state alike, so T10
#   is a gate only on an idle host: accept.sh runs it up to three times and takes the best run.
#   intervals-closing presented intervals over 1.5 refreshes while CLOSING (the presented lines'
#                     state), over every close with a switch: at most 2 % (the user's complaint 4)
#   gdrv-cpu          Mesa's driver thread (Hyprland:gdrv*) CPU per presented output frame during
#                     nav + repeat <= 1 ms (57f6883e9865: about 4.7 ms; the sign of live blurs
#                     multiplied across tiles); per second as well, since fewer frames under
#                     contention raise the per-frame figure
#   main-cpu          the compositor's main thread CPU per presented output frame <= 6 ms
#   key-wait          plugin receipt minus key stamp (the key lines' age_ms), p50 and max:
#                     RELATIVE (design: under one refresh; Round A6 acts only if it is not)
#   first-frame       per selection that zooms: the selected tile's zoom in the first frame drawn
#                     after the select, as progress (z - 1) / 0.09; median <= 0.6 (a visible
#                     OutBack rise, not a pop: 57f6883e9865 showed 0.96-1.07). For builds before
#                     Round A (no zs=) first-frame and settle come from a model (OutBack from the
#                     key's stamp), not from a measurement
#   settle            frames from the first until the zoom stays within 0.0006 of 1.09: median >= 6
#   z-continuity      per tile, consecutive frames of its monitor: |dz| / max(1, dt / refresh)
#                     <= 0.056 (the OutBack's steepest step is 0.0508 a refresh; a snap is 0.09;
#                     a step after a select spans from that key's time, which the predicted time
#                     of the frame before may already pass; so with a long key wait a snap passes
#                     too: judge visual continuity by first-frame together with key-wait);
#                     not across frames where the tile is the big one (its size then follows e).
#                     Needs the per-tile zoom of the draw lines (zs=, Round A builds)
#   z-order           at OPEN the zoomed tile is drawn after the active one (QML z; order=)
#   close-first-e     the first CLOSING frame of each close on NESTED-3 is drawn within 1.5
#                     refreshes of the commit key's stamp (57f6883e9865 waits 35-50 ms for the
#                     key; its e is about 0.75). Its e is reported: it is the curve at the frame's
#                     predicted presentation, up to a refresh plus the render margin after the
#                     key (0.17-0.50 here, bimodal with the key's phase), as T1 requires;
#                     reported only for "fast-commit", whose first frame waits for the switch
#   blur-weight       every frame with a big tile draws its layers' live blur at weight e (no step
#                     where a small tile becomes the big one or the origin a plain tile)
#   close-full        the commit's target shows its full-size wallpaper once it is half the
#                     output wide (big_full= of the draw lines; Round A5 defers that upload until
#                     the selection settles). Judged for "switch"; for "fast-commit" RELATIVE with
#                     the frames drawn with the quarter-size one first (its decode, about 85 ms of
#                     CPU, is not done 60 ms after the select in any build)
#   origin-overlap    open-arrow: how far the origin, still larger than its slot and drawn on top,
#                     covers the neighbour that zooms in: in the arrow's own first frame at most
#                     30 px (design §8.5: up to about 25 px, where e is still a few %), in the
#                     frames after it at most 1 frame and 12 px (in scene m1, 57f6883e9865 covered
#                     it by 33.9, 18.6, 8.7 px with Right + 150 ms)
#   open-tail         open-arrow: OPEN within 80 ms plus one refresh of the arrow's select
#                     (Round A3; 57f6883e9865 ends the open 300 ms after the key in any case)
#                     Both judged only when the arrow's select came 30 ms before to 20 ms after its
#                     nominal delay from the open key; a late key (57f6883e9865 waits 35-50 ms for
#                     it) leaves too little of the open to tell, and the case is RELATIVE
#   commit-upload     mid-commit (Left, Return 120 ms later): when the target's full-size upload
#                     ran relative to the commit, and its cost (reported; Round A5 defers it until
#                     the selection has stood 100 ms)
#   origin-still      switch-open: in every captured frame after the switch, a band 2-12 px
#                     outside the old origin's slot is the same as in the last frame (at most 24
#                     pixels differ by more than 8 levels): the old origin neither pops nor zooms
# Then acc_health. Evidence: phases.tsv, cpu.tsv, open.dump, timing.log, summary.txt,
# switch-open/ (frames.tsv, crops of the captured frames).
#   usage: t10_smooth_live.sh PLUGIN.so [--quick|--full]
set -uo pipefail
source "$(dirname "$(readlink -f "$0")")/lib/acc.sh"
acc_init T10 "$@"
REPS=1; [[ $MODE == full ]] && REPS=3

acc_scene live-light
# The Omasense stand-ins redraw on every frame, as the shell's cards do.
for m in 1 2 3; do
  client_stop "sense$m"
  client "sensemv$m" "$T/layerclient" --layer bottom --namespace bfcavaco-omasense --output "NESTED-$m" --box 0,16,2560,1408 \
    --rects 24,60,420,260:24,344,420,180:2116,60,420,200 --input-rects 24,60,420,260:24,344,420,180:2116,60,420,200 \
    --color 1a1b26b0 --moving --log "$EV/layer-sense$m.log"
done
sleep 1.0
move 6400 8 > /dev/null 2>&1
acc_load
HPID=$(cat "$STATE/hypr.pid" 2>/dev/null)
[[ -n $HPID && -d /proc/$HPID/task ]] || acc_error "no pid of the nested Hyprland"
MON3=$(acc_monid NESTED-3)
printf 'case\tt0\tt1\tothers\tload\n' > "$EV/phases.tsv"
: > "$EV/cpu.tsv"
: > "$EV/host.tsv"

others() { pgrep -fa 'omaspaces-harness/' 2>/dev/null | grep -v -- "omaspaces-harness/$INST/" | grep -c 'Hyprland' || true; }
mark() { printf '%s\t%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$(others)" "$(cut -d' ' -f1 /proc/loadavg)" >> "$EV/phases.tsv"; }
cpu_snap() {  # TAG: every thread of the nested Hyprland, utime + stime in clock ticks
  python3 -I - "$HPID" "$1" >> "$EV/cpu.tsv" <<'PY'
import os, sys, time
pid, tag = sys.argv[1], sys.argv[2]
t = time.clock_gettime_ns(time.CLOCK_MONOTONIC)
for tid in os.listdir(f"/proc/{pid}/task"):
    try:
        s = open(f"/proc/{pid}/task/{tid}/stat").read()
    except OSError:
        continue
    comm = s[s.index("(") + 1:s.rindex(")")].replace(" ", "_").replace("\t", "_")
    f = s[s.rindex(")") + 2:].split()
    print(f"{tag}\t{t}\t{tid}\t{comm}\t{int(f[11]) + int(f[12])}")
PY
}
open_ov() { kb alt+up > /dev/null 2>&1; [[ $(acc_waitstate OPEN 3) == OPEN ]] || acc_error "the overview did not open"; }
close_esc() { kb Escape > /dev/null 2>&1; acc_waitstate CLOSED 3 > /dev/null; sleep 0.5; }
focus35() { hc dispatch 'hl.dsp.focus({ workspace = 35 })' > /dev/null; sleep 0.5; }
# Contention through each case, not only at its end: every 0.25 s until the cases end (or this
# script does).
( while kill -0 $$ 2> /dev/null; do
    printf '%s\t%s\t%s\n' "$(acc_now)" "$(others)" "$(cut -d' ' -f1 /proc/loadavg)"
    sleep 0.25
  done >> "$EV/host.tsv" ) &
SAMPLER=$!

sleep 1.0
for r in $(seq "$REPS"); do
  # open, nav, repeat
  t0=$(acc_now); open_ov; sleep 0.6; t1=$(acc_now); mark open "$t0" "$t1"
  (( r == 1 )) && acc_dump > "$EV/open.dump" 2>&1
  cpu_snap "nav$r-0"
  t0=$(acc_now)
  kb Left 350 Left 350 Left 350 Right 350 Right 350 Left 350 Left 350 Right > /dev/null 2>&1
  sleep 0.45; t1=$(acc_now); mark nav "$t0" "$t1"
  t0=$(acc_now)
  kb press:Left 1500 release:Left > /dev/null 2>&1
  sleep 0.45; t1=$(acc_now); mark repeat "$t0" "$t1"
  cpu_snap "nav$r-1"
  close_esc
  [[ $(acc_active_ws NESTED-3) == 35 ]] || focus35
  # a close with a switch, settled and fast
  open_ov; sleep 0.5
  t0=$(acc_now); kb Left 600 Return > /dev/null 2>&1; acc_waitstate CLOSED 3 > /dev/null; sleep 0.3; t1=$(acc_now); mark switch "$t0" "$t1"
  [[ $(acc_active_ws NESTED-3) == 34 ]] || acc_log "switch: NESTED-3 shows $(acc_active_ws NESTED-3), not 34"
  sleep 0.4; focus35
  open_ov; sleep 0.5
  t0=$(acc_now); kb Left 60 Return > /dev/null 2>&1; acc_waitstate CLOSED 3 > /dev/null; sleep 0.3; t1=$(acc_now); mark fast-commit "$t0" "$t1"
  sleep 0.4; focus35
  # a commit before the selection has stood kFullSettleMs (100) plus the decode
  open_ov; sleep 0.5
  t0=$(acc_now); kb Left 120 Return > /dev/null 2>&1; acc_waitstate CLOSED 3 > /dev/null; sleep 0.3; t1=$(acc_now); mark mid-commit "$t0" "$t1"
  sleep 0.4; focus35
  # an arrow while the overview still opens
  for d in 150 200 250; do
    t0=$(acc_now); kb alt+up "$d" Left > /dev/null 2>&1; acc_waitstate OPEN 3 > /dev/null; sleep 0.4; t1=$(acc_now)
    mark "open-arrow-$d" "$t0" "$t1"
    close_esc
  done
done

# The switch while open, frames captured (clients frozen: still pictures).
ACC_FREEZE_EXCEPT="" acc_freeze
SW="$EV/switch-open"; mkdir -p "$SW/fc"
client cap "$T/framecap" --output NESTED-3 --dir "$SW/fc" --ring 30 --seconds 6 --log "$SW/cap.log"
sleep 0.5
open_ov; sleep 0.6
t0=$(acc_now)
hc dispatch 'hl.dsp.focus({ workspace = 34 })' > /dev/null
sleep 0.6; t1=$(acc_now); mark switch-open "$t0" "$t1"
kill -USR1 "$(client_pid cap)" 2> /dev/null
for _ in $(seq 100); do [[ -s $SW/fc/frames.tsv ]] && ! pgrep -f -- "--dir $SW/fc" > /dev/null && break; sleep 0.1; done
client_stop cap
acc_dump > "$SW/after.dump" 2>&1
close_esc
# A close with a switch, frames captured (clients frozen): the target's cards, drawn unfrosted
# while it is a small tile, frost in with e as it grows (render.cpp, tp.blurW).
SC="$EV/switch-close"; mkdir -p "$SC/fc"
[[ $(acc_active_ws NESTED-3) == 35 ]] || focus35
client capc "$T/framecap" --output NESTED-3 --dir "$SC/fc" --ring 60 --seconds 8 --log "$SC/cap.log"
sleep 0.5
open_ov; sleep 0.5
t0=$(acc_now); kb Left 600 Return > /dev/null 2>&1; acc_waitstate CLOSED 3 > /dev/null; sleep 0.2; t1=$(acc_now); mark switch-close "$t0" "$t1"
kill -USR1 "$(client_pid capc)" 2> /dev/null
for _ in $(seq 100); do [[ -s $SC/fc/frames.tsv ]] && ! pgrep -f -- "--dir $SC/fc" > /dev/null && break; sleep 0.1; done
client_stop capc
acc_thaw
focus35
sleep 0.4
kill "$SAMPLER" 2> /dev/null; wait "$SAMPLER" 2> /dev/null
cp "$TL" "$EV/timing.log"

python3 -I - "$EV" "$MON3" "$REFRESH_MS" > "$EV/summary.txt" <<'PY'
import os, re, sys, statistics as st
ev, mon3, refresh = sys.argv[1], sys.argv[2], float(sys.argv[3])
REF = refresh * 1e6
SEL = 1.09
def kv(rest):
    return dict(x.split("=", 1) for x in rest.split() if "=" in x)

phases = []
NCPU = os.cpu_count() or 1
for l in open(f"{ev}/phases.tsv"):
    p = l.rstrip("\n").split("\t")
    if p[0] != "case":
        # the 4th field: contention (another nested Hyprland, or a load over half the cores)
        phases.append((p[0], int(p[1]), int(p[2]), int((p[3] or "0") != "0" or float(p[4] or 0) > NCPU / 2)))
host = []
for l in open(f"{ev}/host.tsv"):
    p = l.split()
    if len(p) == 3 and p[0].isdigit():
        host.append((int(p[0]), int(p[1] or 0), float(p[2] or 0)))
def busy(a, b):
    return int(any(a <= t <= b and (o > 0 or ld > NCPU / 2) for t, o, ld in host))
phases = [(n, a, b, max(o, busy(a, b))) for n, a, b, o in phases]
cont = {n: o for n, a, b, o in phases}
print(f"host 3 load average and other nested Hyprlands per case: " + ", ".join(
    f"{l.split(chr(9))[0]} {l.split(chr(9))[4].strip()}/{l.split(chr(9))[3]}" for l in open(f"{ev}/phases.tsv") if not l.startswith("case")))

# timing log
pres, draws, sels, keys, states, toggles, assets, commits = {}, [], [], [], [], [], [], []
pstate = {}
lastbegin = {}
for line in open(f"{ev}/timing.log", errors="replace"):
    p = line.rstrip("\n").split(" ", 2)
    if len(p) < 2 or not p[0].isdigit():
        continue
    ts, ev_, d = int(p[0]), p[1], kv(p[2] if len(p) > 2 else "")
    if ev_ == "presented":
        pres.setdefault(d["mon"], []).append(int(d["t"]))
        pstate.setdefault(d["mon"], []).append((int(d["t"]), d.get("state", "")))
    elif ev_ == "begin":
        lastbegin[d.get("mon")] = d.get("t")
    elif ev_ == "draw":
        if "t" not in d and lastbegin.get(d.get("mon")):  # builds before Round A: the frame's time is on its begin line
            d["t"] = lastbegin[d["mon"]]
        draws.append((ts, d))
    elif ev_ == "select":
        sels.append((ts, d))
    elif ev_ == "key":
        keys.append((ts, d))
    elif ev_ == "state":
        states.append((ts, d))
    elif ev_ == "toggle":
        toggles.append((ts, d))
    elif ev_ == "assets":
        assets.append((ts, d))
    elif ev_ == "commit":
        commits.append((ts, d))
has_zs = any("zs" in d for _, d in draws)

def win(name):
    return [(a, b, o) for n, a, b, o in phases if n == name or n.startswith(name + "-")]

def outback(x, s=1.4):
    u = x - 1
    return u * u * ((s + 1) * u + s) + 1

def out(name, status, detail):
    print(f"{name} {status} {detail}")

# geometry at OPEN (dump): per monitor id its size and tile boxes by workspace
geo, cur = {}, None
for l in open(f"{ev}/open.dump", errors="replace"):
    m = re.match(r"monitor id=(\d+) name=(\S+) pos=\S+ size=(\d+)x(\d+) .*active=(-?\d+)", l)
    if m:
        cur = m.group(1)
        geo[cur] = {"W": float(m.group(3)), "H": float(m.group(4)), "tiles": {}, "active": int(m.group(5))}
        continue
    m = re.match(r"\s+tile index=(\d+) ws=(-?\d+) .*mosaic=([-\d.]+),([-\d.]+),([-\d.]+),([-\d.]+)", l)
    if m and cur:
        geo[cur]["tiles"][int(m.group(2))] = tuple(float(m.group(i)) for i in range(3, 7))

# 1. intervals
for case in ("open", "nav", "repeat", "switch", "fast-commit", "mid-commit"):
    late = tot = 0
    worst = 0.0
    oth = 0
    for a, b, o in win(case):
        oth = max(oth, o)
        for mon, ts in pres.items():
            t = [x for x in ts if a <= x <= b]
            iv = [y - x for x, y in zip(t, t[1:])]
            late += sum(1 for x in iv if x > 1.5 * REF)
            tot += len(iv)
            worst = max([worst] + [x / 1e6 for x in iv])
    if tot == 0:
        out(f"intervals-{case}", 1, "no presented frames in the case")
        continue
    ok = late <= 0.02 * tot
    status = 0 if ok else (2 if oth > 0 else 1)
    out(f"intervals-{case}", status, f"{late}/{tot} presented intervals over 1.5 refreshes (all outputs), worst {worst:.1f} ms"
        + ("; host contended" if oth else "") + " (limit 2 %)")

# 1b. the closes on their own: intervals that end in a CLOSING frame, every close with a switch
late = tot = 0
worst = 0.0
oth = 0
for case in ("switch", "fast-commit", "mid-commit"):
    for a, b, o in win(case):
        oth = max(oth, o)
        for mon, ts in pstate.items():
            t = [(x, s_) for x, s_ in ts if a <= x <= b]
            for (x, _), (y, s_) in zip(t, t[1:]):
                if s_ != "CLOSING":
                    continue
                tot += 1
                late += (y - x) > 1.5 * REF
                worst = max(worst, (y - x) / 1e6)
if tot:
    out("intervals-closing", 0 if late <= 0.02 * tot else (2 if oth else 1),
        f"{late}/{tot} presented intervals over 1.5 refreshes while CLOSING (all outputs, every close with a switch), worst {worst:.1f} ms"
        + ("; host contended" if oth else "") + " (limit 2 %)")
else:
    out("intervals-closing", 1, "no presented frame while CLOSING")

# 2. CPU per thread, nav + repeat
cpu = {}
for l in open(f"{ev}/cpu.tsv"):
    tag, t, tid, comm, ticks = l.rstrip("\n").split("\t")
    cpu.setdefault(tag, {})[tid] = (int(t), comm, int(ticks))
tck = os.sysconf("SC_CLK_TCK")
gd = mn = 0.0
nframes = 0
wall = 0.0
for tag in sorted(t for t in cpu if t.endswith("-0")):
    a, b = cpu[tag], cpu.get(tag[:-2] + "-1", {})
    if not b:
        continue
    t0 = min(v[0] for v in a.values()); t1 = max(v[0] for v in b.values())
    wall += (t1 - t0) / 1e9
    main = min(a, key=int)
    for tid, (t, comm, ticks) in b.items():
        if tid not in a:
            continue
        dt = (ticks - a[tid][2]) / tck
        if tid == main:
            mn += dt
        elif "gdrv" in comm:
            gd += dt
    nframes += sum(1 for ts in pres.values() for x in ts if t0 <= x <= t1)
ncont = max([o for n, a, b, o in phases if n in ("nav", "repeat")] + [0])
if nframes:
    g_ms, m_ms = 1000 * gd / nframes, 1000 * mn / nframes
    bad = 2 if ncont else 1
    tail = "; host contended" if ncont else ""
    out("gdrv-cpu", 0 if g_ms <= 1.0 else bad, f"driver thread {gd:.2f} s CPU over {wall:.1f} s ({1000 * gd / max(wall, 1e-9):.0f} ms/s), {nframes} presented output frames: {g_ms:.2f} ms per frame (limit 1 ms){tail}")
    out("main-cpu", 0 if m_ms <= 6.0 else bad, f"main thread {mn:.2f} s CPU ({100 * mn / max(wall, 1e-9):.0f} % of a core): {m_ms:.2f} ms per presented output frame (limit 6 ms){tail}")
else:
    out("gdrv-cpu", 1, "no CPU samples or no presented frames")

# 3. key wait
ages = [float(d["age_ms"]) for ts, d in keys if "age_ms" in d and any(a <= ts <= b for n, a, b, o in phases if n in ("nav", "repeat"))]
if ages:
    ages.sort()
    out("key-wait", 2, f"{len(ages)} keys: p50 {ages[len(ages) // 2]:.1f} ms, max {ages[-1]:.1f} ms (one refresh: {refresh:.1f} ms)")

# 4. selection zoom: per select during nav/repeat (zs= when the build logs it, else the timeline
# model: OutBack from the key's stamp for a key move, from the select itself for a repeat)
keyat = sorted((ts, int(d["at"])) for ts, d in keys if "at" in d)
def anchor(ts):
    best = None
    for kt, at in keyat:
        if kt <= ts and ts - kt < 5e6:
            best = at
    return best if best is not None else ts
mdraws = {}
for ts, d in draws:
    mdraws.setdefault(d["mon"], []).append((ts, d))
def zmap(d):
    zs = d.get("zs", "-")
    if zs in ("-", ""):
        return {}
    return {int(k): float(v) for k, v in (x.split(":") for x in zs.split(","))}
firsts, settles, rows = [], [], []
navwin = [(a, b) for n, a, b, o in phases if n in ("nav", "repeat")]
for i, (ts, d) in enumerate(sels):
    if not any(a <= ts <= b for a, b in navwin):
        continue
    mon, ws = d["mon"], int(d["ws"])
    tnext = sels[i + 1][0] if i + 1 < len(sels) else ts + 10**9
    seq = [(int(dd["t"]), dd) for t, dd in mdraws.get(mon, []) if ts < t < tnext and dd.get("sel", str(ws)) == str(ws) and "t" in dd]
    if not seq:
        continue  # D18: the active tile zooms too once the selection has moved (always so in nav)
    zs = []
    for tp, dd in seq:
        if has_zs:
            zs.append(zmap(dd).get(ws, 1.0))
        else:
            zs.append(1 + (SEL - 1) * outback(min(1.0, max(0.0, (tp - anchor(ts)) / 130e6))))
    if tnext - ts < 300e6:  # a repeat: the next selection comes before this one settles
        firsts.append((zs[0] - 1) / (SEL - 1))
        continue
    firsts.append((zs[0] - 1) / (SEL - 1))
    n = len(zs)
    for k in range(len(zs)):
        if all(abs(z - SEL) < 0.0006 for z in zs[k:]):
            n = k + 1
            break
    settles.append(n)
src = "zs=" if has_zs else "model (no zs= in this build's draw lines)"
navc = cont.get("nav", 0) or cont.get("repeat", 0)
if firsts:
    f50 = st.median(firsts)
    out("first-frame", 0 if f50 <= 0.6 else (2 if navc else 1), f"{len(firsts)} selections: progress of the zoom in their first frame p50 {f50:.2f} [{min(firsts):.2f}..{max(firsts):.2f}] ({src}; limit p50 <= 0.6)")
else:
    out("first-frame", 1, "no selection with a zoom found")
if settles:
    s50 = st.median(settles)
    out("settle", 0 if s50 >= 6 else (2 if navc else 1), f"{len(settles)} single selections: frames to settle p50 {s50:g} [{min(settles)}..{max(settles)}] ({src}; limit p50 >= 6)")

# 5. per-tile z continuity and z order (Round A draw lines)
if has_zs:
    worst, where = 0.0, ""
    bad_order = 0
    n_order = 0
    for mon, ds in mdraws.items():
        prev, pts_ = None, 0
        for ts, d in ds:
            if not any(a <= ts <= b for n, a, b, o in phases if n in ("nav", "repeat", "switch", "fast-commit")):
                prev = None
                continue
            t = int(d["t"])
            z = zmap(d)
            ids = [int(x.rstrip("ab")) for x in d.get("order", "").split(",") if x and not x.endswith("b")]
            if prev is not None:
                pt, pz, pids = prev
                # A selection between the two draws retargets from its key's time, which can lie
                # before the previous frame's predicted time (the prediction leads by up to 12 ms
                # plus a refresh): the step then spans from that key on.
                ksel = [anchor(sts) for sts, sd in sels if pts_ <= sts <= ts and sd.get("mon") == mon]
                t_from = min([pt] + [k for k in ksel if k])
                dt = max(1.0, (t - t_from) / REF)
                for k in set(ids) & set(pids):
                    step = abs(z.get(k, 1.0) - pz.get(k, 1.0)) / dt
                    if step > worst:
                        worst, where = step, f"mon {mon} ws {k} at t={t}"
            prev = (t, z, ids)
            pts_ = ts
            # at OPEN (no big tile) a zoomed selection comes after the active tile
            order = d.get("order", "").split(",")
            sel = d.get("sel", "-1")
            if not any(x.endswith("b") for x in order) and z.get(int(sel), 1.0) > 1.0005:
                act = [i for i, x in enumerate(order) if x.endswith("a")]
                si = [i for i, x in enumerate(order) if x == sel]
                if act and si:
                    n_order += 1
                    if si[0] < act[0]:
                        bad_order += 1
    out("z-continuity", 0 if worst <= 0.056 else 1, f"largest zoom step of any tile between consecutive frames {worst:.4f} per refresh ({where}; limit 0.056)")
    out("z-order", 0 if bad_order == 0 and n_order > 0 else 1, f"{bad_order}/{n_order} frames at OPEN drew the zoomed selection under the active tile")
else:
    out("z-continuity", 3, "not measured: the draw lines carry no per-tile zoom (zs=, Round A builds)")

# 6. closes: first CLOSING frame, full-size wallpaper of the target
for case in ("switch", "fast-commit"):
    es, waits, leads, fulls, quarter = [], [], [], [], []
    for a, b, o in win(case):
        cl = [ts for ts, d in states if a <= ts <= b and d.get("to") == "CLOSING"]
        if not cl:
            continue
        c0 = cl[0]
        at = anchor(c0)  # the commit key's stamp (the close's anchor)
        for mon, ds in mdraws.items():
            sq = [(ts, d) for ts, d in ds if c0 <= ts <= b]
            seq = [d for ts, d in sq]
            if seq:
                if mon == mon3:
                    es.append(float(seq[0]["e"]))
                    waits.append((sq[0][0] - at) / 1e6)
                    leads.append((int(seq[0]["t"]) - at) / 1e6)
                if "big_full" in seq[0]:
                    bf = [d["big_full"] for d in seq if d.get("big_full") in ("0", "1")]
                    if bf:
                        fulls.append(bf[0] == "1")
                        quarter.append(bf.index("1") if "1" in bf else len(bf))
    if es:
        judged = case == "switch"  # a fast commit's first frame waits for the switch's own work: reported only
        # e is the curve at the frame's predicted presentation, by design (T1); what the build can
        # spoil is the wait from the key to that frame's render: judged at most 1.5 refreshes
        ok = max(waits) <= 1.5 * refresh
        out(f"close-first-e-{case}", 0 if ok else (2 if cont.get(case, 0) or not judged else 1),
            f"first CLOSING frame on NESTED-3 drawn {', '.join(f'{w:.1f}' for w in waits)} ms after the commit key "
            f"(limit {1.5 * refresh:.1f}{'' if judged else ', reported only'}); predicted for {', '.join(f'{l:.1f}' for l in leads)} ms "
            f"after it, e {', '.join(f'{e:.3f}' for e in es)}")
    else:
        out(f"close-first-e-{case}", 1, "no CLOSING frame found")
    if fulls:
        out(f"close-full-{case}", 0 if all(fulls) else (1 if case == "switch" else 2),
            f"{sum(fulls)}/{len(fulls)} closes showed the target's full-size wallpaper from the first frame at half width; frames at half width or more with the quarter-size one first: {quarter}")
    elif has_zs:
        out(f"close-full-{case}", 1, "no draw of the growing target at half width or more")
for a, b, o in win("mid-commit"):
    cm = [ts for ts, d in commits if a <= ts <= b]
    sl = [ts for ts, d in sels if a <= ts <= b]
    up = [(ts, float(d["upload_us"])) for ts, d in assets if a <= ts <= b and "upload_us" in d]
    if cm:
        out("commit-upload", 3, f"commit {(cm[0] - sl[-1]) / 1e6 if sl else -1:.0f} ms after the select; full-size uploads at "
            + (", ".join(f"{(t - cm[0]) / 1e6:+.0f} ms from the commit ({u / 1000:.2f} ms)" for t, u in up) or "none (from the LRU or not done)"))
ups = [float(d["upload_us"]) for ts, d in assets if "upload_us" in d]
if ups:
    out("full-uploads", 3, f"{len(ups)} full-size uploads on the main thread: p50 {st.median(ups) / 1000:.2f} ms, max {max(ups) / 1000:.2f} ms")

# 7. origin overlap during the open (open-arrow cases), from the plan's own geometry
g3 = geo.get(mon3)
for n, a, b, o in phases:
    if not n.startswith("open-arrow"):
        continue
    if not g3:
        out(f"origin-overlap-{n}", 1, "no geometry of NESTED-3")
        continue
    W, H = g3["W"], g3["H"]
    o_box, n_box = g3["tiles"].get(35), g3["tiles"].get(34)
    sl = [(ts, d) for ts, d in sels if a <= ts <= b and d.get("ws") == "34"]
    if not o_box or not n_box or not sl:
        out(f"origin-overlap-{n}", 1, "no selection of 34 or no tiles 35/34")
        continue
    ts_sel = sl[0][0]
    tg = [ts for ts, d in toggles if a <= ts <= b]
    worst, frames, first, seen = 0.0, 0, 0.0, 0
    for ts, d in mdraws.get(mon3, []):
        if ts < ts_sel or ts > b:
            continue
        seen += 1
        order = d.get("order", "")
        e = float(d["e"])
        if has_zs:
            big = any(x == "35b" for x in order.split(","))
            zn = zmap(d).get(34, 1.0)
        else:
            big = True  # 57f6883e9865 draws the origin last in every state
            zn = 1 + (SEL - 1) * outback(min(1.0, max(0.0, (int(d["t"]) - anchor(ts_sel)) / 130e6)))
        if not big or e <= 0:
            continue
        eb = 1.0 if (1 - e) * max(W, H) < 0.5 else e
        ox = o_box[0] + (0 - o_box[0]) * eb          # the origin's left edge, growing towards 0
        nr = n_box[0] + n_box[2] + (n_box[2] * zn - n_box[2]) / 2  # the zoomed neighbour's right edge
        over = nr - ox
        if over > 0.5 and zn > 1.0005:
            if seen == 1:  # the arrow's own first frame (design §8.5, D10): judged on its own
                first = over
                continue
            frames += 1
            worst = max(worst, over)
    key_ms = (ts_sel - (min(tg) if tg else a)) / 1e6
    nominal = int(n.rsplit("-", 1)[1])
    timely = nominal - 30 <= key_ms <= nominal + 20
    ok = first <= 30 and frames <= 1 and worst <= 12
    out(f"origin-overlap-{n}", 0 if ok and timely else (2 if o or not timely else 1),
        f"Left {key_ms:.0f} ms after the open key: the origin covered the zooming 34 by {first:.1f} px in the arrow's first frame "
        f"(limit 30) and in {frames} later frame(s) by up to {worst:.1f} px (limit 1 frame, 12 px)"
        + ("" if timely else f"; not judged: the select came outside {nominal - 30}-{nominal + 20} ms"))

# 7b. the open's tail after an arrow (Round A3): OPEN within kOpenTailMs (80) of the select,
# plus one refresh of frame timing
for n, a, b, o in phases:
    if not n.startswith("open-arrow"):
        continue
    sl = [ts for ts, d in sels if a <= ts <= b and d.get("ws") == "34"]
    op = [ts for ts, d in states if a <= ts <= b and d.get("to") == "OPEN"]
    if not sl or not op:
        out(f"open-tail-{n}", 1, "no selection of 34 or no OPEN")
        continue
    tail = (op[0] - sl[0]) / 1e6
    tg = [ts for ts, d in toggles if a <= ts <= b]
    key_ms = (sl[0] - (min(tg) if tg else a)) / 1e6
    nominal = int(n.rsplit("-", 1)[1])
    timely = nominal - 30 <= key_ms <= nominal + 20
    ok = tail <= 80 + refresh
    out(f"open-tail-{n}", 0 if ok and timely else (2 if o or not timely else 1),
        f"OPEN came {tail:.0f} ms after the arrow's select, {key_ms:.0f} ms after the open key (limit {80 + refresh:.0f} ms; 57f6883e9865 ends the open 300 ms after the key whatever comes)"
        + ("" if timely else f"; not judged: the select came outside {nominal - 30}-{nominal + 20} ms"))

# 7c. the big tile's live blur follows e (render.cpp, tp.blurW; 1 with frosted tile pictures): no step where a small tile
# becomes the big one (a commit's target) or the origin becomes a plain tile (OPEN)
if has_zs:
    nb, bad, worst = 0, 0, 0.0
    for ts, d in draws:
        if not any(x.endswith("b") for x in d.get("order", "").split(",")):
            continue
        nb += 1
        # with tile pictures (M2, frosted cards in small tiles) the big tile keeps all of its blur
        want = 1.0 if d.get("blur_full") == "1" else float(d["e"])
        dw = abs(float(d.get("blur_w", -1)) - want)
        if dw > 0.002 and not (float(d["e"]) > 0.999 and float(d.get("blur_w", 0)) >= 0.999):
            bad += 1
            worst = max(worst, dw)
    out("blur-weight", 0 if nb and not bad else 1, f"{bad}/{nb} frames with a big tile drew its layers' blur at a weight other than e (worst {worst:.3f})")

# 8. the old origin after a switch while open (frames)
sw = f"{ev}/switch-open"
def ppm(path):
    with open(path, "rb") as f:
        data = f.read()
    parts, pos = [], 0
    while len(parts) < 4:
        while data[pos:pos + 1].isspace():
            pos += 1
        if data[pos:pos + 1] == b"#":
            while data[pos:pos + 1] not in (b"\n", b""):
                pos += 1
            continue
        start = pos
        while not data[pos:pos + 1].isspace():
            pos += 1
        parts.append(data[start:pos])
    w, h = int(parts[1]), int(parts[2])
    return w, h, data[pos + 1:]
swin = [(a, b) for n, a, b, o in phases if n == "switch-open"]
frames_tsv = f"{sw}/fc/frames.tsv"
if swin and os.path.exists(frames_tsv) and g3 and 35 in g3["tiles"]:
    a, b = swin[0]
    tsw = [ts for ts, d in sels if a <= ts <= b] + [ts for ts, d in states if a <= ts <= b]
    t_sw = min(tsw) if tsw else a
    fr = []
    for l in open(frames_tsv):
        p = l.split()
        if p and p[0].isdigit() and len(p) >= 8 and int(p[1]) > t_sw + 1e6 and os.path.exists(f"{sw}/fc/{p[7]}"):
            fr.append((int(p[1]), f"{sw}/fc/{p[7]}"))
    fr.sort()
    x, y, w, h = g3["tiles"][35]
    band = []
    for d0 in range(2, 13):
        for xx in range(int(x) - 12, int(x + w) + 13):
            band += [(xx, int(y) - d0), (xx, int(y + h) - 1 + d0)]
        for yy in range(int(y), int(y + h)):
            band += [(int(x) - d0, yy), (int(x + w) - 1 + d0, yy)]
    if len(fr) >= 2:
        W_, H_, last = ppm(fr[-1][1])
        worst_px, worst_lv = 0, 0
        for t, path in fr[:-1]:
            W2, H2, img = ppm(path)
            n_bad, lv = 0, 0
            for (xx, yy) in band:
                if 0 <= xx < W2 and 0 <= yy < H2:
                    i = 3 * (yy * W2 + xx)
                    dd = max(abs(img[i] - last[i]), abs(img[i + 1] - last[i + 1]), abs(img[i + 2] - last[i + 2]))
                    lv = max(lv, dd)
                    if dd > 8:
                        n_bad += 1
            worst_px, worst_lv = max(worst_px, n_bad), max(worst_lv, lv)
        out("origin-still", 0 if worst_px <= 24 else 1, f"{len(fr)} frames after the switch: at most {worst_px} band pixels differ by more than 8 levels from the last frame (max {worst_lv} levels; limit 24 px)")
    else:
        out("origin-still", 1, f"only {len(fr)} captured frame(s) after the switch")
else:
    out("origin-still", 1, "no capture of the switch")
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
# crops of the captured frames for the eye (the old origin 35 and its neighbours), then no raw frames
if [[ -s $SW/fc/frames.tsv ]]; then
  while read -r seq pres ready dx dy dw dh file; do
    [[ $seq =~ ^[0-9]+$ && -f $SW/fc/$file ]] || continue
    magick "$SW/fc/$file" -crop 1500x420+1000+500 +repage "$SW/f-$(printf %03d "$seq")-$pres.png" 2> /dev/null
  done < "$SW/fc/frames.tsv"
  cp "$SW/fc/frames.tsv" "$SW/frames.tsv"
  rm -f "$SW"/fc/*.ppm
fi
# the captured close with a switch: a strip of the frames from just before the commit to 150 ms
# after it, for the eye (the target 34's cards frost in as it grows), then no raw frames
if [[ -s $SC/fc/frames.tsv ]]; then
  tc=$(grep -a ' commit ' "$EV/timing.log" | tail -1 | cut -d' ' -f1)
  mapfile -t picks < <(awk -v tc="${tc:-0}" '$1 ~ /^[0-9]+$/ && $2 >= tc - 40000000 && $2 <= tc + 150000000 {print $8}' "$SC/fc/frames.tsv" | head -10)
  (( ${#picks[@]} )) && (cd "$SC/fc" && magick "${picks[@]}" -resize 640x360 +append "$SC/strip.png" 2> /dev/null)
  cp "$SC/fc/frames.tsv" "$SC/frames.tsv"
  rm -f "$SC"/fc/*.ppm
  acc_log "switch-close: ${#picks[@]} frames from 40 ms before the commit to 150 ms after it in $SC/strip.png"
fi
acc_health health
acc_done
