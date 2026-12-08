#!/usr/bin/env bash
# Regression checks for the findings of the hardening review (2026-12-08) that the harness can
# show, and for gap c of M1, in one live-light instance (about 40 s):
#   gap-c   a workspace switch that is not ours (a dispatch, as a bind's) on the focused monitor
#           while OPEN moves the selection to the new active tile, shown
#   IN-02   a double click on a tile (150 ms apart): the second click reaches no client
#   IN-01   a layer with exclusive keyboard interactivity mapped while OPEN cancels the
#           overview: CLOSED, input released, nothing of ours left
#   RR-02   an output at scale 2: a window in a tile sits where the tile's scale puts it (a
#           magenta conflog floating on 22, NESTED-2 at 1280x720 logical; the share of magenta
#           pixels in its expected box of a screenshot taken while OPEN)
#   LT-03   a reversal from a Hyprland doLater in the idle batch of the deferred release (a
#           config.reloaded handler that toggles while CLOSING, set off by reload_config and a
#           toggle in one eval): the release is dropped as stale, and the overview ends OPEN with
#           its key handler and grab
#   LT-01   a Lua handler of omaspaces.toggled that opens again on "closed", then an unload in
#           CLOSING: the unload's closed announce opens nothing (declined=unloading), a key and a
#           click reach a client afterwards, and the build loaded again finds no grab
#   RR-03   a rotated output (transform 1): its wallpaper textures have the rotated size
#   RR-04   an opaque fullscreen foot with nothing above it (Hyprland's solitary-client path,
#           drawn at LAST_MOMENT; the shell's top and overlay stand-ins of NESTED-3 are stopped)
#           with software cursors: the cursor is recorded again over the overview
#   RR-01   a mirror set while OPEN: no draw on the mirror, the source keeps drawing
#   IN-06   Hyprland's kill-mode crosshair survives an open and close of the overview (last:
#           Hyprland leaves the crosshair string in its override controller after kill mode)
# Not here (see native/docs/status.md, "Hardening round"): LT-02 and IN-03 need an exception
# thrown at a chosen point (no fault injection in a build); RR-05 is a race with the decoder
# thread (an unload waits for at most one decode).
#   usage: review_regress.sh PLUGIN.so
set -uo pipefail
source "$(dirname "$(readlink -f "$0")")/lib/acc.sh"
acc_init RV "$@"

extra=$(acc_extra rv <<'LUA'
-- The review's window: a conflog alone on 14 (hidden, NESTED-1; 12 holds a fullscreen mpv).
hl.window_rule({ name = "rv-a", match = { class = "^rv-a$" }, workspace = "14 silent" })
-- RR-02: a magenta conflog floating in the middle of 22 (NESTED-2), above its tiled window.
hl.window_rule({ name = "rv-mag", match = { class = "^rv-mag$" }, workspace = "22 silent", float = true, size = { 400, 240 }, center = true })
-- RR-04: an opaque fullscreen foot alone on 37 (NESTED-3).
hl.window_rule({ name = "rv-fs", match = { class = "^rv-fs$" }, workspace = "37 silent", fullscreen = true })
-- LT-03: a handler that toggles while CLOSING when a config reload runs (a Hyprland doLater).
hl.on("config.reloaded", function()
  local ok, s = pcall(function() return hl.plugin.omaspaces.state() end)
  if ok and type(s) == "table" and s.state == "CLOSING" then hl.plugin.omaspaces.toggle() end
end)
LUA
)
acc_scene live-light "$extra"
client keeper-ptr "$T/vptr" sleep 600000
client rva "$T/conflog" --app-id rv-a --log "$EV/clog-a.log" --no-frame-log
client rvfs foot --app-id=rv-fs sh -c 'printf "%s\n" "$0"; exec cat > /dev/null' rv-fs
[[ -n $(acc_wait_class rv-a 10) ]] || acc_error "rv-a did not map"
[[ -n $(acc_wait_class rv-fs 10) ]] || acc_error "rv-fs did not map"
acc_load
copies=0

since() { awk -v a="$2" -v b="${3:-0}" '$1+0 >= a+0 && (b+0 == 0 || $1+0 <= b+0)' "$1"; }   # FILE T0 [T1]
center_of() {  # CLASS -> "x y" (layout coordinates of the window's centre)
  hc -j clients | python3 -c 'import json,sys
for c in json.load(sys.stdin):
    if c["class"] == sys.argv[1]:
        print(c["at"][0] + c["size"][0] // 2, c["at"][1] + c["size"][1] // 2); break' "$1"
}
finish() { [[ $(acc_state) == CLOSED ]] || { hc omaspaces close > /dev/null 2>&1; acc_waitstate CLOSED 4 > /dev/null; }; }
base() {
  finish
  for w in 11 24 35; do hc dispatch "hl.dsp.focus({ workspace = $w })" > /dev/null; done
  hc dispatch 'hl.dsp.focus({ workspace = 11 })' > /dev/null
  sleep 0.5
}
inputf() { acc_field "$1" "$(acc_dump | grep -a '^input ')"; }   # FIELD of the dump's input line
selection() { acc_dump | grep -a '^selection ' | sed -E 's/.* ws=([0-9-]+) .* shown=([01]).*/\1 \2/'; }
reload_plugin() {  # a copy of the build (a new path: no stale dlopen handle)
  copies=$((copies + 1))
  mkdir -p "$H/plugin-copies"
  local so="$H/plugin-copies/$(basename "$SO" .so)-$copies.so"
  cp "$SO" "$so"
  "$HS/load-plugin.sh" --opt debug_timing=1 "$so" > "$EV/reload-$copies.log" 2>&1
}

# ---- gap c: a switch by a bind while open moves the selection --------------------------------
base
hc omaspaces open > /dev/null; acc_waitstate OPEN 3 > /dev/null
read -r w0 s0 <<< "$(selection)"
hc dispatch 'hl.dsp.focus({ workspace = 13 })' > /dev/null
sleep 0.4
read -r w1 s1 <<< "$(selection)"
st=$(acc_state)
finish
a=$(acc_active_ws NESTED-1)
acc_check gap-c "$([[ $w0 == 11 && $w1 == 13 && $s1 == 1 && $st == OPEN && $a == 13 ]]; echo $?)" \
  "open on 11 (selection ws=$w0), a dispatch switches NESTED-1 to 13: selection ws=$w1 shown=$s1 (want 13, 1), state $st; after the close NESTED-1 shows $a"

# ---- IN-02: the second click of a double click reaches nobody --------------------------------
base
hc omaspaces open > /dev/null; acc_waitstate OPEN 3 > /dev/null
sleep 0.2
read -r tx ty <<< "$(acc_tile_center NESTED-1 14)"
t0=$(acc_now)
if [[ -n ${tx:-} ]]; then
  move "$tx" "$ty" > /dev/null 2>&1; sleep 0.1
  move $((tx + 3)) "$ty" > /dev/null 2>&1; sleep 0.2
  ptr click sleep 150 click > /dev/null 2>&1
fi
acc_waitstate CLOSED 4 > /dev/null
sleep 0.4
a=$(acc_active_ws NESTED-1)
nb=$(since "$EV/clog-a.log" "$t0" | grep -c ' button ')
acc_check IN-02 "$([[ -n ${tx:-} && $a == 14 && $nb == 0 ]]; echo $?)" \
  "a double click (150 ms) on tile 14 at ${tx:-?},${ty:-?}: NESTED-1 shows $a (want 14); button events at rv-a, alone on 14, since the first click: $nb (want 0)"

# ---- IN-01: a keyboard layer mapped while open cancels the overview --------------------------
base
mark=$(acc_logmark); t0=$(acc_now)
hc omaspaces open > /dev/null; acc_waitstate OPEN 3 > /dev/null
client rvlayer "$T/layerclient" --namespace rv-launcher --layer top --keyboard exclusive --box 200,200,400,300 --output NESTED-1 --seconds 2 --log "$EV/layer.log"
sleep 0.6
s1=$(acc_state)
held=$(inputf held); grab=$(inputf our_grab)
sleep 2.0
why=$(acc_tl_since "$t0" | awk '$2 == "cancel"' | grep -o 'why=[a-z ]*' | head -n1)
clean=$(acc_clean)
acc_check IN-01 "$([[ $s1 == CLOSED && $held == 0 && $grab == 0 && $why == "why=keyboard layer opened"* && $clean == clean ]]; echo $?)" \
  "a top layer with exclusive keyboard mapped while OPEN: state $s1 (want CLOSED), held=$held our_grab=$grab, cancel ${why:-none}; after the layer is gone: $clean"

# ---- RR-02: windows in the tiles of a scale-2 output -----------------------------------------
# Before the fix the tile's offset was applied in logical units to pixel boxes: at scale 2 every
# window sat its tile's logical offset short of its place (here at least 78 px across and 232 px
# down). Run before LT-01: a build without LT-01's fix keeps a stale grab after that case.
base
hc eval 'hl.monitor({ output = "NESTED-2", mode = "2560x1440@59.951", position = "2560x0", scale = 2 })' > /dev/null
sleep 1.0
client rvmag "$T/conflog" --app-id rv-mag --color ff00ff --size 400x240 --log "$EV/clog-mag.log" --no-frame-log
[[ -n $(acc_wait_class rv-mag 10) ]] || acc_error "rv-mag did not map"
hc dispatch 'hl.dsp.focus({ workspace = 24 })' > /dev/null   # NESTED-2 holds the selection: no grey
sleep 0.6
geo=$(hc -j clients | python3 -c 'import json,sys
for c in json.load(sys.stdin):
    if c["class"] == "rv-mag": print(c["workspace"]["id"], *c["at"], *c["size"]); break')
hc omaspaces open > /dev/null; acc_waitstate OPEN 3 > /dev/null
sleep 0.4
acc_shot NESTED-2 "$EV/rr02-open.ppm" || true
acc_dump > "$EV/rr02-dump.txt"
finish
client_stop rvmag
hc eval 'hl.monitor({ output = "NESTED-2", mode = "2560x1440@59.951", position = "2560x0", scale = 1 })' > /dev/null
sleep 1.0
cov=$(python3 -I - "$EV/rr02-open.ppm" "$EV/rr02-dump.txt" $geo <<'PY'
import re, sys
try:
    img, dump, ws, wx, wy, ww, wh = sys.argv[1], sys.argv[2], *map(int, sys.argv[3:8])
except (ValueError, IndexError):
    print("0 setup: rv-mag geometry '%s'" % " ".join(sys.argv[3:])); sys.exit()
mon = box = cur = None
for line in open(dump):
    m = re.match(r"monitor id=\d+ name=(\S+) pos=(-?\d+),(-?\d+) size=(\d+)x(\d+) scale=([\d.]+)", line)
    if m:
        cur = m.group(1)
        if cur == "NESTED-2": mon = m.groups()
        continue
    m = re.match(r"\s+drawn ws=(-?\d+) .*box=([-\d.]+),([-\d.]+),([-\d.]+),([-\d.]+)", line)
    if cur == "NESTED-2" and m and int(m.group(1)) == ws:
        box = tuple(float(v) for v in m.groups()[1:])
if not mon or not box:
    print("0 setup: no NESTED-2 tile of %d in the dump" % ws); sys.exit()
mx, my, mw, sc = int(mon[1]), int(mon[2]), float(mon[3]), float(mon[5])
S = box[2] / mw
# where the window must be in the screenshot (pixels of NESTED-2), then 3 px in from each edge
x0, y0 = (box[0] + (wx - mx) * S) * sc, (box[1] + (wy - my) * S) * sc
x1, y1 = x0 + ww * S * sc, y0 + wh * S * sc
data = open(img, "rb").read()
m = re.match(rb"P6\s+(\d+)\s+(\d+)\s+255\s", data)
if not m:
    print("0 setup: no screenshot"); sys.exit()
W, H, off = int(m.group(1)), int(m.group(2)), m.end()
def magenta(i): return data[i] >= 200 and data[i + 1] <= 70 and data[i + 2] >= 200
xa, ya, xb, yb = int(x0) + 3, int(y0) + 3, int(x1) - 3, int(y1) - 3
n = tot = 0
for y in range(max(ya, 0), min(yb, H)):
    for x in range(max(xa, 0), min(xb, W)):
        tot += 1; n += magenta(off + 3 * (y * W + x))
# the magenta pixels of the whole output, for the report: their bounding box
xs, ys = [], []
for q in re.finditer(rb"(?=[\xc8-\xff][\x00-\x46][\xc8-\xff])", data[off:]):
    if q.start() % 3 == 0:
        k = q.start() // 3; xs.append(k % W); ys.append(k // W)
bb = "%d,%d-%d,%d" % (min(xs), min(ys), max(xs), max(ys)) if xs else "none"
print("%.3f expected %d,%d-%d,%d (tile %s, S %.4f, scale %g); magenta pixels %d, at %s" % (n / max(tot, 1), x0, y0, x1, y1, ",".join("%.1f" % v for v in box), S, sc, len(xs), bb))
PY
)
acc_check RR-02 "$(awk -v c="${cov%% *}" 'BEGIN { exit !(c + 0 >= 0.6) }'; echo $?)" \
  "NESTED-2 at scale 2, rv-mag (ws x y w h: ${geo:-?}) floating on 22, overview OPEN: magenta in its expected place ${cov:-?} (want >= 0.6 of the box)"

# ---- LT-03: a reversal in the release's idle batch -------------------------------------------
base
t0=$(acc_now)
hc omaspaces open > /dev/null; acc_waitstate OPEN 3 > /dev/null
hc eval 'hl.dispatch(hl.dsp.reload_config()); hl.plugin.omaspaces.toggle()' > /dev/null 2>&1
sleep 1.0
st=$(acc_state)
held=$(inputf held); ours=$(inputf ours_in_stack); grab=$(inputf our_grab)
sleep 0.3
rev=$(acc_tl_since "$t0" | awk '$2 == "toggle" && /source=lua/ && /state=CLOSING/' | wc -l)
stale=$(acc_tl_since "$t0" | grep -c 'release=stale')
finish
clean=$(acc_clean)
if (( rev == 0 )); then
  acc_fail LT-03 "setup: the config.reloaded handler did not toggle while CLOSING (no reversal), so the case did not run"
else
  acc_check LT-03 "$([[ $st == OPEN && $held == 1 && $ours == 1 && $grab == 1 && $stale -ge 1 && $clean == clean ]]; echo $?)" \
    "reload_config and a toggle in one eval while OPEN: reversal from the reload's handler $rev; then state $st (want OPEN), held=$held ours_in_stack=$ours our_grab=$grab (want 1 1 1), stale releases dropped $stale; after the close: $clean"
fi

# ---- LT-01: a Lua reopen handler and an unload in CLOSING -------------------------------------
base
mark=$(acc_logmark); t0=$(acc_now)
hc eval 'RV = { reopen = false }; hl.on("omaspaces.toggled", function(open) if RV.reopen and not open then RV.reopen = false; hl.plugin.omaspaces.toggle() end end)' > /dev/null
acc_opt close_ms 1500
hc omaspaces open > /dev/null; acc_waitstate OPEN 3 > /dev/null
hc eval 'RV.reopen = true' > /dev/null
hc omaspaces close > /dev/null; sleep 0.2
s1=$(acc_state)
"$HS/unload-plugin.sh" > "$EV/unload.log" 2>&1; ul=$?
sleep 0.5
hc dispatch 'hl.dsp.focus({ workspace = 14 })' > /dev/null; sleep 0.4
caddr=$(acc_wait_class rv-a 2)
hc dispatch "hl.dsp.focus({ window = \"address:$caddr\" })" > /dev/null; sleep 0.3
read -r cx cy <<< "$(center_of rv-a)"
t1=$(acc_now)
kb a > /dev/null 2>&1
click "$cx" "$cy" > /dev/null 2>&1
sleep 0.5
ka=$(since "$EV/clog-a.log" "$t1" | grep -c ' key .*state=pressed')
kp=$(since "$EV/clog-a.log" "$t1" | grep -c ' button .*state=pressed')
dec=$(acc_tl_since "$t0" | grep -c 'declined=unloading')
reopened=$(acc_tl_since "$t0" | awk '$2 == "unload" { u = 1 } u && $2 == "input" && /take=1/' | wc -l)
reload_plugin || acc_error "the build did not load again after the unload (see $EV/reload-$copies.log)"
clean=$(acc_clean)
acc_check LT-01 "$([[ $s1 == CLOSING && $ul == 0 && $dec -ge 1 && $reopened == 0 && $ka -ge 1 && $kp -ge 1 && $clean == clean ]]; echo $?)" \
  "unloaded in $s1 (status $ul) with a handler that reopens on closed: toggles declined while unloading $dec, input taken after the unload began $reopened (want 0); then a key reached rv-a $ka time(s) and a click $kp; loaded again: $clean"

# ---- RR-03: a rotated output gets textures of its rotated size -------------------------------
base
hc eval 'hl.monitor({ output = "NESTED-3", mode = "2560x1440@59.951", position = "5120x0", scale = 1, transform = 1 })' > /dev/null
sleep 1.0
hc omaspaces open > /dev/null; acc_waitstate OPEN 3 > /dev/null
# The sources watch (every 3 s) sees the new size and requests the textures; polled up to 8 s.
for _ in $(seq 16); do
  tex=$(acc_dump | grep -a '^  texture ' | grep -o 'size=[0-9x]*' | sort | uniq -c | tr -s ' ' | tr '\n' ';')
  grep -q 'size=360x640' <<< "$tex" && break
  sleep 0.5
done
finish
hc eval 'hl.monitor({ output = "NESTED-3", mode = "2560x1440@59.951", position = "5120x0", scale = 1, transform = 0 })' > /dev/null
sleep 1.0
acc_check RR-03 "$(grep -q 'size=360x640' <<< "$tex"; echo $?)" \
  "NESTED-3 rotated (transform 1, 1440x2560): wallpaper textures by size: ${tex:-none} (want 360x640 among them, a quarter of the rotated size)"

# ---- RR-04: the software cursor over a LAST_MOMENT draw ---------------------------------------
# Hyprland's solitary-client path (an opaque fullscreen window, nothing above it) skips
# RENDER_POST_WINDOWS: the shell's top and overlay stand-ins of NESTED-3 go first.
base
for c in bar3 dock3 notify3; do client_stop "$c"; done
hc dispatch 'hl.dsp.focus({ workspace = 37 })' > /dev/null
hc eval 'hl.config({ cursor = { invisible = false, no_hardware_cursors = 1 } })' > /dev/null
move 6400 720 > /dev/null 2>&1; sleep 0.1; move 6403 720 > /dev/null 2>&1; sleep 0.4
m3=$(acc_monid NESTED-3)
r0=$(acc_field cursor_redraws "$(acc_dump | head -n1)")
t0=$(acc_now)
hc omaspaces open > /dev/null; acc_waitstate OPEN 3 > /dev/null
sleep 0.5
r1=$(acc_field cursor_redraws "$(acc_dump | head -n1)")
finish
sleep 0.3
lm=$(acc_tl_since "$t0" | awk -v m="mon=$m3" '$2 == "draw" && $3 == m && / stage=LAST_MOMENT /' | wc -l)
hc eval 'hl.config({ cursor = { invisible = true, no_hardware_cursors = 2 } })' > /dev/null
acc_check RR-04 "$([[ $lm -ge 1 && $((r1 - r0)) -ge 1 ]]; echo $?)" \
  "a fullscreen foot active on NESTED-3 with nothing above it, software cursors: draws at LAST_MOMENT there $lm; cursor recorded again over the overview $((r1 - r0)) time(s) by the dump read while open (want >= 1)"

# ---- RR-01: a mirror set while open draws nothing ---------------------------------------------
base
m1=$(acc_monid NESTED-1) m2=$(acc_monid NESTED-2)
hc omaspaces open > /dev/null; acc_waitstate OPEN 3 > /dev/null
hc eval 'hl.monitor({ output = "NESTED-2", mode = "2560x1440@59.951", position = "2560x0", scale = 1, mirror = "NESTED-1" })' > /dev/null
sleep 0.8
t0=$(acc_now)
sleep 1.0
t1=$(acc_now)
st=$(acc_state)
hc eval 'hl.monitor({ output = "NESTED-2", mode = "2560x1440@59.951", position = "2560x0", scale = 1 })' > /dev/null
sleep 1.0
finish
sleep 0.4
read -r dm dsrc <<< "$(acc_tl_since "$t0" "$t1" | awk -v a="mon=$m2" -v b="mon=$m1" '$2 == "draw" && $3 == a { m++ } $2 == "draw" && $3 == b { s++ } END { print m + 0, s + 0 }')"
acc_check RR-01 "$([[ $st == OPEN && $dm == 0 && $dsrc -ge 30 ]]; echo $?)" \
  "NESTED-2 mirroring NESTED-1 while open, over 1 s: draws on the mirror $dm (want 0), on the source $dsrc, state $st; unmirrored and closed: $(acc_state)"

# ---- IN-06: kill mode keeps its crosshair (last: Hyprland 0.57.2 leaves kill mode with
# setCursorFromName and never unsets its own override, so the crosshair string stays in the
# override controller after Escape, with or without the plugin) ---------------------------------
base
cur() { acc_field cursor_override "$(acc_dump | grep -a '^selection ')"; }
hc kill > /dev/null 2>&1; sleep 0.3
c0=$(cur)
hc omaspaces open > /dev/null; acc_waitstate OPEN 3 > /dev/null
c1=$(cur)
finish; sleep 0.3
c2=$(cur)
mark=$(acc_logmark)
kb Escape > /dev/null 2>&1; sleep 0.3
left=$(tail -n +$((mark + 1)) "$LOGS/hyprland.stdout.log" | grep -ac 'SetClickMode: DEFAULT')
acc_check IN-06 "$([[ $c0 == crosshair && $c2 == crosshair && $left -ge 1 ]]; echo $?)" \
  "cursor override: in kill mode $c0, while open $c1, after the close $c2 (want crosshair: kill mode is still armed); Escape then left kill mode: $left"

acc_health health
acc_done
