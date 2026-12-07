# Nested Hyprland 0.57.2 test harness (Asahi M2 Max)

A second Hyprland, completely separate from the live session, for testing a
compositor plugin: clients run in it, screenshots and frame-accurate
recordings are taken from it, keys and pointer are injected into it.
**Nothing appears on the live desktop and the live compositor is never
contacted** (the only live access is read-only: lock files / `hyprctl
instances`, to know which signature must never be touched).

```
sway 1.12 (wlroots 0.20)  WLR_BACKENDS=headless, gles2 on /dev/dri/renderD128,
  |                       private XDG_RUNTIME_DIR = <instance>/run/, no seat, no input
  |  tools/wlproxy.py     clamps wl_registry.bind versions (xdg_wm_base 6 -> 5)
  v
nested Hyprland 0.57.2    aquamarine Wayland backend -> sway (only to get the
  |                       render node + GBM allocator); its window WAYLAND-1 is
  |                       DISABLED (never mapped). Draws on headless outputs
  |                       NESTED-1..3, 2560x1440@59.951 at x=0/2560/5120.
  |                       Sockets: /run/user/1000/hypr/<sig>/, /run/user/1000/wayland-N
  v
clients (foot, mpv, grim, wf-recorder, wtype, vptr, ../tools/*) on WAYLAND_DISPLAY=wayland-N
```

## Instances

Every script works on one **instance**, chosen by `HARNESS_INSTANCE=<name>`
(default `default`; 1-32 of `A-Z a-z 0-9 . _ -`). Everything an instance writes
lives in `$HOME/.cache/omaspaces-harness/<name>/`, never in the repository:

| folder | |
|---|---|
| `conf/` | a fresh copy of this folder's `conf/` made by `start.sh` (plus `HARNESS_EXTRA` as `conf/extra.lua`); the nested Hyprland runs `--config <instance>/conf/hyprland.lua`, a path unique to the instance that the identity checks look for |
| `state/` | sig, wl_socket, pids, `live.sigs`, `binds.log`, `plugin.path`, `clients/` |
| `logs/` | `hyprland.stdout.log` (nested log), `hyprland.<sig>.log` (copy made by stop.sh), `sway.log`, `wlproxy.log`, `client-*.log`, `rec-*.log`, `stub-calls.log` |
| `out/` | screenshots, recordings |
| `xdg/` | XDG config/data/state/cache of sway and the nested Hyprland (a crash report lands in `xdg/cache/hyprland/hyprlandCrashReport<pid>.txt`; the plugin's state folder is `xdg/state/omaspaces/`); `client-state`, `client-cache` for clients |
| `run/` | the sway host's private runtime dir |

`HARNESS_DIR` (exported to every nested process) is the instance folder. Tool
binaries (`vptr`, and the `../tools` clients) are built into
`$HOME/.cache/omaspaces-native/tools/`. Instances can run side by side: each
`start.sh` records every instance that already runs (the live session and other
harness instances) in its `state/live.sigs`, and its `hctl.sh` and `stop.sh`
only ever reach its own Hyprland (verified: two instances at once, `stop.sh` of
one left the other and its clients running). On this machine, run one instance
at a time unless a test needs two, with 3 outputs at most in total.

## Quick start

```sh
H=native/test/harness                  # from the repository root; scripts work from any cwd
export HARNESS_INSTANCE=dev
$H/start.sh 3                          # 2 outputs by default; prints INSTANCE=, HARNESS_DIR=, SIG=, WAYLAND_DISPLAY=
$H/run-client.sh foot foot --app-id=harness-foot
$H/hctl.sh dispatch 'hl.dsp.focus({ workspace = 21 })'
$H/run-client.sh mpv mpv --no-config --wayland-app-id=harness-mpv --no-audio \
    --loop-file=inf --hwdec=no 'av://lavfi:testsrc2=size=1280x720:rate=60'
$H/shot.sh all                         # -> <instance>/out/shot-<time>-all.png (7680x1440 with 3 outputs)
$H/rec.sh NESTED-2 4                   # -> <instance>/out/rec-<time>-NESTED-2.mkv + frame statistics
$H/input.sh key -M alt -k Up -m alt    # Alt+Up, in the nested instance only
$H/input.sh click 3840 720             # left click, layout coordinates (centre of NESTED-2)
$H/load-plugin.sh "$(native/build.sh)" # load an Omaspaces native build here (and bind ALT + Up to it)
$H/unload-plugin.sh
$H/stop.sh                             # stop everything, clean /run/user, re-check live
```

Always use `start.sh` / `stop.sh` as a pair, also after a failure; `start.sh`
refuses to run while this instance is alive.

## Scripts

| file | usage |
|---|---|
| `start.sh [N]` | N = 1..3 headless outputs `NESTED-n` (2560x1440@59.951, x = 0/2560/5120, workspaces 11.., 21.., 31..). `HARNESS_EXTRA=/path/extra.lua` becomes `conf/extra.lua`. Records `state/live.sigs` (instances that existed before, never touched). Ends by starting a keyboard keeper, client `keeper-kbd` (`../tools/vkbd --idle`, built with `../tools/build.sh`; pitfall 15); `HARNESS_NO_KEEPER=1` skips it (`smoke.sh` and `t9_load.sh` start their own), and a keeper that fails to start is only noted. ~0.5 s. |
| `stop.sh` | clients -> any own process whose environ has `HYPRLAND_INSTANCE_SIGNATURE=<nested sig>` (catches `exec_cmd` children) -> `hl.dsp.exit()` (then SIGTERM/SIGKILL, only after the pid's cmdline is verified) -> removes only this instance's runtime dir in `/run/user` (not live, process gone), and `wayland-N(.lock)` only if nobody holds the lock -> proxy, sway. Ends with `stub-calls.log`, read-only `hyprctl instances`, leftover processes and crash reports. Idempotent; also cleans up after a crashed nested Hyprland. |
| `hctl.sh ARGS...` | hyprctl for this instance's nested Hyprland only: `-i <full sig>` + `HYPRLAND_INSTANCE_SIGNATURE=<sig>`, and every call re-checks: signature format, not in `state/live.sigs`, not this shell's own instance, lock pid == recorded pid, `/proc/<pid>/cmdline` contains this instance's `conf/hyprland.lua`. |
| `run-client.sh NAME CMD...` | background client in the nested instance, log `logs/client-NAME.log`, pid `state/clients/NAME.pid`. `run-client.sh -f CMD...` runs a one-shot tool in the foreground (wtype, grim, wl-paste, vptr). |
| `shot.sh [OUTPUT\|all] [FILE] [grim args]` | grim on the nested socket; prints the path. |
| `rec.sh OUTPUT SECONDS [FILE] [wf-recorder args]` | wf-recorder (libx264 ultrafast crf 12, yuv420p), stopped with SIGINT, then `tools/framestats.py`. Add `-D` to capture every refresh even without damage, `-r 60` for constant frame rate, `-g "x,y WxH"` to crop. |
| `input.sh key WTYPE...` / `type TEXT` / `move X Y` / `click [left\|right\|middle] [X Y]` / `ptr VPTR...` | virtual keyboard (wtype) and virtual pointer (`vptr`) on the nested socket. `move`/`click X Y` map layout coordinates onto the bounding box of the enabled monitors. |
| `load-plugin.sh [--no-bind] [--opt name=value]... PLUGIN.so` | loads an Omaspaces native build into this instance (`hctl.sh plugin load`), checks it is listed, records `state/plugin.path`, sets plugin options (`--opt debug_timing=1` = `hl.config({ plugin = { omaspaces = { debug_timing = 1 } } })`), and makes `ALT + Up` also call `hl.plugin.omaspaces.toggle()` (`HARNESS_ALT_UP = "omaspaces"`, also appended to `conf/extra.lua` for reloads). Refuses if a build is already loaded. The same unchanged build loads again from its path after an unload (fresh state). A changed build needs a new path, which `build.sh` gives every new id: `dlopen` hands back an object still mapped under the same path (`-z nodelete`) without reading the file again. |
| `unload-plugin.sh [PLUGIN.so]` | unloads the recorded (or given) build and checks it is gone. |
| `scene-m1.sh` | starts this instance with 3 outputs and the M1 test scene (`scenes/m1.lua`): translucent, floating (titlebars) and fullscreen windows, a popup and a subsurface, mpv, wallpaper, live background and bottom layers, generated wallpapers and theme in the instance's XDG folders. Prints the windows; ~4 s. |
| `scene-live.sh [--no-browser] [--no-mpv]` | starts this instance with 3 outputs and the live-like scene (`scenes/live.lua` + `scenes/standins.lua`): the user's session's options (gaps, borders, rounding, blur 12x4, the 300 ms workspace slide, follow_mouse 1, titlebars.so), its workspaces per monitor (11-13, 22-26, 32-36) with terminals, mpv, a floating, a minimized and fullscreen windows, the shell's layers as `layerclient` stand-ins (per-workspace background, Omasense cards, bar, dock, a 640x1440 notifications layer, all with the shell's input regions) and Chrome with an isolated profile under `out/` (`video.html` on 13, `app.html` and `--app` windows elsewhere; `--no-browser` uses foot stand-ins). Generated wallpapers and the test video go to `$HOME/.cache/omaspaces-native/scene-live/`. ~10 s with the browser. |
| `scenes/standins.lua` | binds of the shapes the user's config uses (pass-through, release, locked, non-consuming, `code:NN`, `XF86*`), each appending its name to `state/standins.log`; `CTRL + ALT + code:11` also switches to `HARNESS_SWITCH_WS`. |
| `HARNESS_SCENE_EXTRA=FILE.lua` | more Lua appended to the scene by `scene-m1.sh` and `scene-live.sh` (window rules of one test). |
| `tools/sceneclient` | the scenes' client: `wallpaper OUTPUT FILE.bgra W H` (layer 0 image) or `popsub` (toplevel + subsurface + popup, 6 px white frames for measuring). Built on first use into `$HOME/.cache/omaspaces-native/tools/`. |
| `tools/vptr` | zwlr_virtual_pointer_v1 client: `abs X Y W H`, `rel DX DY`, `down/up/click [BTN]`, `scroll N`, `sleep MS` in one sequence (drag: `abs 100 100 5120 1440 down sleep 50 rel 400 0 sleep 50 up`). Built on first use into `$HOME/.cache/omaspaces-native/tools/vptr` (client code generated by `wayland-scanner` from `tools/proto/*.xml`, reconstructed from `/usr/include/hyprland/protocols/wlr-virtual-pointer-unstable-v1.hpp`). |
| `tools/wlproxy.py LISTEN UPSTREAM [LOG]` | Wayland wire proxy, see pitfall 2. Forwards bytes and fds unchanged except `wl_registry.bind` versions. |
| `tools/framestats.py VIDEO [HZ]` | frames, span, mean fps, interval histogram in refresh periods (`1x: N` = no missed refresh). |
| `conf/hyprland.lua` | nested config (Lua, nothing from `~/.config` or Omarchy). Test bind: `ALT + Up` appends `ALT+Up #n` to `state/binds.log`, and with `HARNESS_ALT_UP = "omaspaces"` also calls the plugin (result logged on the next line). |
| `conf/extra.lua` | optional, loaded last if present (window rules, test-plugin binds, `hl.plugin.load`). Give it with `HARNESS_EXTRA`; see `conf/extra.lua.example`. |
| `conf/sway-host.conf` | headless host config. |
| `stubs/` | logging no-op `systemctl`, `dbus-update-activation-environment`, `uwsm`, `uwsm-app`, `systemd-run`, `loginctl`, first in PATH of every nested process (calls logged to `logs/stub-calls.log`). |

Follow the nested log live: `hctl.sh rollinglog -f`.

## Safety design

1. **No seat, no DRM master, no input devices.** `LIBSEAT_BACKEND=seatd` +
   `SEATD_SOCK=<nonexistent>`: aquamarine's DRM backend fails before logind is
   ever asked for session control (log: `Backend 'seatd' failed to open seat`,
   `DRM Backend failed`, `Backend: sessionless`). Verified in `/proc/<pid>/fd`:
   the nested Hyprland holds only `/dev/dri/renderD128`, never `card0`/`card1`
   (the live one holds `card1` + `renderD128`). Never use `LIBSEAT_BACKEND=noop`:
   it would open DRM and `/dev/input` nodes directly (the user's keyboard would
   drive both compositors).
2. **No systemd/D-Bus side effects.** By default a second Hyprland runs, at
   start, `systemctl --user import-environment DISPLAY WAYLAND_DISPLAY
   HYPRLAND_INSTANCE_SIGNATURE ... && dbus-update-activation-environment
   --systemd ...` and `systemctl --user start hyprland-session.target`, and at
   exit `systemctl --user stop graphical-session.target` and `systemctl --user
   unset-environment ...`. That would repoint new apps of the live session at
   the nested compositor and stop the live shell/bar units. Verified in the
   0.57.2 binary (`objdump -d --start-address=0x310430 --stop-address=0x310580
   /usr/bin/Hyprland`, `CCompositor::startCompositor`; and 0x307268..0x307390,
   `CCompositor::cleanEnvironment`): all four commands are skipped when
   `HYPRLAND_NO_SD_VARS` is truthy **or `MANAGERPID` is set**;
   `HYPRLAND_NO_SD_TARGET` only skips the target start; `HYPRLAND_NO_SD_NOTIFY`
   skips `sd_notify`. The harness sets all three (and `env -i` drops
   `MANAGERPID`, `NOTIFY_SOCKET`, `UWSM_*`). The stubs are the second line of
   defence: `logs/stub-calls.log` stayed empty in every run. `HYPRLAND_NO_RT=1`
   (no realtime priority competing with the live compositor).
3. **Isolated environment.** Every nested process starts with `env -i`: no
   `DISPLAY` (no X11 fallback onto the live Xwayland `:0`), a dead
   `DBUS_SESSION_BUS_ADDRESS` (no D-Bus single-instance hand-off, portals or
   notifications reaching the live session), stub-first `PATH`. The nested
   Hyprland gets `XDG_{CONFIG,DATA,STATE,CACHE}_HOME=xdg/...` (no fallback to or
   autogenerated config in `~/.config/hypr`, donation/version state and crash
   reports stay here), `xwayland.enabled=false`, `ecosystem.no_update_news`,
   `no_donation_nag`, `misc.enable_anr_dialog=false`,
   `misc.disable_watchdog_warning`. Clients read the user's app configs
   (`~/.config/foot`) but write cache/state under `xdg/client-*`.
4. **hyprctl only through `hctl.sh`** (guards above). A non-existent signature
   makes hyprctl fail (`Couldn't connect to /run/user/1000/hypr/<sig>/.socket.sock. (4)`);
   it never falls back to the live instance. Never pass an index to `-i`
   (hyprctl accepts `0, 1, ...` and the order is not guaranteed).
5. **Kills by verified identity only** (cmdline contains the harness config
   path or the recorded command; or environ contains the unique nested
   signature).

## Pitfalls found

1. **Pure headless aquamarine cannot work**: `CHeadlessBackend::drmFD()` is -1,
   so `Cannot open backend: no allocator available` and Hyprland aborts. It needs a
   parent compositor that hands over a render node through linux-dmabuf
   feedback: the headless sway.
2. **aquamarine 0.16 binds `xdg_wm_base` version 6 unconditionally**; sway 1.12
   advertises 5, so libwayland kills the connection (`wl_registry#2: error 0:
   invalid version for global xdg_wm_base (13): expected at most 5, got 6`).
   `tools/wlproxy.py` clamps bind versions to the advertised ones (v6 only added
   an enum value). `logs/wlproxy.log` shows exactly one clamp per start.
   Nothing is injected into Hyprland.
3. **The nested sockets must live in `/run/user/1000`**: under the scratch dir
   `.../hypr/<62-char sig>/.socket2.sock` is ~141 bytes > `sun_path` (108). So
   plain `hyprctl instances` shows the nested instance next to the live one, and
   Hyprland picks `wayland-2` (it skips 0 and the live `wayland-1`). Never run
   plain `hyprctl dispatch/keyword/eval/plugin/reload`: always `hctl.sh`.
4. **Even `Hyprland --verify-config` creates IPC sockets.** Run it with a
   private runtime dir:
   `source lib.sh; hypr_env x; env -i "${HYPR_ENV[@]}" XDG_RUNTIME_DIR=$HOSTRUN Hyprland --verify-config --config $HYPR_CONF`
   (after `mkdir -m700 $HOSTRUN`).
5. **0.57 with a Lua config: `dispatch` takes Lua.** `hctl.sh dispatch
   'hl.dsp.focus({ workspace = 21 })'`, `'hl.dsp.exit()'`; the legacy
   `dispatch workspace 21` fails with `')' expected near '21'`. Runtime config:
   `hctl.sh eval 'hl.config({...})'`, `hl.bind(...)`, `hl.device(...)`.
6. **wtype vs keybinds.** wtype uploads its own keymap (its first key gets
   keycode 9 = Escape in `us`), and Hyprland matches binds through the global
   layout unless `resolve_binds_by_sym` is set, so `-M alt -k Up` arrived as
   Alt+Escape. Fixed in `conf/hyprland.lua`, scoped to that device:
   `hl.device({ name = "hl-virtual-keyboard-wtype", resolve_binds_by_sym = true })`.
   Typing text into clients worked without it.
7. **Editing `<instance>/conf/hyprland.lua` live-reloads the nested instance** (`[lua] file
   ... modified, reloading`): the Lua state restarts (the Alt+Up counter
   restarts at #1) and `eval` changes are lost (`hctl.sh reload` does the same).
   `conf/extra.lua` is not watched but is re-read by every reload. The copy in
   this folder is only read by `start.sh`.
8. **Launch race**: a client maps on the workspace that is active when it *maps*,
   not when launched, and a window rule with `workspace = "12"` also switches its
   monitor to 12. Use window rules (`conf/extra.lua.example`, verified:
   `hl.window_rule({ name = "...", match = { class = "^harness-mpv$" }, workspace = "21" })`)
   or poll `hctl.sh -j clients` before switching workspaces.
9. **Software cursor in captures**: headless outputs have no cursor plane, so the
   pointer is drawn into grim/wf-recorder frames even without `-c`. Park it
   (`input.sh move 5119 1439`) or `hctl.sh eval 'hl.config({ cursor = { invisible = true } })'`.
10. **wf-recorder captures only frames with damage** (variable frame rate,
    compositor timing): a static screen gives gaps (201 ms while an empty
    workspace was shown). Matroska timestamps have 1 ms resolution (16/17 ms
    intervals). Use `framestats.py` (intervals in refresh periods), and `-D` for
    continuous capture. x264 at 2560x1440@60 costs about 1.5 CPU cores.
11. **Single-instance apps can escape to the live desktop through non-D-Bus
    channels.** Chrome/Chromium/Electron use a singleton socket in their profile
    dir: launching them here would open the window in the **live** browser.
    Always pass `--user-data-dir=$H/xdg/<name>`. Ghostty needs
    `--gtk-single-instance=false`. Use `foot`, not `footclient`.
12. **What headless cannot show**: frame pacing comes from aquamarine's
    headless timer at the mode refresh (59.951 Hz), not from vblank/page flips.
    No direct scanout, tearing, VRR, hardware cursor or KMS presentation
    feedback. Fine for correctness, smoothness and relative timing; absolute
    latency must be confirmed on the real session.
13. **Hidden workspaces get no frame callbacks, reproduced**: mpv on workspace
    21, workspace 22 shown for 4 s: the burned-in testsrc2 time advanced 1.717 s
    (frames 1136 to 1239) in 4.85 s of wall-clock time, about 13 fps while
    hidden. This is the "video stops in the overview" baseline a live-overview
    plugin must fix.
14. stop.sh only knows processes it can identify. A client that daemonizes or
    rewrites its argv is still caught by the environ sweep, as long as it kept
    `HYPRLAND_INSTANCE_SIGNATURE`.
15. **The nested seat has no keyboard until the first injected key.** Before
    that, the focused foot draws a hollow text cursor ("setKeyboardFocus without a
    valid keyboard capability" in the log); after any `input.sh key` it is solid,
    and stays solid. Measured: open/close through `hctl.sh` left it hollow, a bare
    `input.sh key -M shift -m shift` made it solid. A reference screenshot taken
    before the first key therefore differs from every later one by the cursor
    (56 px in a 6x16 box). The seat also drops the capability again when the last
    virtual keyboard goes, so a client can miss the first key of every new vkbd.
    Handled: `start.sh` now starts a keyboard keeper (`vkbd --idle`, client
    `keeper-kbd`) that keeps the capability on like a real keyboard. Without it
    (`HARNESS_NO_KEEPER=1`), start one yourself or send one harmless key before
    taking references. `start.sh` starts no pointer keeper: a test that needs the
    pointer capability before its first pointer event keeps a
    `tools/vptr ... sleep N` running itself (see `../tools/README.md`).

## Testing the native plugin

* Build with `native/build.sh` (objects and builds outside the repository).
* Load ONLY into a nested instance: `load-plugin.sh PLUGIN.so` (or
  `hl.plugin.load(...)` in an `extra.lua` given with `HARNESS_EXTRA`).
  `ecosystem.enforce_permissions` is off, so there is no prompt.
* A crashing plugin only takes the nested Hyprland down (simulated with SIGKILL:
  its clients exit, then `stop.sh` removed `/run/user/1000/hypr/<sig>` and the
  stale `wayland-2`/`.lock`). Read `xdg/cache/hyprland/hyprlandCrashReport*.txt`.
* With `--opt debug_timing=1` the plugin writes `xdg/state/omaspaces/timing.log`
  (`CLOCK_MONOTONIC` ns per event; see `native/README.md`). Inject Alt+Up with
  `input.sh key -M alt -k Up -m alt` (double press:
  `input.sh key -M alt -k Up -m alt -s 50 -M alt -k Up -m alt`). wtype sends key
  time 0; the plugin then stamps the key at its receipt.
* For exact pixel comparisons, freeze the live test clients with `kill -STOP`
  (their pids are in `state/clients/`) and the cursor with
  `hl.config({ cursor = { invisible = true } })`; `kill -CONT` afterwards.
* The acceptance tests of design §11.2 (`native/test/t1_latency.sh` ...
  `t8_perf.sh`, run by `native/test/accept.sh`) start one fresh instance each,
  named `tests-t<N>-<pid>`, and keep their evidence in `out/accept-t<N>/`; see
  `native/test/README.md`.
* Expected nested log noise, not from the plugin: `setPointerFocus without a valid
  pointer input` and `setKeyboardFocus without a valid keyboard capability` (no
  pointer or keyboard device until vptr or wtype creates one; also on lock and
  unlock), `No keyboard on bound wl_keyboard??` (wtype), and `CConfigWatcher: got
  an event for wd N which we don't have?!` on every config reload (a plugin load
  or unload reloads the config).

## Verified (2026-12-07)

* start.sh: ~0.5 s; nested `Backend: sessionless`, render node
  `/dev/dri/renderD128`, `Renderer: Apple M2 Max (G14C B1)`, outputs
  NESTED-1..3 2560x1440@59.951, WAYLAND-1 `disabled=True`.
* foot and mpv mapped in the nested instance (classes `harness-*`); `shot.sh all`
  gave 5120x1440 (2 outputs) and 7680x1440 (3 outputs) PNGs in about 0.3 s.
* `rec.sh NESTED-2 4` with mpv testsrc2 at 60 fps: 237 frames, 59.82 fps,
  intervals `1x: 236`. All 237 frame-counter crops were distinct (counters 1143,
  1144, 1145, 1146 on consecutive frames). NESTED-3: 177 frames, 59.86 fps,
  `1x: 176`. A workspace switch was captured frame by frame (slide animation).
* wtype: text arrived in a nested terminal (`hello from wtype 123`); Alt+Up and a
  double Alt+Up 30-40 ms apart fired the bind once per press. vptr: `abs` landed
  exactly (3840,720 / 1280,720), focus followed the mouse across outputs, `rel`
  worked, and a middle click fired a `mouse:274` bind.
* After every stop (3 full cycles + 1 crash simulation): `hyprctl instances`
  lists only the live instance; live clients identical before/after each cycle
  (15/15 addresses, no `harness-*`); live monitors and plugin list identical to
  the first baseline; `systemctl --user show-environment` still has the live
  `HYPRLAND_INSTANCE_SIGNATURE` and `WAYLAND_DISPLAY=wayland-1`; no harness
  process or runtime file left. Snapshots in `baseline/` (window titles removed).
* Instances (2026-12-07, native foundation): two instances (`mi-a`, `mi-b`, one
  output each) ran at once next to another harness Hyprland; each `hctl.sh`
  reached only its own instance, `hctl.sh` with the other instance's signature
  swapped into `state/sig` was refused (`lock pid != nested pid`), and `stop.sh` of
  one left the other (and the third) running with their clients.
