#!/usr/bin/env bash
# T3 liveness (design §11.2, R3). Scene live (with the browser: Google Chrome, one process, an
# isolated profile under the instance folder; it stands in for Chromium and Electron, which are not
# installed; Firefox is not part of this test). On hidden workspaces:
#   14  t3-mpv      mpv testsrc2 at 60 fps (IPC socket; WAYLAND_DEBUG=client: its commits)
#   15  t3-counter  foot with a counter every 10 ms (WAYLAND_DEBUG=client: its commits)
#   13  the scene's Chrome window playing pages/video.html (console lines with resume events)
#   33  t3-app      a Chrome --app window of pages/video.html (canvas only)
#   16, 22, 33  t3-clog1, t3-clog (moved to 26 while open), t3-clog3: conflog, drawing on every
#               frame callback (one per output)
#   32  the scene's conflog (fullscreen): its configure events carry "suspended"
# Opens (--quick 3, --full 10): Alt+Up, 2 s open, Alt+Up, 1.2 s closed. Then a light phase of 2
# more opens with Chrome stopped (SIGSTOP) and Hyprland's blur and the backdrop blur off, so that
# the outputs present at full rate and the rates can be judged (the "-light" checks). Then one
# more open with the pass-through bind Ctrl+Alt+code:11 (the scene switches NESTED-3 to 32) and a
# window move (t3-clog from 22 to 26) while OPEN.
# Checks:
#   mpv-first, foot-first  first commit with a buffer after the key <= 2 refreshes (33.4 ms),
#                          every open (key = the plugin's anchor of the opening toggle)
#   mpv-rate               while open (from 300 ms after the key to the close key), mpv commits
#                          on >= 95 % (57 of 60) of NESTED-1's presented frames; RELATIVE when
#                          NESTED-1 presents fewer than 57 frames per second
#   mpv-drops              mpv frame-drop-count (IPC) grows by < 5 % of the frames of that time;
#                          when NESTED-1 itself presents fewer than 57 frames per second (the
#                          harness is slower than the video), RELATIVE with the drops beyond those
#                          the output's rate forces (FAIL when that excess is 5 % or more)
#   conflog-rate           each conflog draws (and the foot commits) on >= 95 % of its output's
#                          presented frames while open; RELATIVE when an output presents fewer than
#                          57 frames per second (the harness is slower than a real session)
#   conflog-open           the conflog on 32 gets no "suspended" configure while open
#   conflog-closed         its "suspended" configure comes within 2 refreshes of CLOSED
#   browser                Chrome's first frame after the key (resume event) and frames per second
#                          from 300 ms after the key (p50, p5), for the video page and the --app
#                          window: RELATIVE (reported; target >= 50 fps)
#   switch                 Ctrl+Alt+code:11 while open switches NESTED-3 to 32 and the overview
#                          stays open
#   moved                  after the move, t3-clog keeps drawing at the rate it had before it (per
#                          NESTED-2 frame) and gets no "suspended" configure while open
# Evidence: opens.tsv, commits-*.tsv, chrome lines in logs/client-chrome.log, mpv.tsv.
#   usage: t3_live.sh PLUGIN.so [--quick|--full]
set -uo pipefail
source "$(dirname "$(readlink -f "$0")")/lib/acc.sh"
acc_init T3 "$@"
NOPEN=3; [[ $MODE == full ]] && NOPEN=10
CHROME=/opt/google/chrome/google-chrome
[[ -x $CHROME ]] || acc_error "Google Chrome is not installed at $CHROME"

extra=$(acc_extra t3 <<'LUA'
-- T3's clients on hidden workspaces.
hl.window_rule({ name = "t3-mpv", match = { class = "^t3-mpv$" }, workspace = "14 silent" })
hl.window_rule({ name = "t3-counter", match = { class = "^t3-counter$" }, workspace = "15 silent" })
hl.window_rule({ name = "t3-clog", match = { class = "^t3-clog$" }, workspace = "22 silent" })
hl.window_rule({ name = "t3-clog1", match = { class = "^t3-clog1$" }, workspace = "16 silent" })
hl.window_rule({ name = "t3-clog3", match = { class = "^t3-clog3$" }, workspace = "33 silent" })
LUA
)
acc_scene live "$extra"
read -r RT0 MONO0 <<< "$(python3 -c 'import time; print(time.clock_gettime_ns(time.CLOCK_REALTIME), time.clock_gettime_ns(time.CLOCK_MONOTONIC))')"
client t3mpv env WAYLAND_DEBUG=client mpv --no-config --wayland-app-id=t3-mpv --no-audio --loop-file=inf --hwdec=no \
  --input-ipc-server="$OUT/t3mpv.sock" 'av://lavfi:testsrc2=size=1280x720:rate=60'
client t3counter env WAYLAND_DEBUG=client foot --app-id=t3-counter \
  sh -c 'i=0; while :; do printf "\r%010d" "$i"; i=$((i + 1)); sleep 0.01; done'
client t3clog "$T/conflog" --app-id t3-clog --log "$EV/clog.log"
client t3clog1 "$T/conflog" --app-id t3-clog1 --log "$EV/clog1.log"
client t3clog3 "$T/conflog" --app-id t3-clog3 --log "$EV/clog3.log"
for c in t3-mpv t3-counter t3-clog t3-clog1 t3-clog3; do [[ -n $(acc_wait_class "$c" 15) ]] || acc_error "$c did not map"; done
# The Chrome --app window: the running Chrome process opens it; it is moved to 33 when it maps.
addresses() { hc -j clients | python3 -c 'import json,sys
for c in json.load(sys.stdin): print(c["address"])' | sort; }
CH="$OUT/chrome-home"
before=$(addresses)
client t3app env HOME="$CH" XDG_CONFIG_HOME="$CH/.config" XDG_DATA_HOME="$CH/.local/share" XDG_CACHE_HOME="$CH/.cache" \
  XDG_STATE_HOME="$CH/.local/state" "$CHROME" --user-data-dir="$OUT/chrome-profile" --ozone-platform=wayland \
  --password-store=basic --no-first-run --no-default-browser-check --disable-sync --disable-background-networking \
  --disable-component-update --disable-default-apps --disable-extensions --mute-audio \
  --autoplay-policy=no-user-gesture-required --enable-logging=stderr --v=0 --new-window \
  "--app=file://$ACC_TOOLS_SRC/../pages/video.html?layout=canvas&log=0.1&resume=50&tag=t3app"
app=""
for _ in $(seq 150); do
  app=$(comm -13 <(echo "$before") <(addresses) | head -n1)
  [[ -n $app ]] && break
  sleep 0.1
done
[[ -n $app ]] || acc_error "the Chrome --app window did not map"
hc dispatch "hl.dsp.window.move({ workspace = \"33\", follow = false, window = \"address:$app\" })" > /dev/null
for w in 11 24 35; do hc dispatch "hl.dsp.focus({ workspace = $w })" > /dev/null; done
sleep 2.0
acc_log "active workspaces: $(acc_active)"
acc_load
sleep 1.0

mpvprop() {  # PROPERTY -> value over mpv's IPC socket (the test's own mpv)
  python3 -I - "$OUT/t3mpv.sock" "$1" <<'PY'
import json, socket, sys
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.settimeout(2)
try:
    s.connect(sys.argv[1])
    s.sendall((json.dumps({"command": ["get_property", sys.argv[2]]}) + "\n").encode())
    buf = b""
    while b"\n" not in buf:
        buf += s.recv(4096)
    for line in buf.decode().splitlines():
        d = json.loads(line)
        if "error" in d:
            print(d.get("data", "na") if d["error"] == "success" else "na")
            break
except Exception:
    print("na")
PY
}

printf 'n\tt0\topen_t\tm0\tm1\tclose_t\tt1\tstate\tdrops0\tdrops1\tkind\n' > "$EV/opens.tsv"
open_once() {  # N KIND: Alt+Up, 2 s open, Alt+Up, 1.2 s closed
  local t0 s ot m0 d0 d1 m1 ct t1
  t0=$(acc_now)
  kb --log "$EV/vkbd-$2-$1.log" alt+up > /dev/null 2>&1
  s=$(acc_waitstate OPEN 3); ot=$(acc_now)
  sleep 0.3
  m0=$(acc_now); d0=$(mpvprop frame-drop-count)
  sleep 1.7
  d1=$(mpvprop frame-drop-count); m1=$(acc_now)
  kb --log "$EV/vkbd-$2-$1-close.log" alt+up > /dev/null 2>&1
  acc_waitstate CLOSED 3 > /dev/null; ct=$(acc_now)
  sleep 1.2; t1=$(acc_now)
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$1" "$t0" "$ot" "$m0" "$m1" "$ct" "$t1" "$s" "$d0" "$d1" "$2" >> "$EV/opens.tsv"
}
for i in $(seq "$NOPEN"); do open_once "$i" main; done
# A light phase for the rates: Chrome stopped (SIGSTOP), Hyprland's blur and the backdrop blur
# off, so that the outputs can present at full rate; mpv, foot and the conflogs keep running.
chrome_pids=$(pgrep -f -- "--user-data-dir=$OUT/chrome-profile" | tr '\n' ' ')
for pid in $chrome_pids; do kill -STOP "$pid" 2> /dev/null; done
hc eval 'hl.config({ decoration = { blur = { enabled = false } } })' > /dev/null
acc_opt backdrop_blur 0
sleep 0.5
for i in 1 2; do open_once "$i" light; done
hc eval 'hl.config({ decoration = { blur = { enabled = true } } })' > /dev/null
acc_opt backdrop_blur 1
for pid in $chrome_pids; do kill -CONT "$pid" 2> /dev/null; done
sleep 1.0

# The pass-through switch and a window move while OPEN.
clog=$(acc_wait_class t3-clog 2)
kb alt+up > /dev/null 2>&1
s0=$(acc_waitstate OPEN 3)
sleep 0.3
kb ctrl+alt+code:11 > /dev/null 2>&1
sleep 0.4
sw_ws=$(acc_active_ws NESTED-3); sw_state=$(acc_state)
mv0=$(acc_now)
hc dispatch "hl.dsp.window.move({ workspace = \"26\", follow = false, window = \"address:$clog\" })" > /dev/null
sleep 1.2
mv1=$(acc_now)
mv_ws=$(hc -j clients | python3 -c 'import json,sys
for c in json.load(sys.stdin):
    if c["class"] == "t3-clog": print(c["workspace"]["id"]); break')
mv_state=$(acc_state)
kb alt+up > /dev/null 2>&1
acc_waitstate CLOSED 3 > /dev/null
mvc=$(acc_now)
sleep 0.6
acc_check switch "$([[ $s0 == OPEN && $sw_ws == 32 && $sw_state == OPEN ]]; echo $?)" \
  "Ctrl+Alt+code:11 while open: NESTED-3 shows $sw_ws (want 32), state $sw_state (want OPEN)"
for w in 11 24 35; do hc dispatch "hl.dsp.focus({ workspace = $w })" > /dev/null; done
sleep 1.0

python3 -I - "$EV" "$TL" "$LOGS" "$HZ" "$RT0" "$MONO0" "$mv0" "$mv1" "$mvc" "$mv_ws" "$mv_state" <<'PY' > "$EV/summary.txt"
import re, sys, time
ev, tl, logs, hz = sys.argv[1], sys.argv[2], sys.argv[3], float(sys.argv[4])
rt0, mono0 = int(sys.argv[5]), int(sys.argv[6])
mv0, mv1, mvc, mv_ws, mv_state = int(sys.argv[7]), int(sys.argv[8]), int(sys.argv[9]), sys.argv[10], sys.argv[11]
period = 1e9 / hz
off = rt0 - mono0                      # CLOCK_REALTIME - CLOCK_MONOTONIC
gmtoff = time.localtime().tm_gmtoff
rows = [l.rstrip("\n").split("\t") for l in open(f"{ev}/opens.tsv")][1:]
allopens = [dict(zip(["n", "t0", "open_t", "m0", "m1", "close_t", "t1", "state", "d0", "d1", "kind"], r)) for r in rows]
opens = [o for o in allopens if o["kind"] == "main"]
light = [o for o in allopens if o["kind"] == "light"]
tll = open(tl).read().splitlines()
def kv(line):
    return dict(x.split("=", 1) for x in line.split()[2:] if "=" in x)

# The plugin's anchor of each opening toggle, and the CLOSED transitions.
anchors, closed = [], []
for l in tll:
    p = l.split()
    if len(p) < 2:
        continue
    if p[1] == "toggle" and " state=CLOSED " in l and "declined=-" in l:
        anchors.append(int(kv(l)["anchor"]))
    elif p[1] == "state" and kv(l).get("to") == "CLOSED":
        closed.append(int(p[0]))
def anchor_in(a, b):
    return next((x for x in anchors if a <= x <= b), None)
def closed_in(a, b):
    return next((x for x in closed if a <= x <= b), None)
def presented(mon, a, b):
    return sum(1 for l in tll if l.split()[1:2] == ["presented"] and f" mon={mon} " in l and a <= int(l.split()[0]) <= b)

# WAYLAND_DEBUG lines: "[HH:MM:SS.uuuuuu] {queue}  -> wl_surface#N.commit()" (wall-clock time of day).
def tod_to_mono(tod, ref_rt):
    best = None
    for z in {0, gmtoff}:
        day = (ref_rt // 86_400_000_000_000) * 86_400_000_000_000
        c = day + int(tod * 1e9) - z * 1_000_000_000
        for d in (-86_400_000_000_000, 0, 86_400_000_000_000):
            if best is None or abs(c + d - ref_rt) < abs(best - ref_rt):
                best = c + d
    return best - off
def commits(name):
    out, attached = [], set()
    rx = re.compile(r"^\[(\d\d):(\d\d):(\d\d\.\d+)\].*-> wl_surface#(\d+)\.(attach|commit)\(")
    try:
        lines = open(f"{logs}/client-{name}.log", errors="replace")
    except OSError:
        return out
    for l in lines:
        m = rx.match(l)
        if not m:
            continue
        tod = int(m.group(1)) * 3600 + int(m.group(2)) * 60 + float(m.group(3))
        sid = m.group(4)
        if m.group(5) == "attach":
            attached.add(sid)
        elif sid in attached:
            attached.discard(sid)
            out.append((tod_to_mono(tod, rt0), sid))
    return out
res = []
for name, label in (("t3mpv", "mpv"), ("t3counter", "foot")):
    cs = commits(name)
    with open(f"{ev}/commits-{label}.tsv", "w") as f:
        f.write("mono_ns\tsurface\n" + "".join(f"{t}\t{s}\n" for t, s in cs))
    lat = []
    for o in opens:
        a = anchor_in(int(o["t0"]), int(o["open_t"]))
        if a is None:
            lat.append(None)
            continue
        first = next((t for t, _ in cs if t > a), None)
        lat.append(None if first is None else (first - a) / 1e6)
    good = [x for x in lat if x is not None]
    ok = len(good) == len(opens) and all(x <= 2 * period / 1e6 for x in good)
    res.append(f"{label}-first {0 if ok else 1} first commit with a buffer after the key, ms: "
               + ", ".join("-" if x is None else f"{x:.1f}" for x in lat) + f" (limit {2 * period / 1e6:.1f}; {len(cs)} commits logged)")
    if label == "mpv":
        mpv_commits = cs

# mpv's rate and drops while open, per phase (main: the live scene; light: Chrome stopped and the
# blur off). Judged when NESTED-1 presents >= 57 frames per second; when the harness is slower,
# reported only (the drops then beyond those that the output's rate forces).
def mpv_checks(group, suffix):
    if not group:
        return
    rates, ratios, ofps, dr, excess = [], [], [], [], []
    for o in group:
        m0, m1 = int(o["m0"]), int(o["m1"])
        n = sum(1 for t, _ in mpv_commits if m0 <= t <= m1)
        fr = presented(1, m0, m1)
        f1 = fr / ((m1 - m0) / 1e9)
        rates.append(n / ((m1 - m0) / 1e9))
        ofps.append(f1)
        ratios.append(n / fr if fr else 0)
        try:
            d = 100 * (int(o["d1"]) - int(o["d0"])) / (60 * (m1 - m0) / 1e9)
        except ValueError:
            d = None
        dr.append(d)
        excess.append(None if d is None else d - max(0.0, 100 * (1 - f1 / 60)))
    slow = min(ofps) < 57
    ok = min(ratios) >= 0.95
    res.append(f"mpv-rate{suffix} {2 if slow else (0 if ok else 1)} mpv commits per NESTED-1 presented frame while open: "
               + ", ".join(f"{r:.3f}" for r in ratios) + " (want >= 0.95); commits per second: "
               + ", ".join(f"{r:.1f}" for r in rates) + "; NESTED-1 frames per second: " + ", ".join(f"{r:.1f}" for r in ofps))
    ok = all(x is not None and x < 5 for x in (excess if slow else dr))
    res.append(f"mpv-drops{suffix} {(2 if ok else 1) if slow else (0 if ok else 1)} frame-drop-count growth while open, % of 60 fps: "
               + ", ".join("-" if x is None else f"{x:.1f}" for x in dr) + " (want < 5)"
               + ("; beyond what NESTED-1's rate forces: " + ", ".join("-" if x is None else f"{x:.1f}" for x in excess) + " %" if slow else ""))
mpv_checks(opens, "")
mpv_checks(light, "-light")

# The conflog on 32: "suspended" configures.
cf = []
for l in open(f"{logs}/conflog-32.log", errors="replace"):
    p = l.split()
    if len(p) > 2 and p[1] == "configure" and p[0].isdigit():
        m = re.search(r"suspended=([01])", l)
        if m:
            cf.append((int(p[0]), m.group(1)))
bad_open, late = [], []
for o in opens:
    a = anchor_in(int(o["t0"]), int(o["open_t"]))
    c = closed_in(int(o["m1"]), int(o["t1"]))
    if a is None or c is None:
        bad_open.append(f"open {o['n']}: no anchor or CLOSED")
        continue
    if any(a <= t < c and s == "1" for t, s in cf):
        bad_open.append(f"open {o['n']}")
    nxt = next((t for t, s in cf if t >= c and s == "1"), None)
    late.append(None if nxt is None else (nxt - c) / 1e6)
res.append(f"conflog-open {0 if not bad_open else 1} the conflog on 32 got no suspended configure while open in "
           f"{len(opens) - len(bad_open)}/{len(opens)} opens" + (f" (not: {', '.join(bad_open)})" if bad_open else ""))
ok = bool(late) and all(x is not None and x <= 2 * period / 1e6 for x in late)
res.append(f"conflog-closed {0 if ok else 1} suspended again after CLOSED, ms: "
           + ", ".join("-" if x is None else f"{x:.1f}" for x in late) + f" (limit {2 * period / 1e6:.1f})")

# Chrome: resume events and fps lines (epoch_ms is CLOCK_REALTIME in ms).
chrome = []
rx = re.compile(r"OMASPACES-VIDEO(-EVENT)? (.*)$")
try:
    for l in open(f"{logs}/client-chrome.log", errors="replace"):
        m = rx.search(l)
        if not m:
            continue
        body = m.group(2).split('", source')[0]
        d = dict(x.split("=", 1) for x in body.split() if "=" in x)
        if "epoch_ms" not in d or "tag" not in d:
            continue
        d["mono"] = int(float(d["epoch_ms"]) * 1e6) - off
        d["event"] = bool(m.group(1))
        chrome.append(d)
except OSError:
    pass
for tag in ("w13", "t3app"):
    firsts, fps = [], []
    for o in opens:
        a = anchor_in(int(o["t0"]), int(o["open_t"]))
        if a is None:
            continue
        r = next((d for d in chrome if d["tag"] == tag and d["event"] and d.get("name") == "resume" and d["mono"] >= a), None)
        firsts.append(None if r is None or r["mono"] > int(o["m1"]) else (r["mono"] - a) / 1e6)
        fps += [float(d["raf_fps"]) for d in chrome if d["tag"] == tag and not d["event"] and "raf_fps" in d
                and a + 400e6 <= d["mono"] <= int(o["m1"])]
    fps.sort()
    q = lambda p: "-" if not fps else f"{fps[min(len(fps) - 1, int(p * len(fps)))]:.1f}"
    res.append(f"browser-{tag} 2 first frame after the key (resume event), ms: "
               + ", ".join("-" if x is None else f"{x:.0f}" for x in firsts)
               + f"; frames per second from 300 ms after the key ({len(fps)} periods of 100 ms): p50 {q(0.5)} p5 {q(0.05)} (target >= 50)")

# The conflogs (one per output): frames drawn per presented frame of their output while open.
def clog(name):
    out = []
    for l in open(f"{ev}/{name}.log", errors="replace"):
        p = l.split()
        if len(p) > 1 and p[0].isdigit():
            out.append((int(p[0]), p[1], l))
    return out
logs3 = {"clog1": (1, clog("clog1")), "clog": (2, clog("clog")), "clog3": (3, clog("clog3"))}
foot = [t for t, _ in commits("t3counter")]
def rate_checks(group, suffix):
    if not group:
        return
    parts, worst, minfps = [], 9.0, 999.0
    for name, (mon, cb) in list(logs3.items()) + [("foot", (1, None))]:
        ratios = []
        for o in group:
            m0, m1 = int(o["m0"]), int(o["m1"])
            n = sum(1 for t in foot if m0 <= t <= m1) if cb is None else sum(1 for t, e, _ in cb if e == "frame" and m0 <= t <= m1)
            fr = presented(mon, m0, m1)
            minfps = min(minfps, fr / ((m1 - m0) / 1e9))
            ratios.append(n / fr if fr else 0.0)
        worst = min([worst] + ratios)
        parts.append(("t3-counter foot commits" if cb is None else f"t3-{name}") + f" (mon {mon}): " + ", ".join(f"{r:.2f}" for r in ratios))
    # Judged at full rate (>= 57 presented frames per second); when the harness is slower, only
    # reported (seen in the live scene at ~31 fps: the shm clients at 0.50; mpv, dmabuf, at 0.98).
    status = (0 if worst >= 0.95 else 1) if minfps >= 57 else 2
    res.append(f"conflog-rate{suffix} {status} frames drawn (conflogs) or committed (foot) per presented frame of their output while open: "
               + "; ".join(parts) + f" (want >= 0.95); slowest output {minfps:.1f} frames/s")
rate_checks(opens, "")
rate_checks(light, "-light")

# The window moved while open (until the CLOSED transition of that open).
cb = logs3["clog"][1]
cl = closed_in(mv1, mvc + 1_000_000_000) or mvc
def ratio(a, b):
    n = sum(1 for t, e, _ in cb if e == "frame" and a <= t <= b)
    fr = presented(2, a, b)
    return (n / fr if fr else 0.0), n, fr
before, _, _ = ratio(int(mv0 - 600e6), mv0)
after, frames, fr = ratio(int(mv0 + 300e6), mv1)
susp = sum(1 for t, e, l in cb if e == "configure" and mv0 <= t < cl and "suspended=1" in l)
ok = mv_ws == "26" and mv_state == "OPEN" and fr > 0 and after >= 0.8 * before and after > 0 and susp == 0
res.append(f"moved {0 if ok else 1} t3-clog moved to {mv_ws} (want 26) while {mv_state}; frames drawn per NESTED-2 frame after the move "
           f"{after:.2f} ({frames}/{fr}), before it {before:.2f} (want no drop); suspended configures before CLOSED: {susp}")
print("\n".join(res))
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
