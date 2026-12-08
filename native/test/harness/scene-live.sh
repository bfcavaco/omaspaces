#!/usr/bin/env bash
# Start a harness instance (3 outputs) with the live-like scene: scenes/live.lua (the user's
# monitors, workspaces, look and animation settings, read from the live session with read-only
# queries) plus scenes/standins.lua (the bind shapes). Workspaces and windows, as in the session:
#   NESTED-1  11 foot (translucent, tiled, active)   12 mpv testsrc2 60 fps, fullscreen
#             13 browser: pages/video.html playing
#   NESTED-2  22 browser --app   23 floating foot 1040x733   24 browser (active)
#             25 fullscreen foot   26 browser --app
#   NESTED-3  32 fullscreen conflog (logs/conflog-32.log)   33, 34 browser --app
#             35 browser (active, focused)   36 browser --app
#   special:minimized  a foot
# The shell's layers as layerclient stand-ins on every output, with the session's namespaces and
# boxes: omarchy-background (a per-workspace wallpaper that slides 300 ms on every switch, like
# bfcavaco.background), bfcavaco-omasense (bottom, 2560x1408 at y 16, three translucent blurred
# cards; input on the cards only), omarchy-bar (top, 35 px), omarchy-dock (top, 2560x250 at the
# bottom, a dock in the middle; input on the dock only) and omarchy-notifications (overlay,
# 640x1440 on the right edge, one notification card; input on the card only).
# The browser is Google Chrome (stand-in for Chromium and Electron, which are not installed), one
# process with an isolated profile and HOME under the instance's out/ folder.
# Generated data (wallpapers, the test video) is cached in ~/.cache/omaspaces-native/scene-live/
# and linked into the instance; the theme files go into the instance's XDG folders.
#   usage: [HARNESS_INSTANCE=name] [HARNESS_SCENE_EXTRA=/path/more.lua] scene-live.sh [--no-browser] [--no-mpv]
#     --no-browser   foot terminals (class live-web-<ws>) instead of the browser windows: faster
#     --no-mpv       a foot instead of mpv on 12
#     HARNESS_SCENE_EXTRA  more Lua, appended after the scene's own (rules for a test's clients)
#   then load-plugin.sh, tests, stop.sh. Ends with NESTED-3 focused on 35, 11 and 24 active on
#   the others, the cursor invisible and parked on NESTED-3.
set -euo pipefail
source "$(dirname "$(readlink -f "$0")")/lib.sh"

browser=1; mpv=1
for a in "$@"; do
  case "$a" in
    --no-browser) browser=0 ;;
    --no-mpv) mpv=0 ;;
    *) die "usage: scene-live.sh [--no-browser] [--no-mpv]" ;;
  esac
done
CHROME=/opt/google/chrome/google-chrome
for t in magick fc-match foot; do command -v "$t" > /dev/null || die "$t is needed"; done
(( mpv )) && { command -v mpv > /dev/null || die "mpv is needed (or --no-mpv)"; }
(( browser )) && { [[ -x $CHROME ]] && command -v ffmpeg > /dev/null || die "$CHROME and ffmpeg are needed (or --no-browser)"; }
[[ -z ${HARNESS_SCENE_EXTRA:-} || -r ${HARNESS_SCENE_EXTRA:-} ]] || die "HARNESS_SCENE_EXTRA '$HARNESS_SCENE_EXTRA' is not readable"

# 1. Generated data, shared by every instance (never in the repository).
CACHE="$HOME/.cache/omaspaces-native/scene-live"
mkdir -p "$CACHE"
font=$(fc-match -f '%{file}' 'sans:bold')
# Six detailed wallpapers (fractal clouds, a grid of thin lines, a big label): fine detail, so a
# texture of the wrong size shows. PNG for the plugin, the same pixels as raw BGRA for layerclient.
base_wallpaper() {  # n
  local png="$CACHE/base-$1.png" raw="$CACHE/base-$1.bgra"
  if [[ ! -f $png ]]; then
    magick -seed "$((1000 + $1))" -size 1280x720 plasma:fractal -resize 2560x1440\! -modulate 85,140 \
      -fill none -stroke 'rgba(255,255,255,0.55)' -strokewidth 2 \
      -draw "path 'M 0,160 L 2560,160 M 0,480 L 2560,480 M 0,800 L 2560,800 M 0,1120 L 2560,1120'" \
      -draw "path 'M 320,0 L 320,1440 M 960,0 L 960,1440 M 1600,0 L 1600,1440 M 2240,0 L 2240,1440'" \
      -stroke none -fill 'rgba(255,255,255,0.9)' -font "$font" -pointsize 360 -gravity center -annotate +0+0 "W$1" \
      -depth 8 "$png.tmp.png"
    mv -f "$png.tmp.png" "$png"
    rm -f "$raw"
  fi
  [[ -f $raw ]] || { magick "$png" -depth 8 "BGRA:$raw.tmp" && mv -f "$raw.tmp" "$raw"; }
}
for n in 0 1 2 3 4 5 6; do base_wallpaper "$n" & done
wait
for n in 0 1 2 3 4 5 6; do [[ -f $CACHE/base-$n.png && -f $CACHE/base-$n.bgra ]] || die "wallpaper $n was not generated"; done
if (( browser )) && [[ ! -s $CACHE/test.webm ]]; then
  ffmpeg -loglevel error -y -f lavfi -i testsrc2=size=1280x720:rate=60 -t 10 -c:v libvpx-vp9 -deadline realtime -cpu-used 8 \
    -b:v 2M -pix_fmt yuv420p "$CACHE/test.webm.tmp.webm" && mv -f "$CACHE/test.webm.tmp.webm" "$CACHE/test.webm"
fi

# 2. The instance's XDG data: wallpapers per workspace, theme, shell spacing (start.sh keeps xdg/).
WP="$XDGR/data/scene-live"
mkdir -p "$WP" "$XDGR/state/omarchy/current/theme" "$XDGR/config/omarchy"
wsbase() { echo $(( ($1 % 10 + $1 / 10) % 6 + 1 )); }  # neighbours always differ
IDS=(11 12 13 14 15 21 22 23 24 25 26 31 32 33 34 35 36)
for id in "${IDS[@]}"; do
  b=$(wsbase "$id")
  ln -sfn "$CACHE/base-$b.png" "$WP/wp-$id.png"
  ln -sfn "$CACHE/base-$b.bgra" "$WP/wp-$id.bgra"
done
ln -sfn "$CACHE/base-0.png" "$WP/wp-0.png"
ln -sfn "$CACHE/base-0.bgra" "$WP/wp-0.bgra"
ln -sfn "$CACHE/base-0.png" "$XDGR/state/omarchy/current/background"
printf 'background = "#1a1b26"\nforeground = "#a9b1d6"\ngreen = "#9ece6a"\n' > "$XDGR/state/omarchy/current/theme/colors.toml"
printf '[font]\nbase-size = 13\n' > "$XDGR/config/omarchy/shell.toml"
{
  echo '{ "workspaces": {'
  sep=""
  for id in "${IDS[@]}"; do
    printf '%s  "%s": { "path": "%s", "monitor": "NESTED", "desktop": 1 }' "$sep" "$id" "$CACHE/base-$(wsbase "$id").png"
    sep=$',\n'
  done
  printf '\n} }\n'
} > "$XDGR/config/omarchy/workspace-backgrounds.json"

# 3. The nested instance with the scene's config.
mkdir -p "$H"
extra="$H/scene-live.lua"
cat "$HARNESS_SRC/scenes/live.lua" "$HARNESS_SRC/scenes/standins.lua" > "$extra"
[[ -n ${HARNESS_SCENE_EXTRA:-} ]] && cat "$HARNESS_SCENE_EXTRA" >> "$extra"
HARNESS_EXTRA="$extra" "$HARNESS_SRC/start.sh" 3

# 4. Tools (built outside the repository).
TOOLS=$("$HARNESS_SRC/../tools/build.sh" layerclient conflog | tail -n1)
run() { "$HARNESS_SRC/run-client.sh" "$@" > /dev/null; }
nclients() { hctl -j clients | python3 -c 'import json,sys; print(len(json.load(sys.stdin)))'; }
wait_clients() {  # N [tenths]
  local n=0
  for _ in $(seq "${2:-150}"); do
    n=$(nclients)
    [[ $n -ge $1 ]] && return 0
    sleep 0.1
  done
  die "only $n of $1 windows mapped (see $LOGS/client-*.log)"
}

# 5. Layers, on every output.
for m in 1 2 3; do
  o=NESTED-$m
  run "bg$m" "$TOOLS/layerclient" --layer background --namespace omarchy-background --output "$o" \
    --workspaces "$WP" --slide-ms 300 --log "$LOGS/layer-bg$m.log"
  run "sense$m" "$TOOLS/layerclient" --layer bottom --namespace bfcavaco-omasense --output "$o" --box 0,16,2560,1408 \
    --rects 24,60,420,260:24,344,420,180:2116,60,420,200 --input-rects 24,60,420,260:24,344,420,180:2116,60,420,200 \
    --color 1a1b26b0 --log "$LOGS/layer-sense$m.log"
  run "bar$m" "$TOOLS/layerclient" --layer top --namespace omarchy-bar --output "$o" --edge top --thickness 35 --exclusive 0 \
    --color 1a1b26d9 --log "$LOGS/layer-bar$m.log"
  run "dock$m" "$TOOLS/layerclient" --layer top --namespace omarchy-dock --output "$o" --box 0,1190,2560,250 \
    --rects 980,166,600,72 --input-rects 980,166,600,72 --color 1a1b26cc --log "$LOGS/layer-dock$m.log"
  run "notify$m" "$TOOLS/layerclient" --layer overlay --namespace omarchy-notifications --output "$o" --box 1920,0,640,1440 \
    --rects 16,48,608,112 --input-rects 16,48,608,112 --color 24283bf2 --log "$LOGS/layer-notify$m.log"
done

# 6. Windows with fixed rules (live.lua), then the browser windows one at a time, each moved to
#    its workspace by address as soon as it maps (a browser's windows all share a class).
#    The terminals never run a shell: the tests type into focused windows, and keys such as Up
#    and Return in a shell would recall and run commands from the user's history. They run
#    "cat" (it reads the keys and drops them) or, on 11, a counter that changes every 10 ms.
QUIET=(sh -c 'printf "%s\n" "$0"; exec cat > /dev/null')
COUNTER=(sh -c 'i=0; while :; do printf "\r%010d" "$i"; i=$((i + 1)); sleep 0.01; done')
run term11 foot --app-id=live-term-11 "${COUNTER[@]}"
if (( mpv )); then
  run mpv12 mpv --no-config --wayland-app-id=live-mpv-12 --no-audio --loop-file=inf --hwdec=no --fs \
    --input-ipc-server="$OUT/mpv12.sock" 'av://lavfi:testsrc2=size=1280x720:rate=60'
else
  run mpv12 foot --app-id=live-mpv-12 "${QUIET[@]}" live-mpv-12
fi
run float23 foot --app-id=live-float-23 "${QUIET[@]}" live-float-23
run full25 foot --app-id=live-full-25 "${QUIET[@]}" live-full-25
run conflog32 "$TOOLS/conflog" --app-id live-conflog-32 --log "$LOGS/conflog-32.log" --no-frame-log
run min foot --app-id=live-min "${QUIET[@]}" live-min
wait_clients 6

addresses() { hctl -j clients | python3 -c 'import json,sys
for c in json.load(sys.stdin): print(c["address"])' | sort; }
place() {  # ws name CMD... : start a window and move it to ws when it maps
  local ws=$1 name=$2; shift 2
  local before after new=""
  before=$(addresses)
  run "$name" "$@"
  for _ in $(seq 200); do
    after=$(addresses)
    new=$(comm -13 <(echo "$before") <(echo "$after") | head -n1)
    [[ -n $new ]] && break
    sleep 0.1
  done
  [[ -n $new ]] || die "window $name did not map (see $LOGS/client-$name.log)"
  hctl dispatch "hl.dsp.window.move({ workspace = \"$ws\", follow = false, window = \"address:$new\" })" > /dev/null
}
if (( browser )); then
  CH="$OUT/chrome-home"
  mkdir -p "$CH/.config" "$CH/.local/share" "$CH/.cache" "$CH/.local/state"
  chrome() {  # ws name URL-or---app=URL
    place "$1" "$2" env HOME="$CH" XDG_CONFIG_HOME="$CH/.config" XDG_DATA_HOME="$CH/.local/share" XDG_CACHE_HOME="$CH/.cache" \
      XDG_STATE_HOME="$CH/.local/state" "$CHROME" --user-data-dir="$OUT/chrome-profile" --ozone-platform=wayland \
      --password-store=basic --no-first-run --no-default-browser-check --disable-sync --disable-background-networking \
      --disable-component-update --disable-default-apps --disable-extensions --mute-audio \
      --autoplay-policy=no-user-gesture-required --enable-logging=stderr --v=0 --new-window "$3"
  }
  P="file://$(readlink -f "$HARNESS_SRC/../pages")"
  chrome 13 chrome "$P/video.html?src=file://$CACHE/test.webm&layout=split&log=0.1&resume=50&tag=w13"
  chrome 24 web24 "$P/app.html?name=Browser%2024&hue=210&tag=w24"
  chrome 35 web35 "$P/app.html?name=Browser%2035&hue=30&tag=w35"
  hue=0
  for ws in 22 26 33 34 36; do
    hue=$(( hue + 60 ))
    chrome "$ws" "app$ws" "--app=$P/app.html?name=App%20$ws&hue=$hue&tag=a$ws"
  done
else
  for ws in 13 22 24 26 33 34 35 36; do run "web$ws" foot --app-id="live-web-$ws" "${QUIET[@]}" "live-web-$ws"; done
  wait_clients 14
fi

# 7. Active workspaces as in the session: 11, 24 and 35 (focused); cursor parked on NESTED-3.
sleep 0.5
hctl dispatch 'hl.dsp.focus({ workspace = 11 })' > /dev/null
hctl dispatch 'hl.dsp.focus({ workspace = 24 })' > /dev/null
hctl dispatch 'hl.dsp.focus({ workspace = 35 })' > /dev/null
sleep 0.6
hctl -j monitors | python3 -c 'import json,sys
for m in json.load(sys.stdin): print("  %s workspace %s%s" % (m["name"], m["activeWorkspace"]["id"], " (focused)" if m["focused"] else ""))'
hctl -j clients | python3 -c 'import json,sys
for c in sorted(json.load(sys.stdin), key=lambda c: str(c["workspace"].get("name"))):
    print("  %-28s ws %-18s at %-12s size %-12s %s" % (c["class"][:28], c["workspace"].get("name"), c["at"], c["size"],
          "floating" if c["floating"] else ("fullscreen" if c["fullscreen"] else "tiled")))'
note "scene live ready in instance '$INSTANCE'"
