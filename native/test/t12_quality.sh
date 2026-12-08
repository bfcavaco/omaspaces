#!/usr/bin/env bash
# T12 tile pictures (design M2, §7.7): the quality, freshness, look and lifetime of the tiles'
# pictures, against the direct path (tile_pictures = 0) in the same instance.
#
# Scene live-light plus: foot terminals showing source text on 13, 33 and 36 (text tiles), a red
# mpv with a no_screen_share rule on 34 (hidden), a translucent floating foot touching the right
# and bottom edges on 22. Clients are frozen (SIGSTOP) for the picture checks, except the
# background layers; the cursor is hidden. References: every workspace shot at full size with the
# overview closed. The ideal of a tile is its reference downscaled with EWA (Robidoux), dimmed as
# the tile is (grey), and per pixel the nearer of "as is" (windows) and "10 % toward the theme
# background" (the 0.9 wallpaper): the dual ideal. PSNR over the tile with a 12 px inset.
# Checks:
#   quality-text   text tiles (13, 33, 36) with pictures: >= 37 dB each (the direct path, M1,
#                  measured 26-33 dB)
#   quality-all    every tile with pictures >= its direct-path value - 0.5 dB
#   open-rest      with pictures: the shot at OPEN, the shot 1.5 s later and the shot after a close
#                  and a reopen are the same picture per tile (>= 60 dB): no stale picture, no jump
#   frost          the card boxes of the text tiles (Omasense stand-ins, blurred by the scene's
#                  layer rule) with pictures vs the ideal: >= 30 dB and no worse than the direct
#                  path's unfrosted cards; outside the cards the tile is not frosted (the tile's
#                  PSNR outside the card boxes >= 35 dB)
#   noscreenshare  grim (monitor screencopy) of the open overview: the hidden no_screen_share
#                  window's tile (34) has <= 16 red pixels, on both paths (57f6883e9865: 32975)
#   zoom-exact     Right then Left (the selection away and back): every tile is the same picture
#                  as before (>= 60 dB)
#   zoom-picture   a tile zoomed to 1.09 at rest is its z = 1 picture magnified (>= 33 dB against
#                  the z = 1 crop scaled by 1.09); the direct path's value is reported (RELATIVE)
#   stale-closed   a terminal on hidden 13 closed while the overview is closed, reopened within
#                  keep_ms: the shot at OPEN shows 13 without it (nearer the new reference than the
#                  old one by >= 3 dB), and the opening's first frames render every picture again
#   stale-open     a window opened on hidden 12 while the overview is open shows in its tile within
#                  300 ms (the tile changes by more than 3 dB and its render is in the timing log)
#   renumber       Shift+Left on 33 (M3a: 33 and 32 renamed): each tile shows the content of the
#                  workspace now at its id (each crop nearer its new ideal than the other by >= 3 dB)
#   memory         the dump's picture bytes stay under 160 MB with every board open; after a close
#                  and keep_ms (4 s) plus the expiry timer (5 s), no picture is left
#   fails          the dump's fails = 0 and mip_fails = 0
#   usage: t12_quality.sh PLUGIN.so [--quick|--full]
set -uo pipefail
source "$(dirname "$(readlink -f "$0")")/lib/acc.sh"
acc_init T12 "$@"

extra=$(acc_extra t12 <<'LUA'
-- T12: text terminals, a hidden no_screen_share window, a translucent edge window.
hl.window_rule({ name = "t12-text13", match = { class = "^t12-text13$" }, workspace = "13" })
hl.window_rule({ name = "t12-text33", match = { class = "^t12-text33$" }, workspace = "33" })
hl.window_rule({ name = "t12-text36", match = { class = "^t12-text36$" }, workspace = "36" })
hl.window_rule({ name = "t12-late12", match = { class = "^t12-late12$" }, workspace = "12 silent" })
hl.window_rule({ name = "t12-secret", match = { class = "^t12-secret$" }, workspace = "34", no_screen_share = true })
hl.window_rule({ name = "t12-edge", match = { class = "^t12-edge$" }, workspace = "22", float = true, size = { 700, 500 }, move = { 1860, 940 } })
LUA
)
acc_scene live-light "$extra"
TEXT="$ACC_NATIVE/src/render.cpp"
for ws in 13 33 36; do
  client "t12-text$ws" foot --app-id="t12-text$ws" -o colors.background=1e1e2e sh -c "cat '$TEXT'; exec sleep 100000"
done
client t12-secret mpv --no-config --wayland-app-id=t12-secret --no-audio --loop-file=inf --hwdec=no 'av://lavfi:color=c=red:s=640x480:r=30'
client t12-edge foot --app-id=t12-edge -o colors.background=00a0ff -o colors.alpha=0.8 sh -c 'cat /etc/os-release; exec sleep 100000'
for c in t12-text13 t12-text33 t12-text36 t12-secret t12-edge; do [[ -n $(acc_wait_class "$c" 10) ]] || acc_error "$c did not map"; done
hc dispatch 'hl.dsp.focus({ workspace = 35 })' > /dev/null; sleep 0.6
move 6400 8 > /dev/null 2>&1
acc_load --opt tile_pictures_keep_ms=30000
hc eval 'hl.config({ cursor = { invisible = true } })' > /dev/null
key() { "$HS/input.sh" key "$@" > /dev/null 2>&1; }
open_() { key -M alt -k Up -m alt; [[ $(acc_waitstate OPEN 3) == OPEN ]]; }
close_() { key -k Escape; acc_waitstate CLOSED 3 > /dev/null; sleep 0.4; }
key -M shift -m shift
sleep 0.5
ACC_FREEZE_EXCEPT="bg1 bg2 bg3" acc_freeze

PY="$EV/t12.py"
cat > "$PY" <<'PY'
# t12.py CMD ...: tile crops and their scores (ImageMagick; no numpy on this machine).
import sys, os, re, json, math, subprocess
BG = '#1a1b26'
def sh(*a):
    return subprocess.run([str(x) for x in a], capture_output=True, text=True, check=True).stdout
def tiles(dump):
    out, mon, pos = {}, None, (0, 0)
    for l in open(dump):
        m = re.match(r'monitor id=\d+ name=(\S+) pos=(-?\d+),(-?\d+)', l)
        if m:
            mon, pos = m.group(1), (int(m.group(2)), int(m.group(3)))
            continue
        m = re.search(r'drawn ws=(\d+) big=(\d) box=([-\d.]+),([-\d.]+),([-\d.]+),([-\d.]+) r=[\d.]+ shadow=[\d.]+ frame=[\d.]+ grey=([\d.]+)', l)
        if m:
            x, y, w, h = (float(v) for v in m.groups()[2:6])
            out[int(m.group(1))] = dict(mon=mon, X=round(pos[0] + x), Y=round(pos[1] + y), W=round(w), H=round(h), grey=float(m.group(7)), big=int(m.group(2)))
    return out
def psnr(a, b, mask=None):
    d = f'{TMP}/d.png'
    sh('magick', a, b, '-compose', 'difference', '-composite', '-colorspace', 'sRGB', d)
    if mask:
        sh('magick', d, mask, '-compose', 'multiply', '-composite', d)
        frac = float(sh('magick', mask, '-format', '%[fx:mean]', 'info:'))
        if frac <= 0:
            return 99.0
    mse = float(sh('magick', d, '-evaluate', 'pow', '2', '-format', '%[fx:mean]', 'info:'))
    if mask:
        mse /= frac
    return 99.0 if mse <= 1e-12 else 10 * math.log10(1 / mse)
def crop(shot, t, out, inset=12, scale=None):
    W, H = t['W'], t['H']
    sh('magick', shot, '-crop', f"{W}x{H}+{t['X']}+{t['Y']}", '+repage', '-crop', f'{W-2*inset}x{H-2*inset}+{inset}+{inset}', '+repage', out)
    return out
def ideal(ref, t, out, inset=12):
    W, H, g = t['W'], t['H'], 45 * t['grey']
    a, b = out + '.a.png', out + '.b.png'
    sh('magick', ref, '-filter', 'Robidoux', '-distort', 'Resize', f'{W}x{H}!', '-fill', BG, '-colorize', f'{g}%', '-crop', f'{W-2*inset}x{H-2*inset}+{inset}+{inset}', '+repage', a)
    sh('magick', ref, '-fill', BG, '-colorize', '10%', '-filter', 'Robidoux', '-distort', 'Resize', f'{W}x{H}!', '-fill', BG, '-colorize', f'{g}%', '-crop', f'{W-2*inset}x{H-2*inset}+{inset}+{inset}', '+repage', b)
    return a, b
def dual(tile, ia, ib, mask=None):
    da, db, dm = f'{TMP}/da.png', f'{TMP}/db.png', f'{TMP}/dm.png'
    sh('magick', tile, ia, '-compose', 'difference', '-composite', da)
    sh('magick', tile, ib, '-compose', 'difference', '-composite', db)
    sh('magick', da, db, '-compose', 'darken', '-composite', dm)
    blk = f'{TMP}/blk.png'
    sh('magick', dm, '-fill', 'black', '-colorize', '100%', blk)
    return psnr(dm, blk, mask)
# card boxes of the Omasense stand-in in a tile (layer at y 16; rects relative to it)
CARDS = [(24, 60, 420, 260), (24, 344, 420, 180), (2116, 60, 420, 200)]
def cardmask(t, out, inset=12, inside=True):
    W, H = t['W'], t['H']; s = W / 2560
    draws = []
    for (x, y, w, h) in CARDS:
        x0, y0 = x * s - inset, (y + 16) * s - inset
        draws += ['-draw', f'rectangle {x0+2:.0f},{y0+2:.0f} {x0+w*s-3:.0f},{y0+h*s-3:.0f}']
    sh('magick', '-size', f'{W-2*inset}x{H-2*inset}', 'xc:' + ('black' if inside else 'white'), '-fill', 'white' if inside else 'black', *draws, out)
    return out
cmd = sys.argv[1]
TMP = os.environ.get('T12_TMP', '/tmp')
os.makedirs(TMP, exist_ok=True)
if cmd == 'quality':   # quality DUMP REFDIR SHOT... -> json {ws: {shotname: psnr, card:, outside:}}
    dump, refdir, shots = sys.argv[2], sys.argv[3], sys.argv[4:]
    res = {}
    for ws, t in tiles(dump).items():
        ref = f'{refdir}/{ws}.ppm'
        if not os.path.exists(ref) or t['big']:
            continue
        ia, ib = ideal(ref, t, f'{TMP}/i{ws}')
        r = {}
        for shot in shots:
            c = crop(shot, t, f'{TMP}/c{ws}-{os.path.basename(shot)}.png')
            r[os.path.basename(shot)] = dual(c, ia, ib)
        c = f'{TMP}/c{ws}-{os.path.basename(shots[0])}.png'
        r['card'] = dual(c, ia, ib, cardmask(t, f'{TMP}/mi{ws}.png'))
        r['outside'] = dual(c, ia, ib, cardmask(t, f'{TMP}/mo{ws}.png', inside=False))
        for shot in shots[1:]:
            r['vs_' + os.path.basename(shot)] = psnr(c, f'{TMP}/c{ws}-{os.path.basename(shot)}.png')
        res[ws] = r
    print(json.dumps(res))
elif cmd == 'red':     # red DUMP SHOT WS -> red pixel count in the tile
    t = tiles(sys.argv[2])[int(sys.argv[4])]
    c = crop(sys.argv[3], t, f'{TMP}/red.png', inset=0)
    print(sh('magick', c, '-fx', 'r>0.8 && g<0.25 && b<0.25 ? 1 : 0', '-format', '%[fx:round(mean*w*h)]', 'info:').strip())
elif cmd == 'same':    # same DUMP A B -> min psnr over the tiles between two shots of one layout
    worst = 99.0
    for ws, t in tiles(sys.argv[2]).items():
        a = crop(sys.argv[3], t, f'{TMP}/sa.png'); b = crop(sys.argv[4], t, f'{TMP}/sb.png')
        worst = min(worst, psnr(a, b))
    print(f'{worst:.2f}')
elif cmd == 'zoom':    # zoom DUMP1 SHOT1 DUMPZ SHOTZ WS -> psnr of the zoomed tile vs the z=1 crop scaled
    t1, tz = tiles(sys.argv[2])[int(sys.argv[6])], tiles(sys.argv[4])[int(sys.argv[6])]
    a = crop(sys.argv[3], t1, f'{TMP}/z1.png', inset=0)
    sh('magick', a, '-filter', 'Robidoux', '-distort', 'Resize', f"{tz['W']}x{tz['H']}!", f'{TMP}/z1s.png')
    b = crop(sys.argv[5], tz, f'{TMP}/zz.png', inset=0)
    i = 16
    sh('magick', f'{TMP}/z1s.png', '-crop', f"{tz['W']-2*i}x{tz['H']-2*i}+{i}+{i}", '+repage', f'{TMP}/z1c.png')
    sh('magick', b, '-crop', f"{tz['W']-2*i}x{tz['H']-2*i}+{i}+{i}", '+repage', f'{TMP}/zzc.png')
    print(f"{psnr(f'{TMP}/z1c.png', f'{TMP}/zzc.png'):.2f}")
elif cmd == 'pair':    # pair DUMP SHOT REF WS -> dual-ideal psnr of one tile against one reference
    t = tiles(sys.argv[2])[int(sys.argv[5])]
    ia, ib = ideal(sys.argv[4], t, f'{TMP}/p')
    print(f"{dual(crop(sys.argv[3], t, f'{TMP}/pc.png'), ia, ib):.2f}")
PY
export T12_TMP="$EV/tmp"
t12() { python3 -I "$PY" "$@"; }

# ---- references ----------------------------------------------------------------------------------
mkdir -p "$EV/ref" "$EV/ref2"
orig=$(acc_active | tr ' ' '\n' | sed 's/^\*//' | grep : | tac)
boards=$(acc_dump | awk '/^monitor id=/{for(i=1;i<=NF;i++) if($i ~ /^name=/) m=substr($i,6)} /^  tile index=/{for(i=1;i<=NF;i++){if($i ~ /^ws=/) w=substr($i,4); if($i ~ /^exists=/) e=substr($i,8)} if(e==1) print m":"w}')
refshot() {  # DIR: every workspace at full size
  local mw
  for mw in $boards; do
    hc dispatch "hl.dsp.focus({ workspace = ${mw#*:} })" > /dev/null; sleep 0.6
    acc_shot "${mw%%:*}" "$1/${mw#*:}.ppm"
  done
  for mw in $orig; do hc dispatch "hl.dsp.focus({ workspace = ${mw#*:} })" > /dev/null; sleep 0.4; done
  sleep 0.4
}
refshot "$EV/ref"
acc_log "boards: $(tr '\n' ' ' <<< "$boards")"

# ---- quality, open/rest/reopen, frost, noScreenShare: direct path, then pictures ------------------
for cfg in 0 1; do
  d="$EV/cfg$cfg"; mkdir -p "$d"
  acc_opt tile_pictures $cfg; sleep 0.3
  open_ || acc_error "no OPEN (cfg $cfg)"
  acc_shot all "$d/open.ppm"
  sleep 1.5
  acc_shot all "$d/rest.ppm"; acc_dump > "$d/dump.txt"
  close_
  open_ || acc_error "no OPEN at the reopen (cfg $cfg)"
  acc_shot all "$d/reopen.ppm"
  close_
  t12 quality "$d/dump.txt" "$EV/ref" "$d/rest.ppm" "$d/open.ppm" "$d/reopen.ppm" > "$d/q.json" || acc_error "t12.py quality failed (cfg $cfg)"
  t12 red "$d/dump.txt" "$d/rest.ppm" 34 > "$d/red.txt" 2>/dev/null || echo -1 > "$d/red.txt"
done
python3 -I - "$EV/cfg0/q.json" "$EV/cfg1/q.json" > "$EV/quality.txt" <<'PYQ'
import json, sys
a, b = json.load(open(sys.argv[1])), json.load(open(sys.argv[2]))
for ws in sorted(b, key=int):
    if ws not in a: continue
    print(ws, f"{a[ws]['rest.ppm']:.2f}", f"{b[ws]['rest.ppm']:.2f}", f"{a[ws]['card']:.2f}", f"{b[ws]['card']:.2f}", f"{b[ws]['outside']:.2f}",
          f"{b[ws]['vs_open.ppm']:.2f}", f"{b[ws]['vs_reopen.ppm']:.2f}")
PYQ
cp "$EV/quality.txt" "$EV/quality.tsv"
acc_log "per tile: ws direct pictures card_direct card_pictures outside_pictures open_vs_rest reopen_vs_rest: $(tr '\n' ';' < "$EV/quality.txt")"
qt=$(awk '$1==13||$1==33||$1==36 {printf "%s:%s->%s ", $1, $2, $3; if ($3 < 37) bad=1} END {exit bad}' "$EV/quality.txt"); r=$?
acc_check quality-text "$r" "text tiles direct->pictures dB: $qt(want >= 37)"
qa=$(awk '{ if ($3 < $2 - 0.5) { printf "%s:%s->%s ", $1, $2, $3; bad=1 } n++ } END { if (!n) bad=1; exit bad }' "$EV/quality.txt"); r=$?
acc_check quality-all "$r" "every tile with pictures >= its direct value - 0.5 dB${qa:+; worse: $qa}"
orr=$(awk '{ if ($7 < 60 || $8 < 60) { printf "%s:%s/%s ", $1, $7, $8; bad=1 } } END { exit bad }' "$EV/quality.txt"); r=$?
acc_check open-rest "$r" "with pictures, every tile's OPEN and reopen shots equal its rest shot (>= 60 dB)${orr:+; differ: $orr}"
fr=$(awk '$1==13||$1==33||$1==36 { printf "%s:card %s->%s out %s ", $1, $4, $5, $6; if ($5 < 30 || $5 < $4 || $6 < 35) bad=1 } END { exit bad }' "$EV/quality.txt"); r=$?
acc_check frost "$r" "text tiles, cards direct->pictures and outside the cards: $fr(want cards >= 30 dB and >= direct, outside >= 35)"
r0=$(cat "$EV/cfg0/red.txt") r1=$(cat "$EV/cfg1/red.txt")
acc_check noscreenshare "$([[ $r0 =~ ^[0-9]+$ && $r1 =~ ^[0-9]+$ && $r0 -le 16 && $r1 -le 16 ]]; echo $?)" "red pixels of the no_screen_share window in tile 34 (grim): direct $r0, pictures $r1 (want <= 16; 57f6883e9865: 32975)"

# ---- zoom: the selection away and back; a zoomed tile at rest -------------------------------------
acc_opt tile_pictures 1; sleep 0.3
zd="$EV/zoom"; mkdir -p "$zd"
for cfg in 1 0; do
  acc_opt tile_pictures $cfg; sleep 0.3
  open_ || acc_error "no OPEN (zoom)"
  sleep 1.0; acc_shot all "$zd/before$cfg.ppm"; acc_dump > "$zd/before$cfg.txt"
  key -k Left; sleep 0.8; acc_shot all "$zd/zoomed$cfg.ppm"; acc_dump > "$zd/zoomed$cfg.txt"
  key -k Right; sleep 0.8; acc_shot all "$zd/after$cfg.ppm"
  close_
done
sel=$(sed -n 's/^selection mon=[0-9]* ws=\([0-9]*\).*/\1/p' "$zd/zoomed1.txt")
ze=$(t12 same "$zd/before1.txt" "$zd/before1.ppm" "$zd/after1.ppm")
acc_check zoom-exact "$(awk -v v="$ze" 'BEGIN{exit !(v >= 60)}'; echo $?)" "Left then Right: the worst tile vs before ${ze} dB (want >= 60)"
z1=$(t12 zoom "$zd/before1.txt" "$zd/before1.ppm" "$zd/zoomed1.txt" "$zd/zoomed1.ppm" "$sel" 2>/dev/null || echo 0)
z0=$(t12 zoom "$zd/before0.txt" "$zd/before0.ppm" "$zd/zoomed0.txt" "$zd/zoomed0.ppm" "$sel" 2>/dev/null || echo 0)
acc_check zoom-picture "$(awk -v v="$z1" 'BEGIN{exit !(v >= 33)}'; echo $?)" "tile $sel zoomed at rest vs its z = 1 crop magnified: pictures $z1 dB (want >= 33)"
acc_rel zoom-direct "the same on the direct path: $z0 dB"

# ---- stale pictures --------------------------------------------------------------------------------
acc_opt tile_pictures 1; sleep 0.3
sd="$EV/stale"; mkdir -p "$sd"
open_ || acc_error "no OPEN (stale)"; sleep 1.0; close_
acc_thaw; client_stop t12-text13; sleep 0.5; ACC_FREEZE_EXCEPT="bg1 bg2 bg3" acc_freeze
hc dispatch 'hl.dsp.focus({ workspace = 13 })' > /dev/null; sleep 0.6; acc_shot NESTED-1 "$sd/13.ppm"
for mw in $orig; do hc dispatch "hl.dsp.focus({ workspace = ${mw#*:} })" > /dev/null; sleep 0.4; done
sleep 0.4
t0=$(acc_now)
open_ || acc_error "no OPEN (stale reopen)"
acc_shot all "$sd/open.ppm"; acc_dump > "$sd/dump.txt"
pn=$(t12 pair "$sd/dump.txt" "$sd/open.ppm" "$sd/13.ppm" 13); po=$(t12 pair "$sd/dump.txt" "$sd/open.ppm" "$EV/ref/13.ppm" 13)
# the opening's first OPENING draw of NESTED-1: every picture of its board rendered before it
m1=$(acc_monid NESTED-1)
# (a draw line is written when the frame's elements are collected; the renders follow at pass time)
fr=$(acc_tl_since "$t0" | awk -v m="$m1" '
  / state / && /to=OPENING/ { on=1 }
  on && / draw / && $0 ~ "mon=" m " " { if (d++) { print n+0; exit } }
  on && d && / tilefb / && /render/ && $0 ~ "mon=" m " " { n++ }')
nb=$(awk '/^monitor id=.* name=NESTED-1 /{f=1;next} /^monitor id=/{f=0} f && /^  tile index=/ && /exists=1/' "$sd/dump.txt" | wc -l)
acc_check stale-closed "$(awk -v a="$pn" -v b="$po" -v f="${fr:-0}" -v n="$nb" 'BEGIN{exit !(a >= b + 3 && f >= n - 1)}'; echo $?)" \
  "tile 13 at OPEN vs the new reference $pn dB, vs the old one $po dB (want >= 3 dB nearer the new); pictures rendered before the first OPENING draw of NESTED-1: ${fr:-0} of $nb tiles"
sleep 0.8
acc_dump > "$sd/dump12.txt"
t1=$(acc_now)
client t12-late12 foot --app-id=t12-late12 -o colors.background=ff00ff sh -c 'exec sleep 100000'
for _ in $(seq 40); do [[ -n $(hc -j clients | grep -o '"class": "t12-late12"') ]] && break; sleep 0.05; done
sleep 0.3
acc_shot all "$sd/after12.ppm"
ch=$(t12 pair "$sd/dump12.txt" "$sd/after12.ppm" "$EV/ref/12.ppm" 12 2>/dev/null || echo 99)
rl=$(acc_tl_since "$t1" | grep -c ' tilefb .*render .*ws=12 ')
acc_check stale-open "$(awk -v c="$ch" -v r="$rl" 'BEGIN{exit !(c < 30 && r >= 1)}'; echo $?)" \
  "a window opened on hidden 12 while open: tile 12 vs its old reference $ch dB 0.3 s later (want < 30: changed), $rl picture renders of 12"
close_

# ---- renumber (M3a) --------------------------------------------------------------------------------
rd="$EV/renumber"; mkdir -p "$rd"
open_ || acc_error "no OPEN (renumber)"; sleep 0.6
read -r cx cy <<< "$(acc_tile_center NESTED-3 33)"
move "$cx" "$cy"; sleep 0.5                             # the pointer selects 33
kb shift+left > /dev/null 2>&1; sleep 1.2              # 33 <-> 32
acc_shot all "$rd/after.ppm"; acc_dump > "$rd/dump.txt"
a32=$(t12 pair "$rd/dump.txt" "$rd/after.ppm" "$EV/ref/33.ppm" 32); b32=$(t12 pair "$rd/dump.txt" "$rd/after.ppm" "$EV/ref/32.ppm" 32)
a33=$(t12 pair "$rd/dump.txt" "$rd/after.ppm" "$EV/ref/32.ppm" 33); b33=$(t12 pair "$rd/dump.txt" "$rd/after.ppm" "$EV/ref/33.ppm" 33)
acc_check renumber "$(awk -v a="$a32" -v b="$b32" -v c="$a33" -v d="$b33" 'BEGIN{exit !(a >= b + 3 && c >= d + 3)}'; echo $?)" \
  "after Shift+Left on 33: tile 32 vs old 33's content $a32 dB (vs old 32's $b32), tile 33 vs old 32's $a33 dB (vs old 33's $b33)"
kb shift+right > /dev/null 2>&1; sleep 1.0             # back
close_

# ---- memory and expiry -----------------------------------------------------------------------------
open_ || acc_error "no OPEN (memory)"; sleep 1.0
mem=$(acc_dump | grep '^tilefb '); echo "$mem" > "$EV/memory-open.txt"
by=$(acc_field bytes "$mem"); fb=$(acc_field fbs "$mem")
acc_opt tile_pictures_keep_ms 4000
close_
sleep 10
mem2=$(acc_dump | grep '^tilefb '); echo "$mem2" > "$EV/memory-closed.txt"
acc_check memory "$([[ ${by:-0} -lt 167772160 && ${fb:-0} -gt 0 && $(acc_field fbs "$mem2") == 0 ]]; echo $?)" \
  "open: $fb pictures, $(( ${by:-0} / 1048576 )) MB (want < 160); 10 s after the close with keep_ms 4000: $(acc_field fbs "$mem2") pictures (want 0)"
acc_check fails "$([[ $(acc_field fails "$mem2") == 0 && $(acc_field mip_fails "$mem2") == 0 ]]; echo $?)" \
  "fails=$(acc_field fails "$mem2") mip_fails=$(acc_field mip_fails "$mem2") renders=$(acc_field renders "$mem2") snapshots=$(acc_field snapshots "$mem2") frosts_made=$(acc_field frosts_made "$mem2")"

acc_thaw
acc_health health
acc_done
