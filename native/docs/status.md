# Omaspaces native: status after M1 in the harness

State on 2026-12-08, build `57f6883e9865`: the sources of commit 76d5627 (the
hardening round), unchanged since; later commits change docs and tests only.
Round A (commit b859cc4, section "Round A" below) changed the sources after
the first live trial; its numbers, and its acceptance run on build
`ce8873bc3c48` (the sources' own id), are in its own section. Every other
number here was measured on `57f6883e9865` unless a line names another. The
numbers of the build before it, `fcead38d6c1d`, are in this file's history
(commit 27ed524). Hyprland 0.57.2 on aarch64 (Asahi, GLES).

**Current build: `b6cc855d78ad`**, the sources of 4829b62 (Round A, the native
reorder M3a and the tile pictures M2 with their review fixes), accepted in the
harness on 2026-12-08: section "Final acceptance" below. It is the build of the
second live trial (`docs/live-trial.md`).

Everything below was measured in the nested test harness: a headless sway host,
a nested Hyprland, and outputs NESTED-1..3 at 2560x1440 @ 59.951 Hz. The first
live trial ran `57f6883e9865` (its feedback is section "Round A"); the runbook for
the next one is `docs/live-trial.md`. It runs only after the user's OK (design
§15.2-15.4).

In short:

- **M1 acceptance: pass in the harness.** On `57f6883e9865`:
  - `accept.sh --full`, T1-T9 with the counts of design §11.2: 222 checks pass,
    0 fail, 21 relative (18 min);
  - the smoke test (12 checks), T9 on its own (75 of 75) and the hardening
    checks (`review_regress.sh`, 11 of 11) pass;
  - every must-pass question the harness can judge passes: O1, O3, O5 (mpv,
    foot), O9, O12, O14, O19, O20, O21 and O23;
  - `-Wall -Wextra` is clean and `symgate.sh` passes.

  M1's exit criterion (design §12: "T1-T9 pass in the harness") is met.
- **What the harness cannot judge.** Absolute timing. In the harness a frame's
  "presented" time is its commit, not a vblank. That leaves open T1's latency
  limits, T2's prediction error (O24), and T8's render time, mosaic pacing and
  GPU cost. They are M1-live's exit criterion (§12: T1 and T8 pass on real
  vblank). `docs/live-trial.md` §5 measures them with `test/tools/trial_report.py`.
- **Found in the acceptance round:**
  - The Alt+Up bind of design §5.5 can open the native overview on the release
    of a press that closed the QML overview. Hyprland 0.57.2 runs a Lua bind
    again at the key's release when its press dispatched `global`. The plugin is
    not at fault. The runbook uses a guarded bind, tested in the harness (see
    "Known gaps").
  - "29 stand-ins" in the earlier versions of this file was wrong. The scene
    has 19 (`test/harness/scenes/standins.lua`), and T6 fires all of them.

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
    where Hyprland draws them, scaled into the tile (O1).
- **Liveness.**
  - The hidden workspaces of every board are woken at the toggle and pumped at
    60 fps.
  - Hyprland's suspension is re-asserted away after workspace and window events
    and at every key.
  - Suspension is handed back at CLOSED.
- **Keyboard.**
  - The focused client gets a keyboard leave at open and an enter at the close
    (O22's fallback): a lone-Alt client never sees the chord's Alt released.
  - Binds keep working while the overview is open: the 19 stand-ins of every
    bind shape in the user's config (`scenes/standins.lua`), with locked,
    release, non-consuming and pass-through binds among them.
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
  - `-Wall -Wextra` is clean over all 13 sources (a full `-O2` compile, checked
    again in the acceptance round).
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
  - `test/tools/trial_report.py`: the T1, T2, O24 and T8 verdicts from a timing
    log taken on real page flips.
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

## Acceptance tests T1-T9 (design §11.2)

`accept.sh --full` on `57f6883e9865`, 2026-12-08, one instance at a time
(`acceptance-t<n>-<pid>`), 18 min 14 s. Counts are pass / fail / relative.
The `--quick` run of the same build is in `test/README.md`.

| test | status | what passed | what stays open |
|---|---|---|---|
| T1 latency | pass, latency relative (13 / 0 / 4) | 3 presses cold after a load (each after an unload and a load), 3 after a config reload, 25 idle (every client frozen) and 25 busy (a 60 fps mpv on every active workspace), on 3 outputs. Every press opened on every output. The first frame begun after the key already shows the overview, and its e is within 10 % of the curve at its predicted time (worst 0.0 %). The latencies are in the table below | every latency limit, which needs real vblank. The idle margin looks thin: to the predicted vblank, idle p95 is 17.5-20.2 ms against 20.7 |
| T2 smoothness | pass, prediction relative (5 / 0 / 3) | 20 open-close runs and 20 double presses on 3 outputs: no presented interval over 1.5 refreshes inside the animations (1867 and 986 intervals, all at 1 refresh); delta-e at the predicted times within 10 % of the curve on every frame (1759 and 827 pairs, worst 0.4 %); the 2 s mosaics 100.0 % at 1 refresh | the prediction error (O24) on real page flips (here p95 16.6-17.5 ms, by construction) |
| T3 liveness | pass, rates relative (10 / 0 / 5) | mpv, a foot counter, conflogs and Chrome in hidden tiles, 10 opens. First commit with a buffer after the key: mpv 4.4-30.7 ms, foot 0.3-4.4 ms (limit 33.4). Light phase: mpv 60.0-60.4 commits/s, 1.00-1.01 per presented frame, 0 drops; conflogs and foot 1.00 per frame. No suspended configure while open (10 of 10 opens); suspended again 1.9-5.2 ms after CLOSED. A pass-through switch while open shows 32 and stays OPEN (O23); a window moved to 26 while open keeps its rate | with Chrome playing, the nested outputs run at about 31 frames/s, so mpv's 0.95-1.02 commits per frame, the 45-50 % drop growth and the browser's 20 fps (p50; target 50) are relative. Chromium `--app` and an Electron app are not installed (Chrome stands in) |
| T4 double press | pass (42 / 0 / 0) | a second press at 0, 8, 17, 50, 100, 150 and 300 ms and triple presses at 0, 50 and 100 ms, 20 runs each (200 runs): the right end state in time (every run at least 15.6 ms before its limit), 0 px against the reference (see "T4's corner flake" under Known gaps), nothing drawn after CLOSED, e continuous at the predicted times. Table below | - |
| T5 handover | pass (19 / 0 / 1) | 10 plain closes, 5 slow ones and 10 with a switch. The last overview frame against the first plain frame: max channel difference 0 without a switch, 1 with one. The first plain frames against the desktop: 0 and 1. Screenshots 0.6 s after CLOSED: 0. The cover against the desktop that follows: max 2. 0 nested pre-blurs; a moved workspace's tiles on its new board. NESTED-3 runs 47-53 frames/s during the close. Relative: the background's slide ends 0-19 ms before CLOSED | - |
| T6 input and parity | pass (23 / 0 / 0) | 16 stand-in chords and the non-consuming Escape fire once each while open, the Alt release bind too, and Ctrl+Alt+code:11 switches NESTED-3 while open; the focused client gets no key while open and none stays held; lone Alt (O22); every tile clicked on all three boards (5, 6 and 6) commits; clicks over the bar, the dock, a notification card and empty space commit nothing; a click on a tile over a titlebars.so close button commits and the window stays; a pointer lock is given back at open; a grabbing popup is dismissed; the pointer leave at open (O21); a button held across the open; drag and drop; keyboard focus kept under `follow_mouse` 0, 1 and 2; a screenshot shows the overview (O9); Socket2 `openlayer`, `omaspaces>>opened`, `closelayer` and `omaspaces>>closed` once per open and close, 34 opens (O8) | - |
| T7 robustness | pass (32 / 0 / 0) | in CLOSED, OPENING, OPEN and CLOSING: a `bfcavaco-omaspaces` layer (toggles declined while it is mapped), a tile window closed, a workspace destroyed, a config reload, a lock (3 of 3 keys reach the lock surface, nothing drawn while locked), an unload (a key and the pointer reach a client after it), an output removed and back (O12). Each is followed by a clean dump and no new log error. 12 wrong-typed or out-of-range options, each refused or replaced by a valid value with a message. A seeded fuzz of 1000 key and 200 pointer steps: 171 toggles, 43 commits, 0 faults, no key left held. Hyprland exiting while open writes `clean-exit` and no crash report | - |
| T8 performance | partial (3 / 0 / 8) | the 3 outputs x 7 tiles x 3 windows scene, Chrome on 8 workspaces, `backdrop_blur` 1 and 2, 20 open-close cycles and a 10 s mosaic each: the plugin's draw CPU per monitor-frame p50 120.5-121.7 us, p99 467-469 us, max 1.25 ms (limits 500 and 1500 us) | the rest needs real hardware. Here Hyprland's render of the three outputs takes 15.7-16.6 ms per refresh (p50, summed), so the 553-570 intervals over 1.5 refreshes, the mosaic's 0-1.6 % at 1 refresh and the summed render p99 of 29-31 ms (limit 10) describe the nested setup. GPU time is not measured (no timer queries in M1). The `backdrop_blur` default (§11.2) waits for real numbers: blur 1 and 2 behave the same here |
| T9 build, load, recovery | pass (75 / 0 / 0) | every branch of `load.sh` and `unload.sh`, the guard's verdicts included (our build, another plugin, Hyprland only once and twice); symgate; real loads in a nested instance; 20 successive ids: a median of 608 kB RSS per reload (limit 1 MB), threads 14, then 16 while loaded, then 14, fds 66 then 64; each build's unload counts show nothing left registered | `load.sh` and `unload.sh` against the live session (the trial); a real SIGSEGV crash report (the fakes copy the layout of real report 1364) |

Also on this build, the same day:

- **Smoke test** (`test/smoke.sh`): pass, 12 checks in 14 s.
- **T9 on its own** (`test/t9_load.sh`): 75 of 75 in 59 s.
- **Hardening checks** (`test/review_regress.sh`): 11 of 11 in 39 s.
- **O1 and O3 placement** (a scratch script on the M1 scene, OPEN, e = 0): see
  O1 and O3 below.
- **A dry run of the live trial** (`docs/live-trial.md`) in nested instances:
  - the runtime binds of step 3 and their QML fallback, with the plugin
    loaded, declining and unloaded;
  - `debug_timing` on and off at runtime, the marks and `trial_report.py`;
  - the dump health check;
  - a load and an unload each reload the config (a runtime bind made before is
    gone after).

  It found the bind problem below, and a bug in the first version of
  `trial_report.py` (fixed before its commit): without `--hz` it let
  `presented.py` measure the refresh from the presented intervals, which a
  slow scene halves.

### Latency (T1)

Key to the commit of the first frame with e <= 0.95, ms, p50 / p95 / max. In
brackets: to its predicted presentation, p95 / max. The limits (§11.2) apply on
real page flips: idle p95 <= 20.7 and max <= 37.4; busy and cold p95 and max
<= 37.4.

| presses | NESTED-1 (focused, most windows) | NESTED-2 | NESTED-3 |
|---|---|---|---|
| idle (25) | 2.6 / 4.4 / 9.0 (17.5 / 18.1) | 3.4 / 5.9 / 10.4 (20.2 / 21.5) | 4.2 / 7.2 / 11.6 (19.2 / 21.1) |
| busy (25) | 11.4 / 17.1 / 17.9 (32.5 / 33.0) | 10.0 / 17.0 / 18.1 (32.2 / 32.9) | 10.2 / 17.0 / 17.6 (32.7 / 33.3) |
| cold, after a load (3) | 18.3 / 19.2 / 19.2 (34.2 / 34.3) | 16.3 / 19.4 / 19.7 (32.3 / 32.5) | 16.3 / 16.9 / 17.0 (32.8 / 32.8) |
| cold, after a config reload (3) | 8.7 / 9.2 / 9.3 (24.7 / 24.8) | 13.5 / 15.2 / 15.4 (28.6 / 29.7) | 15.9 / 18.0 / 18.2 (34.0 / 34.3) |

How to read it:

- **Idle.** The first frame after the key commits within a few ms here. On real
  hardware the wait for the vblank comes on top (see above). If the plugin's
  prediction holds on real flips, idle p95 will be close to the bracketed
  17.5-20.2 ms, near the 20.7 ms limit.
- **Busy.** A flip is pending on every output, so the first zoomed frame comes
  one refresh later: about 32-33 ms to the predicted vblank, within 37.4.
- **Cold.** The first press after a load also lands about one refresh later
  than a warm one (O25).
- **The toggle.** It runs inside the key's own handling: its anchor is the
  key's stamp, 0.03 ms old at the median (1.1 ms at most, with vkbd's whole-ms
  key times).

### Double press (T4)

20 runs per row, all clients frozen, 3 outputs; each screen compared 0.6 s after
CLOSED with a desktop reference.

| second press after | e at the second press | end state | ends, ms after the last toggle | worst margin to the limit | differing px | draws after CLOSED |
|---|---|---|---|---|---|---|
| 0 ms | 0.997 | CLOSED | 0.1-17.8 | 15.6 ms | 0 | 0 |
| 8 ms | 0.885 | CLOSED | 8.8-15.6 | 26.4 ms | 0 | 0 |
| 17 ms | 0.768 | CLOSED | 33.4-43.0 | 26.1 ms | 0 | 0 |
| 50 ms | 0.397 | CLOSED | 117.0-122.5 | 27.9 ms | 0 | 0 |
| 100 ms | 0.122 | CLOSED | 183.9-188.4 | 21.2 ms | 0 | 0 |
| 150 ms | 0.034 | CLOSED | 200.6-204.5 | 24.7 ms | 0 | 0 |
| 300 ms | 0 | CLOSED | 202.1-209.0 | 27.7 ms | 0 | 0 |
| triple, 0 ms | 0.995 | OPEN | 283.8-289.4 | 26.6 ms | 0 | 0 |
| triple, 50 ms | 0.949 | OPEN | 267.4-274.2 | 27.2 ms | 0 | 0 |
| triple, 100 ms | 0.974 | OPEN | 274.5-290.1 | 18.9 ms | 0 | 0 |

### Cost

- **Plugin draw CPU per monitor-frame.**
  - T8's 3 x 7 x 3 scene: p50 120.5-121.7 us, p99 467-469 us, max 1.25 ms.
  - The M1 scene (the trial's dry run, 1106 draws): p50 23 us, p99 116 us;
    per output p50 17-29 us.
  - T8's limits: 0.5 ms p50 and 1.5 ms p99. This is CPU only; GPU time was not
    measured.
- **Hyprland's render while the overview is up** (begin -> post, summed over
  the 3 outputs per refresh).
  - The M1 scene: p50 3.1-3.7 ms, p99 8.9-10.1 ms; per output p50 0.6-2.1 ms.
  - T8's scene: p50 15.7-16.6 ms.
  - Both are nested renders. The live machine has one monitor.
- **Nested pre-blurs (O19).** 0 in 76,397 draws: T1-T8 of the `--full` run and
  RV. In the same draws: 0 draws into a snapshot or capture, and 0 fault,
  broken or watchdog events.
- **Reloads (T9).**
  - A median of 608 kB more RSS per reload: 576 kB file-backed, 32 kB
    anonymous. This is each unloaded id staying mapped (`-z nodelete`). The
    largest single step was 912 kB (1968 kB in the run of T9 on its own).
  - Threads: 14, then 16 while loaded, then 14 after the last unload.
  - File descriptors: 66 before, 64 after.

## Hardening round (build `57f6883e9865`)

The review of `fcead38d6c1d` (lifetime, render and input reviewers, each finding
checked again by a skeptic) and the first runs of the acceptance tests found the
problems below. All are fixed in `57f6883e9865` except IN-05. The last column is
the check that shows the fix: `test/review_regress.sh` (RV), the acceptance tests
or T9; where the harness cannot show it, why. RV passes all 11 checks on
`57f6883e9865` (run again in the acceptance round). On `fcead38d6c1d` its 9
finding checks and gap c all fail (RR-04's by construction: that build's dump
has no cursor redraw counter).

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
| IN-05 | (plausible, minor) A smoke test squeezed by a busy login can turn a timing miss into a strike. | Not fixed. | - |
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
- **c. Selection after a bind's switch.** It follows the new active workspace
  of the focused monitor (RV.gap-c). QML's `rebuild()` keeps the selected
  workspace by id instead (`Service.qml`), so this differs from QML. It matches
  how QML picks the selection when it opens.
- **d. Counts.** The dump's `hooks` line and `unload-counts` cover listeners,
  timers, tracked doLaters, key handler pushes, seat grabs, Lua functions,
  the hyprctl command and the bus event. T9 checks the counts of every build
  it unloads: nothing stays registered.

## Round A (build `eee7d74a32be`): the first live trial's feedback

The user ran `57f6883e9865` live on 3 outputs (2560x1440 @ 59.951, blur 12 x 4,
the Omasense cards as a bottom layer with an animated blur rule, wobble on) and
reported: (1) the active tile keeps its zoom when navigating, and navigation
zooms lost smoothness; (2) the tiles' pictures got a bit pixelated; (3) tiles
cannot be reordered by dragging; (4) the zoom into a tile at a commit looks
like it lost frames. Round A addresses (1), (2) and (4); (3) is M3a (design
§9.6), merged after Round A (below). Not yet confirmed live.

What changed and why:

- **A1, the cost (1, 4).** Hyprland gives a layer-0/1 surface with a blur rule
  the live-blur path in every tile, and each live blur re-blurs the whole
  output: with the cards in 5-6 tiles, about ten live blurs per output frame,
  which held the overview near 30 fps per output. The plugin now turns the
  blur rule off (setprop level, restored by the end of each render) around its
  own layer calls in small tiles and, while it draws over them, for the
  desktop's layers 0/1 (design §7.6). The big tile keeps the blur, weighed by
  e. Cost: the cards in small tiles are unfrosted (D11), the one visible
  difference from `57f6883e9865` at rest. **The user should choose** between
  this and an interim frost (D11) before the next live trial; crops:
  `/tmp/claude-1000/s/390765279229/scratchpad/roundA/review-visual/out/rest-t31-ab.png`
  (top `57f6883e9865`, bottom Round A).
- **A2/A4, the zoom (1).** One zoom timeline per tile (QML's `Behavior on
  scale` per delegate), cleared at each open; the origin is a plain tile at
  OPEN, so the active tile no longer keeps or regains a zoom; QML's draw order;
  every close drops the selection's zoom (QML's `entering`); a commit's target
  leaves its zoom as it grows.
- **A3, an arrow during the open.** The open ends within 80 ms of the select
  (counted from now, not from the key's time), so the still-enlarged origin no
  longer covers the neighbour that zooms in for 3-4 frames.
- **A5, the pictures (2).** Full-size wallpapers: an LRU of 3 textures per
  monitor, the upload deferred until the selection has stood 100 ms while open
  (a commit's at once; none after an Escape), decoded images freed at CLOSED.
  Point (2) has a second cause, the quarter-size thumbnails in tiles (QML
  samples full-size pictures); that is M2's picture-quality round (T12).

Numbers (harness, shared host; T10 is new, `test/t10_smooth_live.sh`):

| | `57f6883e9865` | Round A |
|---|---|---|
| navigation intervals over 1.5 refreshes (T10, interleaved A/B) | 278/281, 264/273 | 0/522, 0/522 |
| Mesa driver-thread CPU per output frame (nav + repeat) | 5.79, 5.95 ms | 0.22, 0.33 ms (0.20 on `eee7d74a32be`) |
| key wait p50 | 37-50 ms | 0-12 ms |
| selection zoom progress in its first frame | 0.82-0.88 (a pop) | 0.37-0.53 (an OutBack rise) |
| first CLOSING frame's e | 0.65-0.92 | 0.05-0.61 (depends on the prediction lead) |
| arrow 150 ms into the open (scene m1) | origin over the neighbour 3-4 frames, up to 33 px | 1 frame, up to 26 px |
| resident memory after navigating every tile | | +118 to +134 MB (textures LRU; decoded images now freed at CLOSED) |

Under the same contention a reviewer measured 48-54 fps per output for
navigation against 20-31 fps, and OPEN at rest 51.6 against 11 fps. The close
(complaint 4) renders no cheaper than before (CLOSING render p50 5-6 ms in
both builds); it gains from the shorter key wait and the smaller jump at its
first frame. T10's `intervals-closing` now judges it on its own (0/236 on
`eee7d74a32be`); it must be confirmed at 60 fps on 3 outputs live.

Battery on `eee7d74a32be` (nested, rF prefix): smoke PASS, T10 PASS (rc 0),
T5 18/0 (2 relative), T4 42/0, T6 23/0, T7 --quick 36/0, review_regress 11/0.
T10 is a gate only on an idle host (load it cannot see, such as the live
session's GPU, slows every state alike); accept.sh runs it up to three times.
T5's switch-cover can miss its tolerance by 1-13 levels on the newly focused
window's border, whose colour animation still runs; this flake shows with
`57f6883e9865` too (1 of 3 runs).

### Acceptance run (build `ce8873bc3c48`, 2026-12-08)

The sources of b859cc4 built without a salt, one instance at a time, no other
nested Hyprland on the host (`aca-t<n>-<pid>`). Counts and the comparison with
`57f6883e9865` are in `test/README.md` ("Runs on build ce8873bc3c48").

- **Pass.** `accept.sh --quick`: T1-T9 pass (T1 13/0/4, T2 4/0/4, T3 13/0/2,
  T4 42/0/0, T5 19/0/1, T6 23/0/0, T7 36/0/0, T8 3/0/8, T9 61/0/0).
  `accept.sh --full` for T2, T4, T5, T7 and T10: 5/0/3, 42/0/0, 19/0/1,
  36/0/0 and 38/0/1 (T10 at its first attempt). `smoke.sh` 12 checks,
  `review_regress.sh` 11 of 11, `t9_load.sh` 75 of 75.
- **Nothing regressed against M1.** T1's latencies and T2's 0 late intervals on
  scene m1 are unchanged; T4, T5 (handover max 0 plain, 1 with a switch, the
  cover 1), T6 and T7 pass as before.
- **The live-scene pacing improved as `smooth.md` predicted** (the live blur
  in every tile was the cause, not the nested setup):
  - T3, live scene with Chrome and mpv: 59.7-60 frames/s per output while
    open, against 31-32; mpv's frame-drop growth 0 % against 46-50 %; the
    browser 60 fps against 20; its rate checks now pass instead of RELATIVE.
  - T8, 3 x 7 x 3 scene: 2, 2, 2 (`backdrop_blur` 1) and 0 (2) intervals over
    1.5 refreshes in the animations, against 41-47 per output; mosaics
    99.6-100 % at one refresh, against 0-2.4 %; summed render per refresh p50
    7.5 / 5.4 ms against 15.5 / 17.2 (smooth.md's target: at most 12).
  - T10 `--full`: 1 of 6028 intervals late, 0 of 588 while CLOSING (complaint
    4 in the harness), driver thread 0.22 ms and main thread 2.38 ms of CPU
    per output frame, key wait p50 0 ms.
- **Two T10 checks were wrong, not the build** (fixed in 4e0bc94; the
  `--quick` attempts all failed them, the `--full` run used the fixed ones).
  The first CLOSING frame's e is the curve at the frame's predicted
  presentation, 9-10 or 25-29 ms after the key here depending on its phase, so
  it came out 0.17-0.19 or 0.45-0.50 against a 0.4 limit: T10 now judges the
  wait from the key to that frame (6-11 ms here; 37-72 ms on
  `57f6883e9865`), and reports e. The arrow's own first frame during the open
  showed the origin over the neighbour by 23.9-24.6 px against 12, which
  design §8.5 allows (about 25 px): it is now judged apart (30 px).
- **Still open.** The live check on 3 outputs; the user's choice on D11; the
  commit-upload case with a cold texture (T10's mid-commit target was in the
  LRU again: "none"); point (2)'s thumbnails (M2) and point (3)'s drag (M3).

## Reorder, M3a (branch `worktree-wf_4c6c9302-cf4-3`, build `67cd90d1e500`)

Drag-to-reorder and Shift+arrows in the native overview (design §9.6), committed
by renumbering workspaces with `Config::Actions::changeWorkspaceID`. Delete stays
QML's (M3b). Not yet run live. Merged into main after Round A (see "M3a merged
with Round A" below).

Decisions taken for the user (design §8.5 D12-D15): QML's visuals and
semantics; renumbering instead of window moves; Escape during a drag cancels
the drag only and the overview stays open; Alt+Up during a drag closes without
a reorder; every other key during a drag is swallowed; guests and Omarchy's
merged ids are neither movable nor passable, and their press stays a click;
a drop over a gap or off the board keeps the last target (QML); the plugin
rewrites `workspace-backgrounds.json` (atomic, unknown fields kept). D12 (the
keys during a drag) differs from QML and waits for the user's OK.

Fixes after the review of `4ea1651` (build `67cd90d1e500`, design §9.6):

- The renumbered active tile no longer brightens at the renames: the texture
  that replaces the live layer was drawn at α 1 instead of the live path's
  0.9 (a 10 % step on every reorder that renumbered the active workspace). A
  big tile's texture now follows 1 − 0.1·(1 − e), which also makes M1's
  switch-close continuous. The dump's `drawn` lines carry `wall_a`.
- A tile pressed and dragged while the previous move settles (within 200 ms
  of a drop or a Shift+arrow) is picked up, as in QML; before, the whole
  gesture was lost (no lift, and the release was not even a click). The
  tiles keep their glides and the previously moved tile its scale's way back.
- A close while the tiles glide (the double Escape: cancel, then close; or a
  close right after a drop) lets them glide on during CLOSING instead of
  snapping them home on its first frame (about 110 px in the review's
  capture). A drag or a queued commit at a close is dropped and glides home.
- A held Shift+arrow moves the tile again after each settle (QML gets Qt's
  auto-repeat); before, it moved once.
- Not changed: a move that turns an extra tile into a placeholder still
  shrinks the board in one step after the commit (as QML; design §9.6, known
  effects), and D12.

T11 (`test/t11_reorder.sh`, 34 checks) on `67cd90d1e500`: 34 pass, drag-frames
against the second before (other agents shared the GPU; two earlier runs that
overlapped this round's T6 and T7 gave it RELATIVE, with slow frames spread evenly
and none next to the commit). Interleaved with it, the same T11 on
`a5f2ce8a5ef6` fails exactly the four new checks: drag-active-pixels (1.13 %
of the active tile's pixels changed at the renames, +0.24 levels on average;
0.01 % and −0.002 with the fix), drag-in-settle, close-in-settle and
shift-repeat; its drag-frames was RELATIVE with the same worst intervals over
the drop (33.0-34.1 ms against 32.8-33.2 ms). `8e5ff2a14a37`, the same
sources but for the superseded tile's index remap at a commit, passed all 34
too. The earlier 28 checks on `a5f2ce8a5ef6`: 27 pass, 1 relative.

- A click and a press-release 8 px apart still switch; no drag starts.
- Mid-drag, the dragged tile is drawn last at 0.92 of a tile, centred under
  the pointer; 11 and 12 are drawn one place to the right; the selection is 13;
  the cursor is the closed hand.
- The drop of 13 onto 11's place: 13's windows on 11, 11's on 12, 12's on 13,
  every window's position and size unchanged (a custom split included), the
  focus unchanged, the overview OPEN, no button left taken. Socket2 carried
  exactly 4 `changeworkspaceid` events (11→20, 13→11, 12→13, 20→12) and no
  window, focus or workspace event; a Lua counter saw no
  `window.move_to_workspace`, `workspace.created` or `workspace.removed`.
- The instance's `workspace-backgrounds.json` is re-keyed with `desktop`
  updated, other entries unchanged, still valid JSON.
- The renumbered active tile shows the live wallpaper layer before the renames
  and the texture after them; a close right after a commit that renumbered the
  active workspace is held for the cover (950 ms here).
- A framecap of NESTED-1 over the drop (clients frozen, 40 frames, 13 or more
  on each side of the renames): no one-frame flip or ghost, and the picture
  settles.
- The commit takes 0.25-0.4 ms on the compositor's thread (the JSON 0.2-0.3 ms,
  3-4 renames 27-58 µs). With an fsync the JSON write alone took 8.8 ms and a
  frame was lost on two outputs, so the write has no fsync (design §9.6).
- Frame intervals of the 3 outputs from 0.3 s before the drop to 1 s after:
  RELATIVE. Other agents shared the GPU (load average 5-7) and frames over
  1.5 refreshes were spread evenly before and after the commit; none was next
  to it. Judge it again in an exclusive run.
- Escape mid-drag: no event, the tiles glide back, OPEN, the release swallowed.
  Shift+Left and Return mid-drag: swallowed.
- Shift+Right swaps 11 and 12 (3 events, windows and sizes kept); Shift+Down
  with no place below does nothing.
- The guest 27 cannot be picked up and is never a target; with 13 in the
  instance's merged records, 13 cannot be picked up and 14 cannot pass it.
- `debug_reorder_fail_step = 2`: the second rename fails, the first is rolled
  back; windows, workspaces and the JSON bytes as before, `failures=1`.
- Alt+Up, NESTED-1 removed and an unload, each mid-drag: no event, no crash,
  no button left taken, nothing of ours left registered after the unload; a
  reload then switches by click.
- (`67cd90d1e500`) The active tile's pixels at place 1 are the same in the
  frames before and after the renames (framecap). One gesture that drops a
  tile and 100 ms later drags another: both commit, the second picked up with
  the glides carried, every window where the two moves put it. Escape then
  Escape 70 ms later: SETTLE still 50 ms into CLOSING, the glide ends 130 ms
  into the close, no abort, no event. Shift+Right held 1.5 s: 4 shifts, each
  committed, the selection on index 4.

Regressions on `67cd90d1e500`: smoke.sh PASS; T4 --quick 42 of 42; T6 --quick
23 of 23; T7 --quick 32 of 32; review_regress.sh 11 of 11 (RR-01: 48 source
draws). smoke.sh and T4, T6, T7 the same on `8e5ff2a14a37`.

Regressions on `a5f2ce8a5ef6` (other agents' instances running at the same
time): T4 --quick 42 of 42; T6 --quick 23 of 23;
T7 --quick 32 of 32; smoke.sh 12 of 12; review_regress.sh 11 of 11 in two of four runs. The
other two missed only RR-01's "the source keeps drawing" (29 and 15 draws in
its second, want 30) under contention; in interleaved runs with the baseline
`57f6883e9865` both builds drew 31-33 and passed (RR-01 drags no tile).

Open for M3a:

- D12 needs the user's OK (design §8.5): Escape mid-drag cancels the drag and
  keeps the overview open, Return mid-drag is swallowed; QML closes (Escape)
  or switches (Return), and lands the move at the release.

- The Quickshell model probe of the O17 review (a nested Quickshell reading
  Hyprland.workspaces and toplevels) is not part of T11 yet; the review's own
  run showed the shell following the renames.
- bfcavaco.background still slides on the new id, even for the same image;
  the texture cover hides it only inside the overview (design §9.6 step 7).
- Omarchy's workspace-modes and per-id layouts do not follow a renumber
  (harmless while none are saved).

## M3a merged with Round A (build `66096ea5d270`, salted test build)

The reorder branch (`4ea1651`, `b13d9ce`) merged into main after Round A. What
the merge had to reconcile, beyond the text:

- **planFrame.** Round A's model stays (draw order by index, the zoomed
  selection above, the big tile only while OPENING and CLOSING, per-tile zoom);
  M3a's `applyToPlan` runs after it as before. The big tile's texture alpha is
  M3a's `1 - 0.1·(1 - e)`, which agrees with Round A's `liveWallDim` (0.1 at the
  tile's size, 0 full screen): a commit target that shows a texture no longer
  steps from 0.9 to 1 at the first CLOSING frame (design §8.5, "Known").
- **The commit's id-keyed state (runCommit step 3).** `selPrev` is gone; the
  per-tile zoom timelines (`tileZoom`, keyed by monitor and id) follow their
  tiles through the renames, then `reconcileZoom` runs (the active tile may
  carry another id). T11's timing log shows the selected tile at zoom 1.09 on
  both sides of a Shift+arrow rename (old id, then new id), no restart. The
  full-size wallpaper LRU is keyed by file and size; its ids, which only label
  it, are relabelled (textures, decoded pixels, pending requests).
- **Draw dump.** `drawn` lines carry both `wall_a` (M3a) and `z` (Round A).
- **Decisions.** M3a's were D11-D14 on its branch; on main they are D12
  (Escape during a drag, awaiting the user's OK), D13 (guests and merged ids),
  D14 (Delete stays QML's) and D15 (renumbering). Round A's old D13 (no reorder
  until M3) is gone; its known items are listed unnumbered.
- **Tests.** `accept.sh` runs T1 ... T8, T10, T9, T11. On `66096ea5d270`
  (quick): smoke PASS; T11 34/0; T4 42/0; T5 19/0 (1 relative); T6 23/0;
  T7 36/0; T10 26/0 (1 relative); review_regress 11/0.

## M2 tile pictures (build `269a9d3ad127`, salted test build `m2i-5`)

The user's feedback on `57f6883e9865` (pixelated tiles, the zoom on entering a
tile losing frames) and the M2 design with its review are resolved by tile
pictures (design §7.8): every small tile is a picture rendered at 4x the tile,
stored at 2x with mipmaps and drawn as one rounded trilinear quad, rendered
again only when its stamp changes. `plugin:omaspaces:tile_pictures = 0`
restores the direct path at runtime.

What the review asked for, and how it is resolved:

- **Frost mask needs a stencil.** Canvases are monitor-sized work buffers from
  Hyprland's pool (they carry the monitor's stencil), content in the top-left
  corner, reduced 2:1 into the stored picture. The cards go through Hyprland's
  own stencil path (`blurredBG` with `DISCARD_ALPHA`). T12.frost checks that
  nothing outside the card boxes is frosted.
- **Stale pictures during the reveal.** A picture not made for this opening is
  made before its tile shows (at once for a drawn tile, within the budget while
  the big tile covers it); the card snapshot is taken per opening. T12.stale-closed
  (a terminal closed on a hidden workspace while closed is gone at OPEN, and the
  pictures render before the first OPENING draw) and T12.stale-open (a window
  opened on a hidden workspace shows within 0.3 s).
- **Re-keying after M3a's renumber.** Pictures are keyed by the CWorkspace
  object, which `changeWorkspaceID` keeps; a weak reference drops the picture
  when the workspace goes. T12.renumber: after Shift+Left each tile shows the
  workspace now at its id.
- **Frost vs Round A's blurW.** With frosted pictures the big tile keeps its
  live blur in full (`blurW = 1`, `blur_full=1` in the draw line; T10's
  blur-weight check follows it), and near the slot its picture covers the canvas
  (alpha 1 - e/0.1), so the hand-over is frosted to frosted.
- **Cap smaller than the visible tiles.** The cap counts only pictures that are
  not on the board's plan this frame; a visible picture is never evicted.
- **Minors.** The canvas draws and the stamp hash the same wallpaper texture
  (the full-size one when resident, else the quarter-size one; the frost uses the
  quarter-size one); no_screen_share boxes fade out with e on the big tile, so
  T5's exact ends hold; cost measured against Round A + M3a in the same instance
  (below); a zoomed tile is its z = 1 picture magnified (T12.zoom-picture).
- **Decision D11** (recorded for the user in design §8.5): frosted cards in
  small tiles, from the tile's own wallpaper, a snapshot per opening (QML
  parity); `tile_pictures_frost = 0` gives Round A's unfrosted cards back.
  **D16:** no_screen_share windows are black boxes in tiles.

Measurements (3 x 2560x1440, blur 12 x 4, moving blurred Omasense stand-ins,
interleaved `tile_pictures` 0 and 1 in one instance; other agents' instances
may share the GPU):

| phase | direct path: fps/mon, long intervals | pictures: fps/mon, long intervals | GPU pass p50 / p90 / max ms (glFinish, diagnostic), direct -> pictures |
|---|---|---|---|
| rest | 59.4, 0/1610 | 59.5, 0/1613 | 4.65 / 6.05 / 10.4 -> 4.69 / 5.83 / 13.6 |
| navigation | 59.3, 0/1683 | 59.4, 0/1698 | 4.68 / 6.05 / 9.4 -> 4.71 / 5.92 / 10.3 |
| drag (M3a, cancelled) | 59.4, 0/1316 | 59.4, 0/1315 | 4.66 / 6.07 / 9.0 -> 4.72 / 5.92 / 9.1 |
| open | 56.7, 0/494 | 56.9, 1/491 (30 ms) | 4.82 / 6.20 / 8.1 -> 5.31 / 6.50 / 16.7 |
| close | 58.7, 0/424 | 54.6, 0/387 | 5.91 / 6.57 / 11.3 -> 6.09 / 7.92 / 11.4 |

Without glFinish (runs b5, 3 interleaved rounds) every phase holds about 60 fps
per output on both paths; Round A's own build `ce8873bc3c48` in the same scene
(run ra, sequential): rest 59.4, navigation 59.3, open 56.9. With pictures the
open's first frame renders the pictures of the visible tiles and the card
snapshot (about 1 ms of GPU per picture; the frame's pass 10-17 ms against 6-8
on the direct path), and the close pays the big tile's canvas (p50 +0.2 ms, p90
+1.3 ms). Both stay inside the refresh here, but they are the open items for the
live trial (below). Per picture render 0.03 ms of CPU at the median. Evidence:
`~/.cache/omaspaces-harness/m2i-b5`, `m2i-b6`, `m2i-ra` (`out/m2b/stats.txt`).

Tests on `269a9d3ad127` (quick): smoke PASS; T4 42/0; T5 19/0 (1 relative);
T10 26/0 (1 relative); T11 33/0 (1 relative; its drag-active-pixels mean limit
is 0.1 level since M2, measured -0.07 with no pixel over 4 levels, the bug it
guards was +0.24); T12 13/0 (1 relative); review_regress 11/0. On
`26625e3f86c8` (the same but for the canvases' wallpaper texture): T1 13/0,
T2 5/0, T3 13/0, T6 23/0, T7 36/0 (output removal and unload in every state),
T8 3/0, T9 61/0, T10 26/0 after one retry (z-continuity 0.0618 against 0.056
once, on a frame at regular pacing). T12 on pictures: text tiles 37.2 / 42.3 /
42.2 dB (direct 27.3 / 32.5 / 32.5), OPEN = rest = reopen 99 dB, no_screen_share
red pixels 0 on both paths (57f6883e9865: 32975), 13 pictures 51 MB with three
boards open, 0 pictures 10 s after a close with keep_ms 4000.

Open: the live run on 3 outputs (frost look by eye, cost of the open's first
frame and the close on real flips); real Omasense; D11 and D16 await the user.

## M2 review fixes (build `9c4f47d2f45a`, salted test build `fxb-5`)

Three reviews of `f051985` (tile pictures, the merge of M3a with Round A) asked
for these changes; all are on main:

- **The big tile's cards while it zooms.** f051985 kept their full live blur
  (`blurW = 1`): Hyprland's kernel is the desktop's in pixels, so at the tile's
  scale it reached past the tile into the scrim and the neighbours, and the
  cards were about 19 levels darker, with seams, for the whole zoom. Now the big
  canvas renders its live layer 1 without blur into a monitor-sized ARGB buffer
  and draws it back through the stencil path with the frost of the tile's own
  wallpaper at the tile's box, as a picture does (`tilefb::addBigCards`, dump
  `big_cards`). T12.big-cards: the first card of tile 23 held at e 0.5 / 0.25 /
  0.1 is within 0.2 levels of the desktop's (74,25,34); `269a9d3ad127` 16-21.
- **Stale pictures after animated changes.** The stamp now changes on every
  frame while any animated variable of a window of the workspace runs (read
  from Hyprland's animation manager once per `decide`), so a border fade, a move
  or a close is followed (hz-capped) and the settled state renders once more.
  The layer-1 set hashes each card's blur and no_screen_share rules.
  T12.stale-anim (focus while OPEN, focus just before an open, a move while
  OPEN, each 1.5 s later against a forced render): 99 dB; `269a9d3ad127`
  30.6-34.4 dB on the focus cases.
- **no_screen_share in the zoom and on layers.** The big tile keeps the black
  box opaque, its surfaces dropped, until e ≥ 0.999 (f051985 faded it with
  1 - e, so a capture showed the window at intensity e), and layer surfaces with
  the rule are hidden like windows on every path (pictures, the card snapshot,
  the direct path, the big tile). T12.nss-zoom: 0 red pixels at e 0.9 / 0.5 / 0.2
  where the big tile draws a floating no_screen_share mpv (`269a9d3ad127`:
  35900 / 69975 / 0); T12.nss-layer: a no_screen_share bottom layer adds 0 red
  pixels to NESTED-1's tiles on both paths (`269a9d3ad127`: +6700). D16 records
  the on-screen step at the last frame of a close.
- **Cold and idle opens.** Frosts live for the session (one per wallpaper
  texture, 0.9 MB each), dropped with their texture, at a config reload and at
  unload; f051985 rebuilt every one (a monitor-sized 12 x 4 blur) in the first
  frame of every open after `keep_ms`.
- **The renumbered active's full-size wallpaper (merge).** A reorder's request
  for it is held (`wantFull(..., hold)`): a later plain request of the monitor
  (the commit's own select) no longer displaces it, and it is uploaded when a
  close asks for it: `beginClose` asks with `now` for every monitor in
  `g->switched`. A request made before the first asset read applied is kept and
  asked again by `apply()`. T11.close-full: Shift+Left with the selection hidden,
  then Escape: 11 of 11 close frames from e 0.5 draw the full-size wallpaper
  (`269a9d3ad127`: 0 of 10). T11.shift-zoom checks the merge's zoom remap.
- **Minors.** Every config reload drops the frosts; frosts are freed with the EGL
  context current; a GL error pending before `glGenerateMipmap` is counted
  (`gl_errors`) and logged once; design.md's stale D11 sentence; D17 records that
  Shift+arrows and drags are not taken during OPENING (QML takes them); the
  memory cost is documented (design §7.8, risk 11).
- **Not changed.** The first open after a load or a config reload still builds
  the frosts in its first frame (below). Windows with a blur rule keep their
  live blur in the big canvas. The close's first frames: equal to Round A in
  the bench below, so nothing was changed there.

Bench (`fxb-ab1`, 3 x 2560x1440, blur 12 x 4, moving blurred Omasense stand-ins,
3 interleaved rounds, keep_ms 3000 and 10 s idle so pictures expire before each
idle open; worst of the first 3 presented intervals per monitor, mean / max, ms;
long intervals over 25 ms):

| phase | this build | same, pictures off | `269a9d3ad127` | Round A `ce8873bc3c48` |
|---|---|---|---|---|
| idle open | 19.4 / 25.4, 1 long | 18.4 / 20.5, 0 | 22.5 / 36.3, 5 | 18.5 / 20.5, 0 |
| cold open (first after load) | 28.4 / 44.4, 5 | 20.2 / 23.4, 0 | 25.9 / 40.3, 5 | 22.5 / 26.7, 2 |
| warm open | 19.5 / 21.7, 0 | 19.3 / 22.3, 0 | 21.3 / 25.6, 1 | 18.5 / 21.0, 0 |
| close (Escape) | 18.7 / 20.4, 0 | 19.2 / 20.7, 0 | 18.4 / 20.5, 0 | 18.7 / 20.9, 0 |
| enter (Return) | 19.1 / 22.0, 0 | 19.2 / 22.7, 0 | 18.9 / 20.4, 0 | 19.6 / 22.3, 0 |

GPU time (drm fdinfo, ms per s) is lower than Round A in every phase (for example
idle open 528 vs 601, close 560 vs 614). The nested Hyprland's GPU memory while
open is about 1.19 GB against 1.06 GB for Round A (1.6 GB right after a cold
open, against 1.39). Evidence: `~/.cache/omaspaces-harness/fxb-ab1/out/ab`
(`stats.txt`), the bench ran `9ac066658bc9`, the same render code as this build (which
adds only the held wallpaper request).

Tests on `9c4f47d2f45a` (quick, `~/.cache/omaspaces-native/accept/20261208-203555-quick.log`):
smoke PASS; T1 13/0, T2 4/0, T3 13/0, T4 42/0, T5 18/0, T6 23/0, T8 3/0, T9 61/0,
T10 26/0, T11 35/0 (1 relative: drag-frames, no upload near the drop), T12 17/0;
T7 35/1 in the suite (`CLOSED-winclose`: Hyprland's own "doesn't have FS
handler" log error, seen before in 7 of 20 earlier accept logs; the overview was
CLOSED, so nothing of ours drew) and 36/0 on its rerun; review_regress 11/0.
The new checks fail on `269a9d3ad127` (T12 big-cards, nss-zoom, nss-layer,
stale-anim; T11 close-full) and pass here.

Open: the cold open after a load or a config reload (frosts and fresh buffers
in its first frame; 5 intervals over 25 ms in 3 rounds here); the live run on 3
outputs; real Omasense; D11, D12, D16 and D17 await the user.

## Final acceptance (build `b6cc855d78ad`, 2026-12-08)

The sources of 4829b62 (Round A, M3a and M2 with the review fixes) built without
a salt; one instance at a time (`acb-t<n>-<pid>`), no other nested Hyprland.
The host was contended from 21:07 by an ollama `llama-server` running a model on
the GPU (not ours, left alone); the evidence below separates its stretches from
the quiet ones by its journal. Counts and the comparison are in
`test/README.md` ("Runs on build b6cc855d78ad").

- **Pass, with no regression found.** `smoke.sh` 12 checks; `accept.sh --full`:
  T1 13/0/4, T2 4/0/4, T4 42/0/0, T5 19/0/1, T6 23/0/0, T7 36/0/0, T8 3/0/8,
  T9 75/0/0 (fake, real, symgate), T11 36/0/0, T12 17/0/1; `review_regress.sh`
  11/0. T3 12/1/2 and T10 (three attempts) failed checks that an interleaved A/B
  against Round A's `ce8873bc3c48` explains:
  - T3.mpv-first (39.7 ms in one open of ten against 33.4) sits at its limit:
    mpv commits one of its own frames after its first frame callback, which the
    plugin sends at the toggle (code unchanged since Round A). Round A's build
    failed it in both A/B runs (34.6, 37.5 ms), this one passed both.
  - T10's failures came from cases that overlapped the model's requests; the
    one A/B run with none during it was this build's: 38/0/1, 5 late intervals
    in 6043 (Round A's acceptance: 38/0/1, 1 in 6028).
  - T8 (first `--full` run of these builds): quiet stretches 0.2-2.4 % late
    intervals in the cycles with either build and 0 in the mosaics; the
    contended ones 20-70 % with either.
- **Against M1 (`57f6883e9865`) and Round A**: T1's latencies and T2's 0 late
  intervals unchanged; T5's handover exact (max 0 plain, 1 with a switch, the
  cover 1); T3's liveness as Round A (mpv 59-60 commits/s, 0-1 % drops, 60 fps
  browser); T11 and T12 pass every check in `--full`.
- **Known, not new.** The first open after a load or a config reload builds the
  frosts and every picture in its first frame (M2 review fixes, open): under
  the contended GPU, T8's first cycle had 3-5 intervals of 96-126 ms.
- **Fractional scale by hand.** The live monitors are two 3840x2160 at scale
  1.5 and one 2560x1440 at 1. With NESTED-1 and NESTED-3 at 3840x2160 scale 1.5
  in a nested instance, open, arrows, Return, and open with Escape work, with no
  log error or fault, and the pictures are sharp and in place; picture memory
  184 MB (94 MB at scale 1). No test of the suite covers it (M4).
- **For the user's next live trial** (`live-trial.md`, updated for this id and
  the three monitors): the four points of the first trial, the cards' frost
  (D11), the keys during a drag (D12), `no_screen_share` in the zoom (D16) and
  no reorder during the open (D17) all await the user. Not tested: real
  Omasense, real page flips on 3 outputs, fractional scale beyond the check
  above.

## Open questions O1-O26 (design §14)

Must-pass questions are marked (must). "Measured on `fcead38d6c1d`" marks
evidence that was not taken again on this build.

| | answer | evidence and notes |
|---|---|---|
| O1 (must) | **pass** | On `57f6883e9865`, M1 scene, OPEN (e = 0, tile scale 0.166). The popup-and-subsurface client's toplevel, its subsurface and its xdg popup in the active tile, and the bottom-layer card in three tiles, were measured by colour class against the desktop geometry scaled into the tile box. Every box's centre lies within 0.4 px of its place. Every edge lies within 1.5 px, and every box is inset on all four sides by its anti-aliased edge, so nothing is shifted. At e = 1, T5's grown tile equals the plain desktop pixel for pixel (max 0 without a switch, 1 with one). RV.RR-02 checks scale 2. The titlebars and a fullscreen foot (exactly covering its tile) were measured on `fcead38d6c1d` |
| O2 | **pass with M2** | M1 accepted D4 (nothing clipped window content to the tile). Since M2 (`tile_pictures = 1`, the default) small tiles are pictures drawn with the tile's rounding and the zooming big tile is a canvas drawn back rounded, so windows and the live layer 0 are clipped to the rounded tile (design §7.8, D4 gone). `tile_pictures = 0` brings M1's look back |
| O3 (must) | **pass** | On `57f6883e9865`: the bottom layer is drawn in every tile of its monitor where no window covers it (3 tiles here), within 0.5 px. It is live: in two shots 1 s apart while open, its moving bar changed in all three tiles (161 px each). The only other changes were a hidden window's counter in its tile and the blurred desktop behind the scrim. The background layer live in the active tile: measured on `fcead38d6c1d` |
| O3b | **pass with M2** | Omasense stand-ins (three translucent, blurred cards per output, `scene-live.sh`). Since M2 the cards of small tiles are a per-opening snapshot frosted with the tile's own wallpaper through Hyprland's blur (D11, design §7.8): T12 measures the card boxes closer to the ideal than Round A's unfrosted cards (13: 34.0 -> 34.9 dB, 33 and 36: 39.3 -> 40.2 dB) and nothing frosted outside them. The zooming big tile frosts its live cards the same way, from its own wallpaper at its scale (T12.big-cards: within 0.2 levels of the desktop at e 0.5 to 0.1), so the look is the desktop's through the zoom. Real Omasense was not run |
| O4 | not measured | `backdrop_blur` stays 1 (live). In T8, blur 1 and 2 pace the same in the harness (570 and 553 intervals over 1.5 refreshes, all Hyprland's renders). GPU time needs timer queries (M2); the live trial can compare the two by pacing (`docs/live-trial.md` §5) |
| O5 (must for mpv, foot) | **pass** | T3 on `57f6883e9865`. In hidden tiles the first commit with a buffer comes 4.4-30.7 ms (mpv) and 0.3-4.4 ms (foot) after the key. At full output rate, mpv makes 60.0-60.4 commits/s with 0 drops, and foot and the conflogs draw 1.00 frames per presented frame. No protocol error in any client log of T1-T8. Suspension is restored 1.9-5.2 ms after CLOSED. Browser resume (not must): Chrome's first frame 29-61 ms after the key; its rate is relative here |
| O6 | partial | Keysyms come from the given keyboard's own xkb state: wtype sends evdev code 1, and the plugin still saw Right, Left, End and Escape. Other layouts and `caps:escape` were not tested, because the virtual keyboards bring their own keymaps |
| O7 | **pass** | `toggle` is callable after a runtime load and after a config reload (T1's cold presses: 6 of 6 opened), and its `pcall` returns `ok=true handled=true`. The toggle's anchor is the key's own stamp: key age 0.03 ms at the median, 1.1 ms at most with vkbd's whole-ms key times. So the bind runs inside the key's own `onKeyboardKey` |
| O8 | **pass, one limit** | The hyprctl command is reachable (every test uses it). The Socket2 events reach a client once per open and close, in order: `openlayer>>bfcavaco-omaspaces`, `omaspaces>>opened`, `closelayer>>bfcavaco-omaspaces`, `omaspaces>>closed` (T6.socket2, 34 opens). The bus event `omaspaces.toggled` reaches Lua `hl.on` after a load and after a config reload. The limit: Hyprland 0.57.2 drops plugin events on every reload and the plugin re-adds them, but an `hl.on` in the config file itself runs before the re-add and does not bind; a runtime `hl.on` works |
| O9 (must) | **pass** | A grim (screencopy) shot taken while open shows the overview (T6.screenshot: a mean of 7.0 levels from the closed desktop over the whole output). In 76,397 draws of T1-T8 and RV, none went into a snapshot or a capture buffer; T7's window closes and workspace destroys while open take snapshots. A mirror does not draw the plugin's board (RV.RR-01), and its source draws |
| O10 | **pass** | T7, in each state: keys typed while locked reach the lock surface (3 of 3), nothing is drawn while locked, the state ends CLOSED, and an open after the unlock works. The cancel comes 0.05-0.09 ms after `lock_requested`, inline (measured on `fcead38d6c1d`) |
| O11 | partial | Fullscreen windows in tiles: pass (the live scenes have fullscreen mpv, foot and conflog; RV.RR-04 for the LAST_MOMENT path). Pinned, special and tearing windows: not tested. The fallback for special workspaces (hide them on open) is M4's |
| O12 (must, M1) | **pass** | T7: NESTED-1 removed and created again in CLOSED, OPENING, OPEN and CLOSING; each time a clean state and no log error. On `fcead38d6c1d` also: the selection's output removed while open, every output removed while open (`cancel why=no monitor left`), all outputs back with new ids |
| O13 | partial | T1 on 3 outputs and T8's CPU on 3 x 7 x 3, headless (above). The absolute numbers wait for real page flips; the live machine has one monitor |
| O14 (must, M1) | **pass** | T9: 20 successive ids were loaded, opened, closed and replaced, at a median of 608 kB per reload (limit 1 MB). The same id reloads with a fresh state. After the last unload there is no stale handler, grab or owned key; threads are back to the baseline and fds below it |
| O15 | **pass** | Committing a workspace that does not exist yet lands it on the tile's monitor (keyboard and click). With a rule binding it to another monitor, it is created there, as Hyprland's dispatcher and QML do; that monitor then shows the cover of the new workspace (polish later). Measured on `fcead38d6c1d` |
| O16 | not tested | Fallback, if needed: grow the box by 3 px |
| O17 | **answered** | M3a, T11 on `a5f2ce8a5ef6`: a reorder by `changeWorkspaceID` gives Socket2 only `changeworkspaceid` events (2 per temporary id), no window, focus or workspace event, and none of Hyprland's Lua `window.move_to_workspace`, `workspace.created`, `workspace.removed`. Quickshell 0.3.2 follows the event itself (the review's runtime probe). Window moves are not needed |
| O18 | not tested | The harness and `load.sh` set options after the load |
| O19 (must) | **pass** | 0 nested pre-blurs in 76,397 draws on `57f6883e9865` (T1-T8 and RV), and the state's `nestedPreBlurs` stays 0 (T5). The desktop pre-blur is intact after the close (T5: 0 px against the desktop). On the foundation build, a control build without the nested scope queued 238 nested pre-blurs in 121 of 194 frames and left a blurred overview behind the translucent foot |
| O20 (must) | **pass** | Only unbound presses reach the overview, and every bind shape keeps running while open: T6's stand-ins, Escape's non-consuming bind and a pass-through switch. No key reaches the focused client while open and none stays held (T6). Releases stay balanced: T7's 1000-step fuzz leaves no key held and no release without a press. The smoke test's binds fire while open too |
| O21 (must) | **pass** | T6 on `57f6883e9865`. The client under the pointer gets a `wl_pointer.leave` at open (T6.leave). A button pressed before the open keeps its client until its release, then the leave follows (T6.held-button, no Hyprland error). Keyboard focus is kept at the close under `follow_mouse` 0, 1 and 2 (the user's session has 1). A pointer-locked client is unlocked at open and gets no relative motion (T6.lock). A grabbing popup is dismissed (T6.popup). A drag in progress at open ends cleanly (T6.dnd). A click on the tile over a titlebars.so close button commits and the window stays. Clicks over the input regions of layers 2 and 3 never commit. The second click of a double click reaches nobody (RV.IN-02) |
| O22 | **pass, with the fallback** | A lone-Alt client (`conflog --lone-alt`) toggles its menu 0 times over an Alt+Up open and close: the focused client gets a keyboard leave at open (T6.lone-alt) and an enter at the close |
| O23 (must) | **pass, with a different fix** | The bus events (`workspace.active`, `window.moveToWorkspace`, `window.active`) fire *before* `updateSuspendedStates` in the same call, so a pass in the same call finds nothing. The plugin queues a tracked `doLater` pass at those events and at every key press, before the binds run. It wakes what Hyprland just suspended before the configures go out. T3 on `57f6883e9865`: no suspended configure while open in 10 of 10 opens, including a pass-through switch while open (NESTED-3 shows 32, still OPEN) and a window moved to 26 while open (no drop in its frames). Suspension is handed back after each T7 case (the conflog on 32 is `suspended=1` again) |
| O24 | not measurable here | In the headless harness the prediction error is about one refresh by construction (T2: p95 16.6-17.5 ms). `trial_report.py`'s `O24-prediction` judges it on real flips. The margin already comes from Hyprland's render times (`render_margin_ms = -1`) |
| O25 | partial | Cold start without shader warm-up: the first press after a load reaches the commit of its first zoomed frame in 16.3-18.3 ms (p50), against 2.6-4.2 ms idle and 10.0-11.4 ms busy. To the predicted vblank, p95 is 32.3-34.2 ms (limit 37.4): about one refresh later than a warm press. Warm-up was not tried |
| O26 | **pass with M2** | Small tiles are pictures rendered at 4x the tile, stored at 2x with mipmaps and drawn trilinear (design §7.8). T12, text tiles against the ideal downscale: 27.3 / 32.5 / 32.5 dB on the direct path, 37.2 / 42.3 / 42.2 dB with pictures; a zoomed tile at rest is its z = 1 picture magnified (41 dB, the direct path 29 dB), and the selection away and back is exact (99 dB) |

## Known gaps and deviations

- **The Alt+Up bind of design §5.5 needs a release guard.**
  - Hyprland 0.57.2 runs a Lua bind a second time, at the key's release, when
    its press dispatched `global`. A bind that only calls the plugin runs once.
    Measured in the harness: a function bind with `global` ran twice per tap,
    and twice per 300 ms press.
  - The effect: a press that closes the QML overview goes to QML, because the
    plugin declines while the QML overlay is mapped. QML unmaps its overlay
    140-250 ms later. If the key is still held then, the release run calls the
    plugin, finds no overlay, and the native overview opens. Reproduced in the
    harness.
  - The fix: `docs/live-trial.md` (steps 3 and 10) sends the release run of a
    press that went to QML to QML only, which reacts to presses only. Tested in
    the harness: a tap, a 300 ms press, a press while the overlay is mapped, the
    overlay gone before the release, Alt+Shift+Up then a held Alt+Up, and the
    plugin unloaded.
  - A cleaner fix for a later build: `toggle()` could decline calls made while
    Hyprland handles a key release. That is a plugin change, so it needs a new
    id and a full rerun.
- **T4's corner flake.** In about 1 of 100 triple presses at 100 ms (2 of 166 in the
  main session's check of 2026-12-08: one in an `accept.sh --quick` run, one in 150
  repeated triples; 0 of 22 in the hardening round's runs of this build), the open
  overview that follows differs from a plain open by 1 level, in the red channel only,
  on 2 anti-aliased pixels of NESTED-1 (155,606 and 580,833). They are the rounded
  corners where the active tile's green frame meets the corner marks of the live
  wallpaper layer. The difference lasts for that whole open (the same at +0.6, +1.1 and
  +2.1 s) and is gone at the next one. 24 plain opens (12 by hyprctl, 12 by the key)
  were pixel-identical. The plugin's state is the same as in a plain open: the dumps
  match, the timing logs have the same events, and e ends at exactly 0 (hyprutils'
  bezier gives exactly 1 at x = 1). So the cause is below the plugin's plan, in
  Hyprland's or the GPU's rendering of those corners; it was not found. It cannot be
  seen. T4 accepts it for the open overview only (at most 1 level on at most 8 pixels,
  named in the check's line); the closed desktop is still compared exactly, and it never
  differed. Evidence: `~/.cache/omaspaces-harness/verify-t4-3972938` and
  `dbg-x5-4094031`.
- **Translucent windows in tiles.** They blur against the monitor's cached blur
  (the desktop behind), not the tile's own wallpaper. This is the price of no
  nested pre-blur (O19).
- **Textures after an output change.** The quarter-size textures of a monitor
  whose size, scale or rotation changed are requested by the sources watch,
  which runs every 3 s; until they arrive its tiles have no wallpaper texture
  of the new size.
- **The closing-window error's caller** (found 2026-12-08, nested runs with log
  markers). Hyprland's own: unmapWindow()'s 0.01 px close move reaches
  CWindowEffectsController::onPositionUpdate() on every animation tick until
  the client destroys the surface. The wobble's shouldEnable() then asks the
  fullscreen controller about a window without a workspace, 8 times per tick.
  It also happens with the overview closed and without the plugin (T8's
  teardown, slow clients). The T7 fix only quiets windows that close while the
  tiles draw. See `src/render.hpp`.
- **Selection after a bind's switch.** It moves to the new active tile of the
  focused monitor, as QML's open picks it. QML's own rebuild while open keeps
  the selected workspace id instead, so a switch on another monitor leaves the
  selection where it is in both.
- **IN-05 (plausible, minor) is not fixed.** A smoke test squeezed by a busy
  login can turn a timing miss into a strike of a good build; the strike is
  cleared by hand (see `README.md`, Recovery).
- **Not tested anywhere yet:**
  - X11 (XWayland) windows (the harness has no XWayland);
  - the bar's popups and menus (quickshell);
  - a real Chromium `--app` window and an Electron app;
  - monitor hot-plug of a real cable;
  - a VT switch while the overview is open;
  - other keyboard layouts (O6);
  - pinned, special and tearing windows (O11).

  `docs/live-trial.md` §7 asks the trial to watch for the first five.
- **`debug_timing` writes every key press** (code and time) to `timing.log`
  while it is on, and `begin` and `presented` lines while the overview is closed
  (about 47 kB/s with 3 outputs; capped at 128 MB). The trial turns it on only
  for its measurements and deletes the log after.
- **`load.sh` is not in the autostart yet.** That needs the user's OK and a
  dotfiles commit (§15.4; `docs/live-trial.md` §10).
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
native/test/accept.sh "$so" --quick    # T1-T9 (test/README.md), about 8 min; --full about 18 min
native/test/review_regress.sh "$so"    # the hardening round's checks (RV), about 40 s
native/test/tools/build.sh vkbd lockclient conflog layerclient   # prints the tool folder
python3 -I native/test/tools/presented.py --selftest
python3 -I native/test/tools/framediff.py --selftest
```

On real page flips (the live trial, `docs/live-trial.md` §5; only with the
user's OK), the verdicts come from the plugin's own timing log:

```sh
python3 -I native/test/tools/trial_report.py --now          # a mark, before and after each phase
python3 -I native/test/tools/trial_report.py ~/.local/state/omaspaces/timing.log \
  --hz 59.951 --from "$a" --to "$b" --kind idle|busy|cold
```

By hand, in a nested instance:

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

1. **The user's decisions.**
   - The second-VT run (§15.2) first, or straight to the live trial. Design
     §15 puts the second VT first; it has no runbook yet.
   - The live trial (§15.3), following `docs/live-trial.md`. Each step marked
     [OK] needs its own OK.
2. **After the trial:** this file gets the trial's numbers (T1, T8, O24, O4).
   If they pass and a day of normal use brings no crash and no stuck input
   (M1-live), the bind and autostart change go into the dotfiles (§15.4-15.6,
   `docs/live-trial.md` §10, with the release guard).
3. **Plugin follow-ups for the next build** (each needs a new id and a full
   rerun):
   - `toggle()` declining calls made during a key release, so design §5.5's
     plain bind is safe too;
   - IN-05.
4. **M2:** tile framebuffers (O2, O26), GPU timer queries (T8, O4), then the
   rest of the design's plan.
