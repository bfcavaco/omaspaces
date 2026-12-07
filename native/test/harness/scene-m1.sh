#!/usr/bin/env bash
# Start a harness instance (3 outputs) with the M1 test scene:
#   NESTED-1  workspace 11: a translucent foot (alpha 0.6, blurred) tiled, a floating foot and the
#             popup/subsurface client (m1-popsub) floating with titlebars (titlebars.so), a
#             wallpaper on layer 0 and a moving "card" on the bottom layer (layer 1, at
#             1700,120 700x400); workspace 12: conflog (live frame counter)
#   NESTED-2  workspace 21: mpv testsrc2 at 60 fps over a wallpaper on layer 0
#   NESTED-3  workspace 31: a moving background layer (layer 0, live); 32: a fullscreen foot
# Generated wallpapers (one per workspace: numbered, white 16 px frame, coloured 200 px corner
# markers), a tokyo-night colors.toml, shell base-size 13 and workspace-backgrounds.json in the
# instance's XDG folders, so the plugin's textures and spacing match the desktop's. Ends with
# NESTED-1 focused on workspace 11 and the cursor invisible.
#   usage: [HARNESS_INSTANCE=name] [HARNESS_SCENE_EXTRA=/path/more.lua] scene-m1.sh
#     then load-plugin.sh, tests, stop.sh. HARNESS_SCENE_EXTRA: more Lua appended to scenes/m1.lua
set -euo pipefail
source "$(dirname "$(readlink -f "$0")")/lib.sh"
for t in magick fc-match foot mpv; do command -v "$t" > /dev/null || die "$t is needed"; done

# 1. XDG data of the instance (start.sh keeps xdg/).
WP="$XDGR/data/scene-wallpapers"
mkdir -p "$WP" "$XDGR/state/omarchy/current/theme" "$XDGR/config/omarchy"
font=$(fc-match -f '%{file}' 'sans:bold')
declare -A C=([11]="#3b4f8f" [12]="#6a3b8f" [13]="#8f3b5a" [14]="#8f6a3b" [15]="#3b8f6a"
              [21]="#2f6f6f" [22]="#6f2f2f" [23]="#2f2f6f" [24]="#5f6f2f" [25]="#6f4f2f"
              [31]="#204060" [32]="#604020" [33]="#406020" [34]="#602040" [35]="#206040" [0]="#404040")
wallpaper() {  # id label
  local f="$WP/wp-$1.png"
  [[ -f $f ]] && return 0
  magick -size 2560x1440 gradient:"${C[$1]}"-"#101018" \
    -fill none -stroke white -strokewidth 16 -draw "rectangle 8,8 2551,1431" -stroke none \
    -fill '#ff3030' -draw 'rectangle 0,0 199,199' -fill '#30ff30' -draw 'rectangle 2360,0 2559,199' \
    -fill '#3080ff' -draw 'rectangle 0,1240 199,1439' -fill '#ffff30' -draw 'rectangle 2360,1240 2559,1439' \
    -fill 'rgba(255,255,255,0.85)' -font "$font" -pointsize 480 -gravity center -annotate +0+0 "$2" "$f.tmp.png"
  mv -f "$f.tmp.png" "$f"
}
for id in 11 12 13 14 15 21 22 23 24 25 31 32 33 34 35; do wallpaper "$id" "$id" & done
wallpaper 0 DEF &
wait
for id in 11 21; do
  [[ -f $WP/wp-$id.bgra ]] || magick "$WP/wp-$id.png" -depth 8 "BGRA:$WP/wp-$id.bgra"
done
ln -sfn "$WP/wp-0.png" "$XDGR/state/omarchy/current/background"
printf 'background = "#1a1b26"\nforeground = "#a9b1d6"\ngreen = "#9ece6a"\n' > "$XDGR/state/omarchy/current/theme/colors.toml"
printf '[font]\nbase-size = 13\n' > "$XDGR/config/omarchy/shell.toml"
{ # 15, 24, 25 and 33-35 fall back to the general wallpaper (DEF)
  echo '{ "workspaces": {'
  sep=""
  for id in 11 12 13 14 21 22 23 31 32; do
    printf '%s  "%s": { "path": "%s", "monitor": "NESTED", "desktop": 1 }' "$sep" "$id" "$WP/wp-$id.png"
    sep=$',\n'
  done
  printf '\n} }\n'
} > "$XDGR/config/omarchy/workspace-backgrounds.json"
note "scene data in $XDGR (wallpapers in $WP)"

# 2. The nested instance with the scene's config (plus HARNESS_SCENE_EXTRA, more Lua for a test).
extra="$HARNESS_SRC/scenes/m1.lua"
if [[ -n ${HARNESS_SCENE_EXTRA:-} ]]; then
  [[ -r $HARNESS_SCENE_EXTRA ]] || die "HARNESS_SCENE_EXTRA '$HARNESS_SCENE_EXTRA' is not readable"
  mkdir -p "$H"
  cat "$extra" "$HARNESS_SCENE_EXTRA" > "$H/scene-m1.lua"
  extra="$H/scene-m1.lua"
fi
HARNESS_EXTRA="$extra" "$HARNESS_SRC/start.sh" 3

# 3. Tools (built outside the repository).
ensure_sceneclient
TOOLS=$("$HARNESS_SRC/../tools/build.sh" layerclient conflog)

# 4. Clients. The tiled foot first, so the floating ones stack above it.
run() { "$HARNESS_SRC/run-client.sh" "$@" > /dev/null; }
run wall1 "$TOOLS_BIN/sceneclient" wallpaper NESTED-1 "$WP/wp-11.bgra" 2560 1440
run wall2 "$TOOLS_BIN/sceneclient" wallpaper NESTED-2 "$WP/wp-21.bgra" 2560 1440
run bg3 "$TOOLS/layerclient" --layer background --output NESTED-3 --moving --color 2a5a4a --namespace scene-livebg
run card1 "$TOOLS/layerclient" --layer bottom --output NESTED-1 --box 1700,120,700,400 --moving --color e0af68 --namespace scene-card
# The terminals run "cat", never a shell: a test's keys must not reach a shell (Up and Return
# would recall and run commands from the user's history).
QUIET=(sh -c 'printf "%s\n" "$0"; exec cat > /dev/null')
run foot foot --app-id=harness-foot -o colors-dark.alpha=0.6 "${QUIET[@]}" harness-foot
sleep 0.4
run float foot --app-id=harness-float "${QUIET[@]}" harness-float
run popsub "$TOOLS_BIN/sceneclient" popsub
run hidden "$TOOLS/conflog" --app-id harness-hidden --log "$LOGS/conflog-hidden.log" --no-frame-log
run mpv mpv --no-config --wayland-app-id=harness-mpv --no-audio --loop-file=inf --hwdec=no 'av://lavfi:testsrc2=size=1280x720:rate=60'
run full foot --app-id=harness-full "${QUIET[@]}" harness-full

n=0
for _ in $(seq 100); do
  n=$(hctl -j clients | python3 -c 'import json,sys; print(len(json.load(sys.stdin)))')
  [[ $n -ge 6 ]] && break
  sleep 0.1
done
[[ $n -ge 6 ]] || die "only $n of 6 windows mapped (see $LOGS/client-*.log)"

# 5. Workspaces: the window rules switched NESTED-1 to 12 and NESTED-3 to 32.
hctl dispatch 'hl.dsp.focus({ workspace = 31 })' > /dev/null
hctl dispatch 'hl.dsp.focus({ workspace = 11 })' > /dev/null
sleep 0.3
hctl -j monitors | python3 -c 'import json,sys
for m in json.load(sys.stdin): print("  %s workspace %s%s" % (m["name"], m["activeWorkspace"]["id"], " (focused)" if m["focused"] else ""))'
hctl -j clients | python3 -c 'import json,sys
for c in json.load(sys.stdin): print("  %-15s ws %-3s at %-12s size %-12s %s" % (c["class"], c["workspace"]["id"], c["at"], c["size"], "floating" if c["floating"] else ("fullscreen" if c["fullscreen"] else "tiled")))'
note "scene m1 ready in instance '$INSTANCE'"
