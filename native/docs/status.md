# Omaspaces native: status after M1 in the harness

State on 2026-12-08, build `57f6883e9865` (the sources of commit 76d5627, the
hardening round: see "Hardening round" below). The numbers under "Measured
numbers" and "Regression run of the integration" were measured on the build
before it, `fcead38d6c1d`, and are kept as they were; the acceptance runs, the
hardening checks and T9 ran on `57f6883e9865`. Hyprland 0.57.2 on aarch64
(Asahi, GLES).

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
- **Hardening.** Every confirmed finding of the review of `fcead38d6c1d` and
  every plugin defect the acceptance tests found is fixed, each with a check
  where the harness can show it (`test/review_regress.sh`, T5-T7, T9).
- **What is missing for M1 acceptance:**
  - T1, T2 and T8 can only be judged relatively in the harness (no real vblank,
    no GPU time): they need the second-VT run (§15.2);
  - `accept.sh --full` was last run on `fcead38d6c1d`; this build ran `--quick`.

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
  - The focused client gets a keyboard leave at open and an enter at the close
    (O22's fallback): a lone-Alt client never sees the chord's Alt released.
  - Binds keep working while the overview is open: 29 stand-ins covering every
    bind shape the user has, locked, release and non-consuming ones included.
  - Only unbound presses reach the overview, and releases stay balanced.
  - Keys supported: arrows, Tab, Home/End, Alt+Left/Right across monitors,
    Return/Space commit, Escape.
  - Key repeat works.
  - Keysyms come from the keyboard's own xkb state.
- **Pointer.**
  - An empty pointer grab while open; hover after 2 px.
  - Click to commit; never over the input regions of layers 2 and 3 (their
    click-through parts, such as the notification layer's empty strip, do not
    count).
  - The client under the pointer gets a leave at open (O21). A button pressed
    before the open holds that leave back until its release, which goes to
    that client. At the close the pointer goes back to the surface under it
    without moving the keyboard (`follow_mouse` 0, 1 and 2).
  - After a commit an empty grab stays until CLOSED: the second click of a
    double click reaches nobody while the tile grows.
  - The cursor is overridden while open, in the lowest override group (kill
    mode and drags keep their cursors), and restored after.
- **Switching.**
  - Switch without Hyprland's slide, also to a workspace that does not exist yet.
  - The M1 cover and the tile that grows to full screen use a full-size
    wallpaper texture (one per monitor, decoded off the main thread); the big
    tile snaps to the output in its last half pixel. The last overview frame and
    the first plain frame differ by at most 1 level (T5).
  - A switch by a bind while open moves the selection to the new active tile.
- **Safety.**
  - A session lock cancels the overview at once, and keys go to the lock screen.
  - A mapped QML overlay cancels the overview and declines toggles.
  - Outputs can be added and removed in every state.
  - Config reload, unload and `exit` while open are safe. An unload never opens
    again through a Lua handler of its own closed announce.
  - A launcher, menu or prompt that takes the keyboard while open cancels the
    overview (its map ends our grab).
  - A window that closes while the tiles draw raises no Hyprland error: its
    wobble question is silenced for the fade (`no_wobble` at the setprop level,
    taken back after).
  - An exception in any entry point cancels the overview; three mark it broken.
    Input still taken at CLOSED after a fault is given back.
  - `-Wall -Wextra` is clean over all 13 sources.
  - `symgate.sh` passes: 135 Hyprland globals bound through `.dynsym`, none of
    ours exported.
- **Interfaces.**
  - Lua `hl.plugin.omaspaces.toggle([open])` and `state()`;
    `hyprctl omaspaces toggle|open|close|state|dump`.
  - The bus event `omaspaces.toggled`; the Socket2 events (see O8).
  - The dump's `hooks` line counts what the build registered in Hyprland and
    took out again; the same counts go to `unload-counts` at every unload.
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
  - `test/smoke.sh`, `test/t9_load.sh`, `test/accept.sh` (T1-T9) and
    `test/review_regress.sh`.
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

## Hardening round (build `57f6883e9865`)

The review of `fcead38d6c1d` (lifetime, render and input reviewers, each finding
checked again by a skeptic) and the first runs of the acceptance tests found the
problems below. All are fixed in `57f6883e9865` except IN-05. The last column is
the check that shows the fix: `test/review_regress.sh` (RV), the acceptance tests
or T9; where the harness cannot show it, why. RV passes all 11 checks on
`57f6883e9865`. On `fcead38d6c1d` its 9 finding checks and gap c all fail
(RR-04's by construction: that build's dump has no cursor redraw counter).

| id | problem | fix | check |
|---|---|---|---|
| LT-01 | An unload's closed announce let a Lua `omaspaces.toggled` handler open the overview again after the input was released: a stale seat grab outlived the plugin. | `cleanup()` sets `unloading` first; `toggle()` declines from then on. | RV.LT-01: an unload in CLOSING with a reopen handler: the toggle is declined, a key and a click reach a client, the next load finds no grab. |
| LT-02 | A fault in a half-done open or close could not be undone: `cancelNow` does nothing at CLOSED. | The state changes before `take()`; the CLOSED side effects run one by one, each guarded; `fault()` and `cancelNow` at CLOSED give back input that is still taken. | None in the harness: it needs an exception at a chosen point, and a build has no fault injection. Code review only. |
| LT-03 | A deferred release already in the running idle batch was not cancelled by a reversal: input released while OPENING. | The release carries a generation that `take()` bumps; a stale one logs `release=stale` and does nothing. | RV.LT-03: a `config.reloaded` handler toggles in the same idle batch: the stale release is dropped, the overview ends OPEN with its handler and grab. |
| RR-01 | A mirror drew the plugin's own board over the mirrored overview at LAST_MOMENT. | Mirrors are not drawn (they copy their source, overview included). | RV.RR-01: no draw on the mirror while open; the source draws. |
| RR-02 | At a scale other than 1, live tile content was drawn in the wrong place (a logical-unit translate applied in pixels). | The tile box is taken to pixels before the translate. | RV.RR-02: NESTED-2 at scale 2, a magenta window floating on 22: 77% of its expected box in tile 22 is magenta, and no magenta lies outside it. On `fcead38d6c1d` the window sits 309 px left of and 232 px above its place: the tile's offset, in logical units. |
| RR-03 | Wallpaper textures came from the unrotated pixel size: stretched on a rotated output. | Sizes from `m_transformedSize`. | RV.RR-03: transform 1 gives 360x640 textures. |
| RR-04 | The LAST_MOMENT fallback (a solitary fullscreen window) drew over Hyprland's software cursor. | The software cursor is recorded again over our draw there. | RV.RR-04: a fullscreen foot with nothing above it and software cursors: the overview draws at LAST_MOMENT there, and the dump's `cursor_redraws` grows while open. A count, not a picture of the cursor. |
| RR-05 | An unload or exit waited for a whole decode batch. | The decoder checks the stop request after each decode and in the crop loop. | None in the harness (a timing race). Bounded by one decode and crop: a full-size 2560x1440 wallpaper takes about 130 ms from request to upload here (the `assets full` lines). |
| IN-01 | A launcher or prompt that takes the keyboard, mapped while open, ended our grab: clicks then reached titlebars.so. | Such a layer cancels the overview; `tick()` also cancels when our grab was replaced. | RV.IN-01. |
| IN-02 | The second click of a double click reached the target's window while its tile grew. | An empty grab (the closing guard) stays from a commit until CLOSED. | RV.IN-02; T6 tile clicks. |
| IN-03 | An exception between `take()` and the state change left input taken at CLOSED. | As LT-02. | As LT-02. |
| IN-04 | `load.sh` gave no strike for a Hyprland-only backtrace. | Another plugin's `.so` in the backtrace: no strike. Hyprland and system libraries only: a note in `ST/hl-crashes`, and a strike at the second such crash of the same id. | T9 fake world: `guard-report-hyprland-only`, `-other-id`, `-twice`, and the titlebars and log-tail cases. |
| IN-05 | (plausible, minor) A smoke test squeezed by a busy login can turn a timing miss into a strike. | Not fixed. | — |
| IN-06 | The overview's cursor override shared kill mode's group, so a close cleared the kill crosshair. | Our override is in the lowest group. | RV.IN-06. |
| T5 | The last frames of a close lacked the window's last pixel row and column (e short of 1 by 1e-5). | The big tile is the full output when less than half a pixel from it. | T5.plain-handover, plain-long-handover. |
| T5 | The switch cover came from a quarter-size texture. | Full-size textures for the growing tile and the cover. | T5.switch-handover, switch-cover. |
| T6 | Right-hand tiles, under the notifications layer, did not take clicks. | Layers 2 and 3 count by their input regions. | T6.tile-click-NESTED-1/2/3. |
| T6 | O22: a lone-Alt client toggled its menu. | A keyboard leave at open. | T6.lone-alt. |
| T6 | O21: no pointer leave at open; focus moved under `follow_mouse` 1. | A pointer leave at open; at the release only the pointer is refocused. | T6.leave, follow-mouse-0/1/2. |
| T7 | Hyprland logged "doesn't have FS handler assinged" 8-16 times when a window of a drawn tile closed. | `no_wobble` at the setprop level for windows that close while the tiles draw, taken back after. | T7.*-winclose, *-wsdestroy: no new log error. |
| T7 | The fuzz got "sendButton release on a non-pressed button": a button pressed before the open, released after the close. | The pointer leave waits for that button's release. | T6.held-button; T7.fuzz: no new log error. |

The M1 gaps closed in the same round:

- **a. Full-size wallpaper textures** for the tile that grows to full screen
  and for the cover. One per monitor, for the workspace that monitor will
  show: at most 59 MB at 5120x2880, plus one decoded image in flight per
  monitor. Decoded on their own thread, uploaded on the main thread. T5: the
  last overview frame and the first plain frame differ by at most 1 level,
  with and without a switch.
- **b. O21**, with keyboard focus kept at the close under `follow_mouse` 0, 1
  and 2 (T6).
- **c. Selection after a bind's switch.** It follows the new active
  workspace of the focused monitor (RV.gap-c). QML's `rebuild()` keeps the
  selected workspace by id instead (`Service.qml`), so this differs from QML.
  It matches how QML picks the selection when it opens.
- **d. Counts.** The dump's `hooks` line and `unload-counts` cover listeners,
  timers, tracked doLaters, key handler pushes, seat grabs, Lua functions,
  the hyprctl command and the bus event. T9 checks the counts of every build
  it unloads: nothing stays registered.

## Acceptance tests T1-T9 (design §11.2)

`accept.sh --quick` on `57f6883e9865` (counts are pass / fail / relative; the
evidence of each run is in `test/README.md`, "Runs on build 57f6883e9865"):

| test | status | done | missing |
|---|---|---|---|
| T1 latency | pass, latency relative (13 / 0 / 4) | cold after a load and after a config reload, 6 idle and 6 busy presses (a 60 fps mpv on 11 and 31) on 3 outputs: frames, the first frame after the key and its e. Key to the first overview frame, p95 per output: idle 3.5-5.8 ms, busy 9.5-16.8 ms (to its predicted presentation: 16.9-20.7 and 25.8-32.8 ms), within the limits in the harness | `--full` (25 + 25 presses) on this build; every absolute limit, which needs real vblank (§15.2) |
| T2 smoothness | pass, pacing relative (4 / 0 / 4) | 4 open-close runs: no interval over 1.5 refreshes inside the animations; delta-e at the predicted times within 10% of the curve on every frame (worst 0.3%); 4 double presses: 3 intervals over 1.5 refreshes, each a slow render of Hyprland's (12.7-13.8 ms; the plugin's draw 0.03-0.04 ms); the 2 s mosaics 100% at 1x | 20 runs of each (`--full`); the prediction error (O24) on real page flips (here p95 about 17 ms: "presented" is the commit) |
| T3 liveness | pass, rates relative (10 / 0 / 5) | mpv, foot, Chrome and conflogs in hidden tiles: first commit after the key 0.4-23.3 ms; at full rate in the light phase (mpv 60 commits/s, 0 drops; conflogs 1.00 per frame); no suspended configure while open; suspended again 2.4-2.6 ms after CLOSED; a pass-through switch and a window move while open (O23). With Chrome the outputs run at about 30 frames/s in the harness, so the rates there are relative | a Chromium `--app` window and an Electron app (not installed; Chrome stands in); the browser's rate on real hardware |
| T4 double press | pass (42 / 0 / 0) | a second press at 0, 8, 17, 50, 100, 150 and 300 ms and triples at 0, 50 and 100 ms (2 runs each): the end state in time, 0 px against the reference, nothing drawn after CLOSED, e continuous | 20 runs per gap (`--full`) |
| T5 handover | pass (19 / 0 / 1) | the last overview frame against the first plain frame: max channel difference 0 without a switch, 1 with one; the cover against the desktop that follows: max 2; 0 nested pre-blurs; a moved workspace's tiles on its new board. Relative: the background's slide against CLOSED | `--full` (10-24 runs per case) |
| T6 input and parity | pass (23 / 0 / 0) | 17 stand-ins of every bind shape fire while open (29 with `--full`); no key reaches a client while open, none stays held; lone Alt (O22); tile clicks on all three boards, right-hand tiles included; clicks over the bar, the dock, a notification card and empty space commit nothing; a click over a titlebars.so button commits the tile and keeps the window; a pointer lock given back at open; a grabbing popup; the pointer leave at open (O21); a button held across the open; drag and drop; keyboard focus kept under `follow_mouse` 0, 1 and 2; a screenshot shows the overview (O9); Socket2 events (O8) | every tile and all 29 stand-ins (`--full`) |
| T7 robustness | pass (32 / 0 / 0) | in CLOSED, OPENING, OPEN and CLOSING: a `bfcavaco-omaspaces` layer, a tile window closed, a workspace destroyed, a config reload, a lock, an unload, an output removed and back (O12), each followed by a clean state and no new log error; 12 wrong-typed or out-of-range options, each refused or replaced by a valid value with a message; a seeded fuzz of 250 key and 50 pointer steps (0 faults, no key left held); Hyprland exiting while open writes `clean-exit` and no crash report | the 1000 + 200 step fuzz (`--full`) |
| T8 performance | partial (3 / 0 / 8) | the 3 x 7 x 3 scene, `backdrop_blur` 1 and 2: the plugin's draw CPU per monitor-frame p50 118-123 us, p99 282-317 us (limits 500 and 1500 us). Relative: intervals, mosaic pacing and the summed render time, as Hyprland's own render of the three outputs takes 15.7-16.9 ms (p50) in the harness; GPU time is not measured (no timer queries in M1) | real hardware and GPU time: the second-VT run (§15.2); the `backdrop_blur` default (§11.2) waits for it |
| T9 build, load, recovery | pass (61 / 0 / 0 in the suite: fake and symgate; 75 of 75 with the real part on its own) | every branch of `load.sh` and `unload.sh`, the guard's verdicts included (our build, another plugin, Hyprland only once and twice); real loads in a nested instance; 20 successive ids; each build's unload counts: nothing left registered | `load.sh` and `unload.sh` against the live session (forbidden here); a real SIGSEGV crash report (the fakes copy the layout of real report 1364) |

M1's exit criterion is "T1-T9 pass in the harness". With `--quick` on
`57f6883e9865` nothing fails. What stays open is what the harness cannot
judge: T1's and T2's absolute timing and T8 need real vblank and GPU time (the
second-VT run, §15.2), and `--full` has not run on this build.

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
| O21 (must) | **pass** | On `57f6883e9865`: the client under the pointer gets a `wl_pointer.leave` at open (T6.leave); a button pressed before the open keeps its client until its release, then the leave follows (T6.held-button, no Hyprland error); keyboard focus is kept at the close under `follow_mouse` 0, 1 and 2 (T6.follow-mouse-0/1/2; the user's session has 1). Also: the grab holds; clients get no motion, button or axis while open; a pointer-locked client is unlocked at open (T6.lock); a grabbing popup is dismissed (T6.popup); a drag in progress at open ends cleanly (T6.dnd); a click on the tile over a titlebars.so close button commits and the window stays; clicks over the input regions of layers 2 and 3 never commit; the second click of a double click reaches nobody (RV.IN-02) |
| O22 | **pass, with the fallback** | A lone-Alt client (`conflog --lone-alt`) toggles its menu 0 times over an Alt+Up open and close: the focused client gets a keyboard leave at open (T6.lone-alt) and an enter at the close |
| O23 (must) | **pass, with a different fix** | The bus events (`workspace.active`, `window.moveToWorkspace`, `window.active`) fire *before* `updateSuspendedStates` in the same call, so a pass in the same call finds nothing. The plugin queues a tracked `doLater` pass at those events and at every key press, before the binds run. It wakes what Hyprland just suspended before the configures go out. Hidden clients saw only `suspended=0` while open. In the integration run, Super+2 while open: the later pass found 5 windows suspended and woke them |
| O24 | not measurable here | In the headless harness the prediction error is about one refresh by construction. This needs the second-VT run. The margin already comes from Hyprland's render times (`render_margin_ms = -1`) |
| O25 | partial | Cold start without shader warm-up: the first open after the load reached its first zoomed frame in 26.82 / 15.45 / 19.98 ms (headless). The warm p50 was 13.07 / 10.32 / 10.61 ms. Warm-up was not tried |
| O26 | seen, fallback planned | Windows are drawn at about 1/6 scale without mipmaps, so fine text aliases and shimmers during the zoom. The fallback, M2 tile framebuffers at 2x downsampled, is planned for M2 |

## Known gaps and deviations

- **Translucent windows in tiles.** They blur against the monitor's cached blur
  (the desktop behind), not the tile's own wallpaper. This is the price of no
  nested pre-blur (O19).
- **Textures after an output change.** The quarter-size textures of a monitor
  whose size, scale or rotation changed are requested by the sources watch,
  which runs every 3 s; until they arrive its tiles have no wallpaper texture
  of the new size.
- **The closing-window error's caller.** The fix for Hyprland's "doesn't have FS
  handler assinged" (T7) silences the wobble question of windows that close
  while the tiles draw. What asks that question once per frame after the render
  stages is not known; the conditions are measured (a blurred layer-1 surface
  in the tiles, wobble enabled, the overview drawn), see `src/render.hpp`.
- **Selection after a bind's switch.** It moves to the new active tile of the
  focused monitor, as QML's open picks it. QML's own rebuild while open keeps
  the selected workspace id instead, so a switch on another monitor leaves the
  selection where it is in both.
- **IN-05 (plausible, minor) is not fixed.** A smoke test squeezed by a busy
  login can turn a timing miss into a strike of a good build; the strike is
  cleared by hand (see `README.md`, Recovery).
- **`load.sh` is not in the autostart yet.** That needs the user's OK and a
  dotfiles commit (§15.4).
- **Mapped builds pile up.** Every unloaded build stays mapped until the session
  ends (`-z nodelete`): about 600 kB each (T9: a median RSS step of 608 kB per
  reload). This is irrelevant at one load per login, but it adds up in a long
  reload loop during development.
- **Harness noise.** These lines are not ours:
  - `CConfigWatcher: got an event for wd N`;
  - `setKeyboardFocus without a valid keyboard capability`;
  - `setPointerFocus without a valid pointer input`;
  - aquamarine's start-up errors on the sway host.
- **Hyprland's kill mode.** Hyprland 0.57.2 leaves kill mode with
  `setCursorFromName` and never unsets its own override, so the crosshair
  string stays in the override controller after Escape, with or without the
  plugin (it is not drawn).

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
native/test/accept.sh "$so" --quick    # T1-T9 (test/README.md), about 9 min; --full about 19 min
native/test/review_regress.sh "$so"    # the hardening round's checks (RV), about 40 s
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
2. **`accept.sh --full`** on this build (about 19 min).
3. **After the user's OK:** the live trial (§15.3), then the bind and autostart
   change in the dotfiles (§15.4-15.6).
4. **M2:** tile framebuffers (O2, O26), then the rest of the design's plan.
