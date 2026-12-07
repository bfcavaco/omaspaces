# Omaspaces native

A Hyprland 0.57.2 plugin (C++) that draws the Omaspaces workspace overview inside
the compositor, in place of the QML overlay of the Omarchy shell plugin in the
folder above. The windows in the tiles are Hyprland's own live surfaces, drawn
scaled into each tile during the normal render pass: they stay live (videos keep
playing, hidden workspaces included, while the overview is open), there are no
screenshots to wait for, and the zoom is a pure function of time anchored to the
key press, so a quick double Alt+Up leaves nothing behind.

Status: **M1 behaviour (stage 2)**, tested in the nested harness. Stage 1: live
mosaic on every monitor, time-anchored zoom with reversals, scrim with blur,
wallpaper textures, live layers, shadows, the active frame, culling, the
drawn-or-cancel watchdog. Stage 2:

- liveness (`src/live.cpp`): the hidden workspaces of every board are woken at the
  toggle and get frame callbacks once per refresh at their monitor's RENDER_POST
  while OPENING/OPEN (never the visible ones); Hyprland's suspension is re-asserted
  away after workspace and window events (and at every key, before the binds run)
  and handed back at CLOSED. Measured: mpv, foot, Chrome and conflog in hidden
  tiles at 60 fps, Chrome's first frame within a refresh of the key;
- input (`src/input.cpp`): a seat key handler (binds keep working; only unbound
  presses reach the overview; keysyms through the keyboard's own xkb state; key
  repeat), an empty pointer grab, hover after 2 px, click to commit (never over
  layers 2/3), the cursor override;
- actions (`src/actions.cpp`): arrows, Tab, Home/End and Alt+Left/Right across
  monitors, Return/Space/click commit, the switch without Hyprland's slide (also
  to a workspace that does not exist yet), the M1 cover;
- safety: the lock cancels at once (keys go to the lock screen), a mapped QML
  overlay (`bfcavaco-omaspaces` layer) cancels and declines, outputs added and
  removed in every state, config reload, unload and `exit` while open.

Nothing here touches the live session. Build and test only in the nested harness
(`test/harness`); the live session gets a build only through `load.sh`,
after the user's OK.

## Tree

| path | what |
|---|---|
| `build.sh` | builds `~/.local/lib/hyprland/omaspaces-native-<id>.so` (objects in `~/.cache/omaspaces-native/obj`), runs `symgate.sh`, prints the path |
| `symgate.sh` | fails a build that holds private copies of Hyprland's globals, does not export the three entry points, or exports a symbol of ours |
| `src/main.cpp` | entry points, API-hash and `dladdr` checks, listeners, the unload order |
| `src/guard.*` | `guarded()` (no exception crosses into Hyprland or Lua), logging, the state folder, the timing log |
| `src/state.*` | the single heap state `g`, the state machine (CLOSED, OPENING, OPEN, CLOSING, CANCELLED), the watchdog |
| `src/anim.*` | pure-time timelines, curves, presentation prediction, key time stamps |
| `src/model.*` | boards (which workspaces each monitor shows), layout (QML parity), per-frame plan, culling |
| `src/render.*` | the stage listener and the draw list |
| `src/access.hpp` | protected renderer calls, nested-call scope (no re-entry, no pre-blur), renderer hints |
| `src/assets.*` | theme, spacing scale, wallpaper and shadow textures (decoded on a worker thread) |
| `src/options.*` | typed plugin options |
| `src/compat.*` | Lua functions, hyprctl command, Socket2 and bus events, QML overlay detection |
| `src/live.*` | wake, pump, re-assert and hand back the hidden board workspaces |
| `src/input.*` | key handler, key repeat, pointer grab, hover and click |
| `src/actions.*` | selection moves, commit, switch without slide |
| `test/harness/` | nested headless Hyprland for tests (see its README) |
| `test/tools/`, `test/pages/` | test clients and pages |

## Build

```sh
native/build.sh                                   # prints ~/.local/lib/hyprland/omaspaces-native-<id>.so
OMASPACES_BUILD_DIR=/some/dir native/build.sh     # another output folder
OMASPACES_JOBS=2 native/build.sh                  # fewer compiler jobs (default: min(4, nproc))
```

`<id>` is a hash of the sources, the flags, Hyprland's headers, its build-id and
the installed library versions: every change gives a new file name (Hyprland
`dlopen`s a path once per process, and `-z nodelete` keeps an unloaded build
mapped, so a reload needs a new name). Unchanged sources print the existing path.
The two newest builds are kept. No visibility flags on purpose: our own symbols
are hidden by the namespace attribute (`OMASPACES_NS` in `src/common.hpp`), so the
plugin binds to Hyprland's singletons and exports only `pluginAPIVersion`,
`pluginInit` and `pluginExit`. The build is `-Wall -Wextra` clean; keep it so.

## Test in the harness

```sh
H=native/test/harness
export HARNESS_INSTANCE=dev                       # any name; data in ~/.cache/omaspaces-harness/dev/
$H/start.sh 3                                     # nested Hyprland, outputs NESTED-1..3
$H/run-client.sh foot foot --app-id=harness-foot
$H/run-client.sh mpv mpv --no-config --wayland-app-id=harness-mpv --no-audio \
    --loop-file=inf --hwdec=no 'av://lavfi:testsrc2=size=1280x720:rate=60'
so=$(native/build.sh)
$H/load-plugin.sh --opt debug_timing=1 "$so"      # also binds ALT + Up to the plugin there
$H/input.sh key -M alt -k Up -m alt               # Alt+Up in the nested instance
$H/hctl.sh omaspaces state                        # or: toggle | open | close | dump
$H/shot.sh all                                    # screenshot of every output
$H/unload-plugin.sh
$H/stop.sh                                        # always, also after a failure
```

`$H/scene-m1.sh` instead of `start.sh` and the clients above sets up the full M1 test scene
(3 outputs; translucent, floating, fullscreen windows, titlebars, a popup and a subsurface,
mpv, wallpaper and live layers, generated wallpapers and theme).

In the harness the plugin's state folder is `<instance>/xdg/state/omaspaces/`
(`timing.log`, `clean-exit`). Wallpapers, theme and spacing come from the
instance's XDG folders, like on the desktop:
`xdg/state/omarchy/current/{background,theme/colors.toml}`,
`xdg/config/omarchy/{shell.toml,workspace-backgrounds.json}`.

## Interfaces

| | |
|---|---|
| Lua | `hl.plugin.omaspaces.toggle([open])` returns `handled` (false when declined: broken, locked, direct scanout, QML overlay open); `hl.plugin.omaspaces.state()` returns `{ open, state, broken, build, monitors = { { name, active, workspaces } } }` |
| hyprctl | `hyprctl omaspaces toggle\|open\|close\|state\|dump` |
| Socket2 | `openlayer>>bfcavaco-omaspaces` and `closelayer>>bfcavaco-omaspaces` (what the QML overlay sends), `omaspaces>>opened`, `omaspaces>>closed` |
| bus | `omaspaces.toggled` (bool), also usable from Lua: `hl.on("omaspaces.toggled", fn)`. Registering it is the one-instance check: a second build refuses to load |

Options (`hl.config({ plugin = { omaspaces = { name = value } } })`):

| option | default | |
|---|---|---|
| `open_ms`, `close_ms` | 300, 220 | zoom durations |
| `open_bezier`, `close_bezier` | `0.23,1,0.32,1` | easeOutQuint |
| `scrim_alpha` | 0.72 | background colour over the desktop |
| `backdrop_blur` | 1 | 0 off, 1 live blur, 2 xray |
| `render_margin_ms` | -1 | presentation prediction margin; -1 = from Hyprland's render times |
| `debug_timing` | 0 | 1 writes `timing.log` |
| `live_hidden` | 1 | wake and pump the hidden tile workspaces while open |
| `small_tile_hz` | 0 | 0 = full rate; else the hidden tiles get frame callbacks at this rate while OPENING |
| `prewarm_on_alt`, `keep_video_awake`, `damage` | 0, 0, `full` | M2 experiments: accepted, no effect yet (logged once) |

## Timing log

With `debug_timing = 1`, one event per line, `<CLOCK_MONOTONIC ns> <event> key=value ...`,
in `$XDG_STATE_HOME/omaspaces/timing.log` (inside `HARNESS_DIR` when that is set; never
outside it). Events: `key` (stamp of every key press), `toggle`, `state`, `commit`,
`select`, `close`, `closed`, `cancel`, `broken`, `watchdog`, `begin` (render start,
predicted presentation time `t`, `lead_ms`, `e`), `draw` (stage, tiles drawn and culled,
pre-blurs before and after our nested calls, CPU time), `post`, `presented`, `assets`,
`input` (take/release), `keyact` and `keyrel` (keys the handler got), `repeat`, `button`,
`focusfix`, `pump` (workspaces, windows and surfaces given frame callbacks, how many were
suspended), `reassert`, `handback`, `monitor`, `switch`, `load`, `unload`. Capped at 128 MB.

## Recovery

- `touch ~/.local/state/omaspaces/native-disabled`, also from a TTY: `load.sh`
  then loads nothing at the next login, and Alt+Up stays with the QML overlay.
- `unload.sh` unloads the loaded build at once.
- The plugin writes `<id> <instance>` to `~/.local/state/omaspaces/clean-exit` when it is
  unloaded and when Hyprland exits; `load.sh` uses it to detect a crash loop.
- Inside the plugin: an exception in any entry point cancels the overview; three mark it
  broken for the session (it then declines every toggle, so the bind falls back to QML).
  Two rendered frames without our draw stage, or rendered frames but none drawn 100 ms
  after opening, also mark it broken; no frame at all in those 100 ms cancels the open.
  A session lock cancels it at once, and nothing is drawn while locked.
