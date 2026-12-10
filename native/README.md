# Omaspaces native

A Hyprland 0.57.2 plugin (C++) that draws the Omaspaces workspace overview inside
the compositor. It replaced the QML plugin of the Omarchy shell that used to be in
the folder above (git history has it; "QML" in the code and the design notes is that
one, whose look and behaviour it follows). The windows in the tiles are Hyprland's own live surfaces, drawn
scaled into each tile during the normal render pass: they stay live (videos keep
playing, hidden workspaces included, while the overview is open), there are no
screenshots to wait for, and the zoom is a pure function of time anchored to the
key press, so a quick double Alt+Up leaves nothing behind.

Status: **M1, accepted in the nested harness** (build `57f6883e9865`: T1-T9 with the
full counts, no failure), never run in the live session yet. What works, the numbers
measured, what only real page flips can judge, and the answers to the design's open
questions O1-O26 are in [`docs/status.md`](docs/status.md). The first live trial,
only after the user's OK, follows [`docs/live-trial.md`](docs/live-trial.md). Stage 1: live mosaic on every monitor,
time-anchored zoom with reversals, scrim with blur, wallpaper textures, live layers,
shadows, the active frame, culling, the drawn-or-cancel watchdog. Stage 2:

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
- safety: the lock cancels at once (keys go to the lock screen), a mapped
  `bfcavaco-omaspaces` layer (the old QML overlay) cancels and declines, outputs added and
  removed in every state, config reload, unload and `exit` while open;
- scripts: `load.sh` (login-time load with a crash-loop guard, kill switch,
  staleness gates and a smoke test per new build), `unload.sh` (rollback),
  `test/smoke.sh` and `test/t9_load.sh`.

Nothing here touches the live session. Build and test only in the nested harness
(`test/harness`); the live session gets a build only through `load.sh`,
after the user's OK.

## Tree

| path | what |
|---|---|
| `build.sh` | builds `~/.local/lib/hyprland/omaspaces-native-<id>.so` (objects in `~/.cache/omaspaces-native/obj`), runs `symgate.sh`, prints the path |
| `symgate.sh` | fails a build that holds private copies of Hyprland's globals, does not export the three entry points, or exports a symbol of ours |
| `load.sh` | loads the build into the running Hyprland at login, after the crash-loop guard, the kill switch, the staleness gates and the smoke test (see Recovery and its header) |
| `unload.sh` | unloads the loaded build at once (rollback); Alt+Up then has no overview |
| `docs/status.md` | what works, the measured numbers, what is missing, O1-O26, how to run the tests |
| `docs/live-trial.md` | the runbook for the first live trial: preconditions, load, the runtime bind, measurements on real page flips, rollback, after a crash |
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
| `test/tools/`, `test/pages/` | test clients and pages (see its README) |
| `test/smoke.sh` | the per-build smoke test (design 11.4) in a fresh nested instance; `load.sh` runs it once per new id |
| `test/t9_load.sh` | T9: `load.sh` and `unload.sh` in fake worlds and against a nested instance, 20 successive ids, `symgate.sh` |

## Build

```sh
native/build.sh                                   # prints ~/.local/lib/hyprland/omaspaces-native-<id>.so
OMASPACES_BUILD_DIR=/some/dir native/build.sh     # another output folder
OMASPACES_JOBS=2 native/build.sh                  # fewer compiler jobs (default: min(4, nproc))
OMASPACES_BUILD_SALT=t9-1 native/build.sh         # tests only: the same sources under another id
```

`<id>` is a hash of the sources, the flags, Hyprland's headers, its build-id and
the installed library versions: every change gives a new file name. `-z nodelete`
keeps an unloaded build mapped, and `dlopen` hands back an object that is still
mapped under the same path without reading the file again, so a changed build at
an old path would run the old code; the new name per id prevents that. The same
unchanged build loads again from its path after an unload, with a fresh state (T9
checks it). Unchanged sources print the existing path. `OMASPACES_BUILD_SALT`
(1-64 of `A-Z a-z 0-9 . _ -`) is hashed into the id for tests that need many ids of
one tree; unset, the id is that of the sources alone (`load.sh` always builds
without it). The two newest builds are kept. No visibility flags on purpose: our own symbols
are hidden by the namespace attribute (`OMASPACES_NS` in `src/common.hpp`), so the
plugin binds to Hyprland's singletons and exports only `pluginAPIVersion`,
`pluginInit` and `pluginExit`. The build is `-Wall -Wextra` clean; keep it so.

## Test in the harness

```sh
H=native/test/harness
export HARNESS_INSTANCE=dev                       # any name; data in ~/.cache/omaspaces-harness/dev/
$H/start.sh 3                                     # nested Hyprland, outputs NESTED-1..3, and a
                                                  # keyboard keeper (vkbd --idle; HARNESS_NO_KEEPER=1: none)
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

The scripted tests start and stop their own instances (one at a time):

```sh
native/test/smoke.sh "$(native/build.sh)"         # about 15 s; exit 0 = every check passed
native/test/t9_load.sh                            # T9, a few minutes; instance "scripts"
native/test/accept.sh "$so" --quick               # T1-T9 (test/README.md), about 9 min
native/test/review_regress.sh "$so"               # the hardening review's findings, about 40 s
```

`docs/status.md` lists every test, how to run the rest by hand, and the results.

In the harness the plugin's state folder is `<instance>/xdg/state/omaspaces/`
(`timing.log`, `clean-exit`, `unload-counts`). Wallpapers, theme and spacing come
from the instance's XDG folders, like on the desktop:
`xdg/state/omarchy/current/{background,theme/colors.toml}`,
`xdg/config/omarchy/{shell.toml,workspace-backgrounds.json}`.

## Interfaces

| | |
|---|---|
| Lua | `hl.plugin.omaspaces.toggle([open])` returns `handled` (false when declined: broken, locked, direct scanout, old QML overlay open); `hl.plugin.omaspaces.state()` returns `{ open, state, broken, build, monitors = { { name, active, workspaces } } }` |
| hyprctl | `hyprctl omaspaces toggle\|open\|close\|state\|dump`; the dump's `hooks` line counts what the build registered in Hyprland and took out again (bus and signal listeners, event-loop timers, tracked doLaters, key handler pushes, seat grabs, Lua functions, the hyprctl command, the bus event) |
| Socket2 | `openlayer>>bfcavaco-omaspaces` and `closelayer>>bfcavaco-omaspaces` (what the QML overlay sent; other shell plugins listen for them), `omaspaces>>opened`, `omaspaces>>closed` |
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
`input` (take/release, a stale deferred release, the pointer leave held back for a button
pressed before the open), `keyact` and `keyrel` (keys the handler got), `repeat`, `button`,
`focusfix`, `pump` (workspaces, windows and surfaces given frame callbacks, how many were
suspended), `reassert`, `handback`, `monitor`, `switch`, `layeropened`, `quiet` (a closing
window's wobble question silenced while the tiles draw), `load`, `unload`. `assets` also
reports the full-size textures (`full mon= ws= want=` and `uploaded=`). Capped at 128 MB.

## Recovery

State folder: `~/.local/state/omaspaces/` (below, `ST`).

- `touch ~/.local/state/omaspaces/native-disabled`, also from a TTY: `load.sh`
  then loads nothing at the next login, and Alt+Up has no overview.
  `load.sh` checks it again right before it loads, so it also stops a run in progress.
- `unload.sh` unloads the loaded build at once (also from a TTY).
- The plugin writes `<id> <instance>` to `ST/clean-exit` when it is unloaded and when
  Hyprland exits. At the next login `load.sh` compares it with `ST/session` (written
  around the load): a session that ended without that line had a crash or a hang with
  our build in it. The newest Hyprland crash report then decides: if its Backtrace
  names `omaspaces-native-`, has no backtrace, or there is no report at all, the id is
  written to `ST/strikes` and never loaded again (a new build id gets a new chance); a
  report whose backtrace names another plugin (a `.so` outside `/usr` and `/lib`)
  strikes nothing. A backtrace with only Hyprland and system libraries is noted in
  `ST/hl-crashes` and strikes nothing the first time; a second such crash of the same id
  strikes it. Clear a strike with `sed -i '/^<id>$/d' ~/.local/state/omaspaces/strikes`.
- At every unload the plugin also appends its counts to `ST/unload-counts` (`<id>
  <instance> listeners_live=0 timers_live=0 ...`, the dump's `hooks` line): T9 checks that
  nothing of the build stayed registered. `load.sh` keeps the last 200 lines of
  `clean-exit`, `hl-crashes` and `unload-counts` when one grows past 1000.
- This crash-loop guard runs before the kill switch (unlike design 5.3), so the
  verdict is about the session that just ended even when the kill switch was on in
  between. It only updates `strikes`, `hl-crashes` and `session`; it never loads anything.
- A new id runs `test/smoke.sh` once before its first load (a nested sway and
  Hyprland, about 15 s): a pass records the id in `ST/smoke-ok`, a failure strikes it,
  and a test that could not run refuses this time without a strike.
- Every refusal sends a notification and leaves Alt+Up without an overview. The log is `ST/load.log`
  (rotated at 1 MB, one old copy). The `OMASPACES_*` variables that replace each external
  effect in tests are listed in `load.sh`'s header.
- Inside the plugin: an exception in any entry point cancels the overview; three mark it
  broken for the session (it then declines every toggle until it is loaded again).
  Two rendered frames without our draw stage, or rendered frames but none drawn 100 ms
  after opening, also mark it broken; no frame at all in those 100 ms cancels the open.
  A session lock cancels it at once, and nothing is drawn while locked.
