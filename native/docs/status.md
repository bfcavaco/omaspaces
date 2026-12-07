# Omaspaces native: status after M1 in the harness

State on 2026-12-07, build `fcead38d6c1d` (the sources of commit a81357f; the
integration commit after it changed only scripts, tests and documents, so the id
is the same). Hyprland 0.57.2 on aarch64 (Asahi, GLES).

Everything below was measured in the nested test harness: a headless sway host,
a nested Hyprland, and outputs NESTED-1..3 at 2560x1440 @ 59.951 Hz. Nothing has
run in the live session yet. Loading a build there needs the user's OK (design
§15.2-15.4).

In short:

- **What works.** The M1 overview works end to end in the harness:
  - a live mosaic on every monitor, with a zoom anchored to the key's time;
  - double and triple presses leave no ghosts (0 differing pixels);
  - hidden workspaces stay live at 60 fps while the overview is open;
  - every bind keeps working while it is open;
  - lock, unload and output changes are handled safely;
  - `load.sh`, `unload.sh`, the smoke test and T9 pass.
- **What is not known yet.** Absolute timing. In the harness a frame's
  "presented" time is its commit, not a vblank. Latency and smoothness numbers
  here are relative. T1 and T8 still need the second-VT run (§15.2).
- **What is missing for M1 acceptance:**
  - T5 (handover) and T8 (performance) were not run;
  - T1, T2 and T3 ran only in reduced, headless form;
  - T4, T6 and T7 ran in their quick form (fewer repeats than specified);
  - one design deviation is open: there is no pointer leave at open (O21);
  - full-size wallpaper textures are not done.

## What works

- **Zoom.**
  - The time-anchored zoom: open 300 ms and close 220 ms, easeOutQuint.
  - It reverses from any point at the remaining distance.
  - Each frame's e is computed for its predicted presentation time.
- **Mosaic.**
  - Live mosaic on every monitor, using QML's layout, with:
    - scrim and live blur;
    - wallpaper textures, live layers 0 and 1 in the tiles, and shadows;
    - the active frame, culling, and the drawn-or-cancel watchdog.
  - Windows, popups, subsurfaces, titlebars.so bars and fullscreen windows sit
    within 1 px of their place in the tile.
- **Liveness.**
  - The hidden workspaces of every board are woken at the toggle and pumped at
    60 fps.
  - Hyprland's suspension is re-asserted away after workspace and window events
    and at every key.
  - Suspension is handed back at CLOSED.
- **Keyboard.**
  - Binds keep working while the overview is open: 29 stand-ins covering every
    bind shape the user has, locked, release and non-consuming ones included.
  - Only unbound presses reach the overview, and releases stay balanced.
  - Keys supported: arrows, Tab, Home/End, Alt+Left/Right across monitors,
    Return/Space commit, Escape.
  - Key repeat works.
  - Keysyms come from the keyboard's own xkb state.
- **Pointer.**
  - An empty pointer grab while open; hover after 2 px.
  - Click to commit; never over layers 2 and 3.
  - The cursor is overridden while open and restored after.
- **Switching.**
  - Switch without Hyprland's slide, also to a workspace that does not exist yet.
  - The M1 cover.
- **Safety.**
  - A session lock cancels the overview at once, and keys go to the lock screen.
  - A mapped QML overlay cancels the overview and declines toggles.
  - Outputs can be added and removed in every state.
  - Config reload, unload and `exit` while open are safe.
  - An exception in any entry point cancels the overview; three mark it broken.
  - `-Wall -Wextra` is clean over all 12 sources.
  - `symgate.sh` passes: 130 Hyprland globals bound through `.dynsym`, none of
    ours exported.
- **Interfaces.**
  - Lua `hl.plugin.omaspaces.toggle([open])` and `state()`;
    `hyprctl omaspaces toggle|open|close|state|dump`.
  - The bus event `omaspaces.toggled`; the Socket2 events (see O8).
- **Scripts.**
  - `build.sh`: an id per source tree, and a salt knob for tests.
  - `load.sh`, with:
    - a crash-loop guard and strikes;
    - a kill switch;
    - staleness gates;
    - a smoke test once per id;
    - one instance at a time;
    - load verification, notifications and a rotated log.
  - `unload.sh`.
  - `test/smoke.sh` and `test/t9_load.sh`.
- **Harness.**
  - Several instances, each with its own guards.
  - A keyboard keeper started by `start.sh` (pitfall 15).
  - The M1 scene.
  - Test tools: vkbd, lockclient, conflog, layerclient, `presented.py` and
    `framediff.py`.

## Headless timing: read this first

The nested Hyprland runs on headless outputs. Aquamarine paces their frames
with a timer, and the presentation feedback (the plugin's `presented` event)
fires at the commit. That is about 10 us after `post`, and about one refresh
before the vblank the plugin predicted. So in the harness:

- "latency" means from the key's own time to the *commit* of the first frame
  with e <= 0.95. On real hardware the wait to the vblank comes on top, up to one
  refresh;
- the prediction error comes out at about one refresh by construction, so O24
  cannot be judged;
- checks that compare e with the curve at the presented time fail by
  construction. The same checks at the plugin's predicted times show whether the
  plugin is consistent; real smoothness needs real flips;
- the frame pacing (intervals) and the double-press behaviour are meaningful;
  absolute milliseconds are not.

## Measured numbers

### Latency and smoothness

20 Alt+Up open and close cycles on 3 outputs, about 1.5 s apart:

- keys came from `vkbd` with real key times;
- the full M1 scene, `debug_timing = 1`;
- analysed with `test/tools/presented.py`.

The first cycle was the first open after the load.

| | NESTED-1 (focused, most windows) | NESTED-2 | NESTED-3 |
|---|---|---|---|
| presented frames / animation intervals | 1905 / 624 | 1906 / 625 | 1906 / 630 |
| animation intervals over 1.5 refreshes | 0 (all 1x) | 0 (all 1x) | 0 (all 1x) |
| key -> commit of the first frame with e <= 0.95, p50 / p95 / max | 13.07 / 23.89 / 26.82 ms | 10.32 / 18.43 / 19.38 ms | 10.61 / 16.31 / 19.98 ms |
| the first open after the load | 26.82 ms | 15.45 ms | 19.98 ms |
| first frame's e vs the curve at its predicted time | 20/20 within 10 % (worst 0.0 %) | 20/20 | 20/20 |
| delta-e vs the curve at the predicted times | 597/597 within tolerance (worst 0.4 %) | 581/581 | 581/581 |
| prediction error p50 (headless: about one refresh) | 14.18 ms | 16.66 ms | 16.68 ms |
| render begin -> post, p50 / p99 | 2.13 / 4.69 ms | 0.74 / 2.42 ms | 0.67 / 2.23 ms |

`presented.py` with T1's limits (`--max-p95-ms 20.7 --max-ms 37.4
--max-interval 0`) fails on NESTED-1 (p95 23.89 ms). That check is recorded but
does not count: in the harness the limits measure the wrong thing (see above).

The late samples, about 18-27 ms, are keys that arrived while the output was
already rendering a frame: the first zoomed frame then comes one refresh later.
The first frame after a key already shows e = 0.51-0.77, because it is drawn for
its predicted presentation time on a fast-start curve.

### Double press

All clients were frozen (SIGSTOP). Each screen was compared 0.6 s after CLOSED
with a desktop reference, on all 3 outputs. The reference was stable: 0 px
between two shots 0.5 s apart.

| second press after | state at the second press | e then | CLOSED after the second toggle | limit (§6.4 + 1 refresh) | differing pixels | draws after CLOSED |
|---|---|---|---|---|---|---|
| (single open, then close) | OPEN | 0 | 210.3 ms | 236.7 ms | 0 | 0 |
| 0 ms | OPENING | 0.998 | 16.8 ms | 33.4 ms | 0 | 0 |
| 50 ms | OPENING | 0.397 | 122.6 ms | 149.3 ms | 0 | 0 |
| 150 ms | OPENING | 0.034 | 205.0 ms | 229.2 ms | 0 | 0 |
| 300 ms | OPEN | 0 | 204.2 ms | 236.7 ms | 0 | 0 |

The other runs agree:

- the behaviour stage's T4 quick run: second press at 0, 8, 17, 50, 100, 150
  and 300 ms and triple presses, 2 runs each, all 0 px, every triple ended OPEN;
- the smoke test's double and triple press at 50 ms (0 px).

### Liveness

- **mpv in a hidden tile** (testsrc2 at 60 fps, on hidden workspace 22, overview
  open). The recording of NESTED-2 with `rec.sh -D` had 147 frames in 2.44 s:
  59.86 fps, every interval 1x. The tile changed in 131 of 131 frame pairs
  (0.2-2.4 s); the longest time without a change was 19 ms. A placeholder tile in
  the same recording changed in 0 of 131 pairs. mpv's `frame-drop-count` stayed
  0. Its `estimated-frame-number` advances at 60/s even when the workspace is
  hidden, so it does not measure presented frames.
- **Behaviour stage:**
  - mpv in a hidden tile: 102 of 102 pairs;
  - the foot counter: 127 of 128;
  - hidden conflog: first frame callback 0.3 ms after the key, `suspended=0`
    while open and `suspended=1` only at the close;
  - Chrome on a hidden workspace: rAF and video at 60 fps in the first 100 ms
    period;
  - Firefox: `visibilitychange` 3.8 ms after the key, then rAF 40 and 60 fps.
    Its video runs at about 20 fps in the nested harness either way, which is
    Firefox's limit there.

### Cost

- **Plugin draw CPU, per monitor-frame.** One draw per render begin while not
  CLOSED: 5859 draws in the integration instance, 3 outputs, 5 tiles each.
  - All outputs: p50 23 us, p99 127 us, max 237 us.
  - Per output, p50 / p99: NESTED-1 29 / 139 us, NESTED-2 21 / 112 us,
    NESTED-3 17 / 119 us.
  - T8's budget is 0.5 ms p50 and 1.5 ms p99, but this is CPU only. GPU time was
    not measured.
- **Nested pre-blurs.** 0 in those 5859 draws, and 0 in 33,685 draws of the
  foundation run.
- **Reloads (T9).**
  - A median of 544 kB more RSS per reload: 512 kB file-backed, 33 kB anonymous.
    This is each unloaded id staying mapped (`-z nodelete`).
  - Threads: 15, then 16 while loaded, then 15 after the last unload.
  - File descriptors: 64 before and after.

## Regression run of the integration

One instance, `scene-m1.sh`, 3 outputs, build `fcead38d6c1d` loaded with
`debug_timing = 1`, clients as in the M1 scene. An extra mpv was put on hidden
workspace 22.

| item | result |
|---|---|
| smoke test (`test/smoke.sh`, own instance, 2 outputs) | PASS, 11 checks plus stop: load, keys-closed, binds-open, escape, arrows-return, no-key-open, no-stuck, double-50 (CLOSED 117.2 ms after the second toggle, limit 166.0, 0 px), triple-50, unload-open, logs |
| open and close | PASS: 0 px against the reference after the close, no draw after CLOSED |
| double press at 0, 50, 150 and 300 ms | PASS: see the table above |
| a pass-through bind while open | PASS. Ctrl+Alt+S and XF86AudioRaiseVolume stand-ins fired and the overview stayed OPEN. Super+2 switched NESTED-1 from 11 to 12 while OPEN: it stayed open, the hidden windows were re-asserted (the deferred pass found 5 just suspended), the active frame moved to 12, and the close zoomed into 12 |
| mpv on a hidden workspace | PASS: live in its tile, 131/131 changed pairs at 59.86 fps |
| lock while open | PASS. `cancel why=session locked inline=1` came 53 us after lockclient's `lock_requested` (OPEN -> CANCELLED -> CLOSED), with no draw while locked. All keys typed while locked (a, b, Alt+Up, c) reached the lock surface, and Alt+Up did not open the overview. After the unlock (SIGUSR1), open and close work |
| unload while open | PASS. Hyprland stayed alive, the build was unlisted and `hyprctl omaspaces` gone, and 0 px differed from the reference at +0.6 s. `clean-exit` holds `fcead38d6c1d <sig>`, and Alt+Up's Lua call returns `handled=false`. Super+2 and Super+1 still switch. A new client got keyboard focus and the key `c` |
| 20 key-to-first-frame samples | done: see the latency table (relative only) |
| logs | No crash report. Nothing in the timing log was a fault, broken or watchdog event. The only cancel was the lock's. The nested log has only start-up noise (aquamarine DRM and libseat, the WAYLAND-1 mode, the hyprcursor theme, EGL priority) and the known benign `setPointerFocus without a valid pointer` and `CConfigWatcher` lines |
| T9 (`test/t9_load.sh`), rerun after the build-salt change | PASS, 72 of 72 checks in about 2.5 min (21 salted builds compiled). Fake world 55, symgate 3, real 14 including stop |

## Acceptance tests T1-T9 (design §11.2)

| test | status | done | missing |
|---|---|---|---|
| T1 latency | partial | 20 idle presses on 3 outputs, headless (above); the first open after the load | 50 presses at random phases; the busy half (60 fps mpv on every active workspace); the first press after a config reload; every absolute limit, which needs real vblank (§15.2) |
| T2 smoothness | partial | 0 animation intervals over 1.5 refreshes in 1879 animation intervals; delta-e at the predicted times within tolerance in every pair | 20 runs of open, 2 s of mosaic, close and double presses on real vblank; the prediction error check (O24) |
| T3 liveness | partial (quick) | mpv, foot, Chrome, Firefox and conflog in hidden tiles (above); a pass-through workspace switch and a window move while open (O23); suspension handed back at CLOSED | a Chromium `--app` window and an Electron app; browser first-fresh latency as p50/p95 over many runs; "suspension back within 2 refreshes of CLOSED" as a measured number |
| T4 double press | pass (quick) | second press at 0, 8, 17, 50, 100, 150 and 300 ms; triples at 0, 50 and 100 ms (2 runs each); 0, 50, 150 and 300 ms on 3 outputs here; every run 0 px, no draw after CLOSED, within §6.4 + 1 refresh | 20 runs per gap |
| T5 handover | not run | O19's checks: 0 nested pre-blurs; with the nested scope, no blurred overview is left behind a translucent foot after the close | the last-overview-frame vs first-plain-frame comparison (max channel difference <= 2), with and without a switch; a translucent foot on the origin and target; a moved workspace |
| T6 input and parity | pass (quick), one partial | 29 stand-ins of every bind shape fire while open; the focused conflog gets no key while open (only the lone Alt of the chord) and no stuck key; a click over the titlebars.so close button commits the tile and keeps the window; layers 2 and 3 never commit; a screenshot while open shows the overview | a pointer-locked client and a lone-Alt-sensitive app (O22): no such tool in the harness yet; the pointer leave at open (O21) |
| T7 robustness | pass (quick) | in OPENING, OPEN and CLOSING: tile window closed and workspace destroyed, config reload, unload, lock, a `bfcavaco-omaspaces` layer, outputs off and on (O12); `exit` while open writes `clean-exit` and no crash report; a fuzz of 1000 random keys and 200 pointer actions gave 0 faults | wrong Lua option types are rejected by Hyprland's config itself with an error (open and close unaffected), not by the plugin falling back to defaults with a log line as specified; the CLOSED state was not run for every item |
| T8 performance | not run | plugin draw CPU per monitor-frame (above); render begin -> post per output | the 3 x 7 x 3 scene with Chromium and Electron hidden; 10 s of mosaic; GPU time; `backdrop_blur` 1 vs 2; real hardware |
| T9 build, load, recovery | pass | 72 checks (above), rerun after this integration | `load.sh` and `unload.sh` against the live session (forbidden here); a real SIGSEGV crash report (the fakes copy the layout of real report 1364) |

M1's exit criterion is "T1-T9 pass in the harness", and it is not met yet. T5
and T8 have not run, and T1 and T2 can only be partly answered without real
vblank.

## Open questions O1-O26 (design §14)

Must-pass questions are marked (must).

| | answer | evidence and notes |
|---|---|---|
| O1 (must) | **pass** | At e = 0, the following measured within 1 px of the desktop geometry scaled into the tile: the popup-and-subsurface client's toplevel, its subsurface and its xdg popup; a bottom-layer card; the hyprbars titlebars. A fullscreen foot exactly covers its tile. Measured on the foundation build and again on `fcead38d6c1d` |
| O2 | **fail, fallback chosen** | Nothing clips window content to the tile. M1 accepts D4: a fullscreen window has square corners where the tile is rounded (about 4.6 px), and a window that extends past its monitor overflows its tile. The fix is the M2 tile framebuffers |
| O3 (must) | **pass** | `renderLayer` places layers 0 and 1 right in the tiles: the background layer is live in the active tile, and the bottom layer in every tile of its monitor. In two shots 1 s apart, only the moving layer regions differ |
| O3b | not tested | There is no Omasense in the harness scene. The fallback is ready: Omasense only in the active tile until M2 |
| O4 | not measured | `backdrop_blur` stays 1 (live). The GPU cost of live vs xray blur is T8's |
| O5 (must for mpv, foot) | **pass** | mpv 131/131 and 102/102 changed pairs in hidden tiles, foot 127/128, at 60 fps. No protocol error in any client log or the compositor log. Suspension is restored at the close (`suspended=1` only then). Browser resume: Chrome at 60 fps within the first 100 ms period; Firefox visible after 3.8 ms |
| O6 | partial | Keysyms come from the given keyboard's own xkb state: wtype sends evdev code 1, and the plugin still saw Right, Left, End and Escape. Other layouts and `caps:escape` were not tested, because the virtual keyboards bring their own keymaps |
| O7 | **pass** | `toggle` is callable after a runtime load and after a config reload, and its `pcall` returns `ok=true handled=true`. The toggle's anchor is the key's own stamp (key age 0.03-0.09 ms; about 1 ms at most with vkbd, whose key times are whole milliseconds), so the bind runs inside the key's own `onKeyboardKey` |
| O8 | partial | The hyprctl command is reachable (every test uses it). The bus event `omaspaces.toggled` reaches Lua `hl.on` after a load and after a config reload. One limit: Hyprland 0.57.2 drops plugin events on every reload, and the plugin re-adds them, but an `hl.on` written in the config file itself runs before the re-add and does not bind; a runtime `hl.on` works. The Socket2 events (`openlayer>>bfcavaco-omaspaces`, `omaspaces>>opened`, `omaspaces>>closed`) are posted by the code, but no test has captured them yet |
| O9 (must) | **pass** | A grim (screencopy) shot taken while open shows the presented overview and triggers no extra render: every render begin during a 2.1 s grim was a normal one (`ctx=1 snap=0 cap=0`). Window-close and layer-unmap snapshots taken while open emit no render stages. So the plugin never draws into snapshots or capture buffers. Mirrors were not tested |
| O10 | **pass** | The lock event fires before the lock surface gets keys. The cancel comes 0.05-0.09 ms after `lock_requested`, inline. Every key typed while locked reaches the lock surface, and nothing is drawn while locked. Checked in OPENING, OPEN and CLOSING |
| O11 | partial | Fullscreen windows in tiles: pass. Pinned, special and tearing windows: not tested. The fallback for special workspaces (hide them on open) is M4's |
| O12 (must, M1) | **pass** | Tested: NESTED-3 removed and re-created in every state; the selection's output removed while open; every output removed while open (`cancel why=no monitor left`); all outputs back with new ids. No crash, and the states complete |
| O13 | partial | T1 numbers on 3 outputs, headless only (above). T8 not run |
| O14 (must, M1) | **pass** | T9: 20 successive ids were loaded, opened, closed and replaced, at a median of 544 kB per reload (limit 1 MB). The same id reloads with a fresh state. After the last unload there is no stale handler, grab or owned key, and threads and fds are back to the baseline |
| O15 | **pass** | Committing a workspace that does not exist yet lands it on the tile's monitor (keyboard and click). With a rule binding it to another monitor, it is created there, as Hyprland's dispatcher and QML do; that monitor then shows the cover of the new workspace (polish later) |
| O16 | not tested | Fallback, if needed: grow the box by 3 px |
| O17 | not tested | M3 |
| O18 | not tested | The harness and `load.sh` set options after the load |
| O19 (must) | **pass** | 0 nested pre-blurs in every run: 33,685 draws (foundation), about 9000 (behaviour) and 5859 (integration). The desktop pre-blur is intact after the close. A control build without the nested scope queued 238 nested pre-blurs in 121 of 194 frames and left a blurred overview behind the translucent foot |
| O20 (must) | **pass** | Only unbound presses reach the overview; every bind shape keeps running; releases are balanced (0 unbalanced keys, 36 owned releases swallowed, no handler, owned key or grab left). Here too: Ctrl+Alt+S, the volume key and Super+2 fired while open |
| O21 (must) | **partial** | What works: the grab holds; clients get no motion, button or axis while open; a click on the tile over a titlebars.so close button commits and the window stays; clicks over layers 2 and 3 never commit; the cursor is overridden and restored; a non-grabbing popup is not dismissed; keyboard focus is not moved at the close; motion while open does not change the focused monitor. Deviation from §9.2: the empty seat grab sends no `wl_pointer.leave`, so a hover highlight a client showed at open stays visible in its tile. The fix (`setPointerFocus(nullptr)` before the grab) waits for a test that the refocus at release keeps keyboard focus under `follow_mouse` 1 and 2. Not tested: drag-and-drop, grabbing popups, a pointer-locked client (no harness tools) |
| O22 | not tested | There is no lone-Alt-sensitive app in the harness. The focused client gets the lone Alt press and release of the Alt+Up chord, as designed. Fallback ready: a keyboard leave at open and an enter at close |
| O23 (must) | **pass, with a different fix** | The bus events (`workspace.active`, `window.moveToWorkspace`, `window.active`) fire *before* `updateSuspendedStates` in the same call, so a pass in the same call finds nothing. The plugin queues a tracked `doLater` pass at those events and at every key press, before the binds run. It wakes what Hyprland just suspended before the configures go out. Hidden clients saw only `suspended=0` while open. In the integration run, Super+2 while open: the later pass found 5 windows suspended and woke them |
| O24 | not measurable here | In the headless harness the prediction error is about one refresh by construction. This needs the second-VT run. The margin already comes from Hyprland's render times (`render_margin_ms = -1`) |
| O25 | partial | Cold start without shader warm-up: the first open after the load reached its first zoomed frame in 26.82 / 15.45 / 19.98 ms (headless). The warm p50 was 13.07 / 10.32 / 10.61 ms. Warm-up was not tried |
| O26 | seen, fallback planned | Windows are drawn at about 1/6 scale without mipmaps, so fine text aliases and shimmers during the zoom. The fallback, M2 tile framebuffers at 2x downsampled, is planned for M2 |

## Known gaps and deviations

- **The pointer leave at open (O21).** See above.
- **Wallpaper texture size.** Full-size wallpaper textures for the tile that
  zooms to full screen and for the cover are not done. Textures are a quarter of
  the output size (640x360), so the cover uses the quarter-size texture.
- **Translucent windows in tiles.** They blur against the monitor's cached blur
  (the desktop behind), not the tile's own wallpaper. This is the price of no
  nested pre-blur (O19).
- **A workspace switch by a bind while open.** The active frame and the zoom
  target follow it, but the keyboard selection stays where it was.
- **Listener counts.** `hyprctl omaspaces dump` has no count of registered bus
  listeners or hooks, so T9's stale-listener check is indirect: input state,
  black-box effects, RSS, threads and fds.
- **`load.sh` is not in the autostart yet.** That needs the user's OK and a
  dotfiles commit (§15.4).
- **Mapped builds pile up.** Every unloaded build stays mapped until the session
  ends (`-z nodelete`): 544 kB each. This is irrelevant at one load per login, but
  it adds up in a long reload loop during development.
- **Harness noise.** These lines are not ours:
  - `CConfigWatcher: got an event for wd N`;
  - `setKeyboardFocus without a valid keyboard capability`;
  - `setPointerFocus without a valid pointer input`;
  - aquamarine's start-up errors on the sway host.

## How to run the tests

From the repository root. Every test runs in a nested instance and never
touches the live session. Run one instance at a time, and always end with
`stop.sh`.

```sh
so=$(native/build.sh)                  # prints the .so path; runs symgate.sh
native/test/smoke.sh "$so"             # about 15 s, own instance smoke-<pid>; exit 0 = pass
                                       # OMASPACES_SMOKE_KEEP=1 keeps its instance folder
native/test/t9_load.sh                 # T9: about 1 min with cached objects, 2.5 min when the
                                       # 21 salted builds compile; --fake, --real, --symgate, --reloads N
native/test/tools/build.sh vkbd lockclient conflog layerclient   # prints the tool folder
python3 -I native/test/tools/presented.py --selftest
python3 -I native/test/tools/framediff.py --selftest
```

The regression above, by hand:

```sh
export HARNESS_INSTANCE=integ
H=native/test/harness T=~/.cache/omaspaces-native/tools I=~/.cache/omaspaces-harness/integ
$H/scene-m1.sh                                     # 3 outputs, the M1 scene, keyboard keeper
$H/load-plugin.sh --opt debug_timing=1 "$so"
$H/run-client.sh -f $T/vkbd alt+up               # open (and again to close)
$H/run-client.sh -f $T/vkbd alt+up 50 alt+up     # a double press 50 ms apart
$H/hctl.sh omaspaces state                         # or dump
# Latency and smoothness: N open/close cycles with vkbd, then
python3 -I native/test/tools/presented.py $I/xdg/state/omaspaces/timing.log
# Ghost check: SIGSTOP the clients in $I/state/clients/*.pid except keeper-kbd, take
# $H/shot.sh all ref.ppm -t ppm, press, wait 0.6 s after CLOSED, shoot again and compare.
# Liveness: a client on a hidden workspace, open, then
$H/rec.sh NESTED-2 2.5 $I/out/live.mkv -D
python3 -I native/test/tools/framediff.py $I/out/live.mkv -r tile=X,Y,W,H --from 0.2 --expect tile:live
# Lock: $H/run-client.sh lock $T/lockclient --log $I/out/lock.log; unlock with
# kill -USR1 $(cat $I/state/clients/lock.pid)
$H/unload-plugin.sh                                # also while open
$H/stop.sh
```

Tiles in the M1 scene are 426x240 with a gap of 30, and the grid starts at
155,600 on each output, so tile i is at x = 155 + 456 i (output-local). Use
`$H/hctl.sh omaspaces dump` for the exact boxes.

## Next steps

1. **Second-VT run (§15.2).** T1 and T8 on real DRM page flips. This answers the
   absolute latency, the prediction error (O24) and the GPU cost of the blur (O4).
2. **The O21 pointer leave.** Add the leave at open, with the `follow_mouse`
   tests. Then finish T6, with tools for a pointer lock, grabbing popups, DnD and
   a lone-Alt app (O22).
3. **T5 and T8 in the harness.** Then T1-T4 and T6-T7 with the full repeat
   counts.
4. **Full-size wallpaper textures** for the big tile and the cover.
5. **Capture the Socket2 events (O8).** Add listener and hook counts to the dump
   for T9.
6. **After the user's OK:** the live trial (§15.3), then the bind and autostart
   change in the dotfiles (§15.4-15.6).
