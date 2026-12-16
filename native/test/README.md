# Omaspaces native: tests

Everything here runs in nested harness instances (`harness/`, see
`harness/README.md`), never in the live session: compositor calls go through the
harness's guarded `hctl.sh`, clients and input tools through `run-client.sh`,
whose tools refuse any socket but the nested one. Builds, logs, recordings and
screenshots go to `~/.cache/`, never into the repository.

| Path | What |
|---|---|
| `smoke.sh PLUGIN.so` | the per-build smoke test (design §11.4); `load.sh` runs it before the first live load of a new build id |
| `accept.sh PLUGIN.so [--quick\|--full] [--only T1,T4,...]` | the M1 acceptance suite (design §11.2) and the tests added since: T1 ... T8, T10, T9, then T11 (M3a) and T12 (M2), one after another |
| `t1_latency.sh` ... `t8_perf.sh`, `t10_smooth_live.sh` | the acceptance tests T1 ... T8 and T10, each `PLUGIN.so [--quick\|--full]` |
| `t9_load.sh [--fake] [--real] [--symgate]` | T9: build, load and recovery of the current tree (`load.sh`, `unload.sh`, `symgate.sh`) |
| `t11_reorder.sh PLUGIN.so [--quick\|--full]` | T11: reorder (M3a, design §9.6): drag and Shift+arrows, the renumbering, its aborts, the zoom across a renumber, the renumbered active's full-size wallpaper at the close |
| `t12_quality.sh PLUGIN.so [--quick\|--full]` | T12: tile pictures (M2, design §7.8): quality against the ideal downscale, freshness (also after animations), frost (also in the zooming big tile), zoom, no_screen_share (windows, layers, the zoom), memory |
| `t15_remove.sh PLUGIN.so` | T15: Delete (M3b): the selected workspace's removal through the configuration's `omaspaces_remove`; `T15_LUA=file` tests a person's own |
| `t17_cross.sh PLUGIN.so` | T17: a tile moved to another monitor (Shift+Alt+Left/Right, a drag onto the other board): ids, views, the JSON, the windows' layout, refusals, the rollback |
| `t16_follow.sh PLUGIN.so` | T16: a workspace bind's `hl.plugin.omaspaces.follow()` moves the selection to the shown tile, also when the switch is to the workspace already shown (no Hyprland event) |
| `review_regress.sh PLUGIN.so` | the hardening review's findings that the harness can show (LT-01, LT-03, RR-01, RR-02, RR-03, RR-04, IN-01, IN-02, IN-06) and gap c of M1; one live-light instance, about 40 s |
| `lib/acc.sh` | the code T1 ... T8 share (instance, scene, load, checks, report) |
| `harness/` | the nested Hyprland harness and its scenes |
| `tools/` | the test clients and analysers (`tools/README.md`) |
| `pages/` | local pages for the browser windows of the scenes |

## Running

```sh
so=$(native/build.sh)                              # prints the build's path
native/test/accept.sh "$so" --quick                # all of T1 ... T12, the short counts
native/test/accept.sh "$so" --full                 # the counts of §11.2
native/test/accept.sh "$so" --only T4,T7           # some of them
native/test/t5_handover.sh "$so" --quick           # one test on its own
```

Each of T1 ... T8, T11 and T12 starts its own fresh 3-output instance,
`<prefix>-t<n>-<pid>` (prefix `ACC_PREFIX`, default `tests`), loads the build
with `debug_timing = 1`, runs, analyses, and stops the instance (also when it is
interrupted: an EXIT trap stops it, and a test fails if a process of its
instance is left). `accept.sh` runs them one at a time, so at most one instance
of the suite is up. T9 uses the work folder `~/.cache/omaspaces-native/t9-<prefix>`
and the instance `<prefix>-t9` under `accept.sh` (`T9_CACHE`,
`T9_HARNESS_INSTANCE`); on its own, `~/.cache/omaspaces-native/t9` and
`scripts`. Other agents' and people's instances are never touched: every tool
addresses one instance by name.

`--quick` (the default) runs fewer repetitions per check; `--full` uses the
counts of design §11.2 (50 T1 presses, 20 runs per T4 gap, 20 T2 runs, 1000 T7
fuzz key steps, ...). Both run every check of T1 ... T8; under `--quick`, T9
runs its fake and symgate parts only (`--full`: also the real part, with its 20
successive build ids).

## Reading the results

Every test prints one line per check, and `accept.sh` adds a table:

```
INFO T4 instance tests-t4-2570057, scene m1, mode quick, build omaspaces-native-fcead38d6c1d.so
PASS     T4.double-0-end 2/2 runs end CLOSED in time; end-to-limit worst -27.7 ms; end ms 3.2..5.7; e0 0.997
FAIL     T6.leave the client under the pointer got 0 pointer leaves over an open and close (§9.2: a leave at open)
RELATIVE T8.blur1-mosaic mon 1: 0/116 at 1x (0.0%), max 48.1 ms; ... (want >= 99.5% at 1x)
SUMMARY T4 pass=42 fail=0 relative=0 seconds=34 evidence=/home/.../tests-t4-2570057/out/accept-t4
```

* `PASS` / `FAIL`: judged against the design's limit.
* `RELATIVE`: measured and reported, not judged, because the headless harness
  cannot answer it: frames are paced by aquamarine's headless timer and the
  plugin's `presented` event comes at the commit, about one refresh before the
  vblank it predicted (absolute latency, the prediction error of O24); the
  nested compositor is slower than a real session once the scene is loaded
  (frame pacing, client and browser frame rates, render time); GPU time is not
  measured in M1. These numbers are compared between builds, and the absolute
  ones are confirmed on real page flips (§11.3, a second VT). A check that is
  judged when the harness keeps up turns RELATIVE only when it does not (T3's
  rates below 57 frames per second; T2's long intervals when the timing log
  shows a slow or saturated render thread, not the plugin, behind each one).
* `INFO`: context (active workspaces, the instance, a baseline).
* `ERROR`: the test could not run (the scene did not start, the build did not
  load, a client did not map); no verdict. Status 2.
* `SUMMARY`: the counts, the time and the evidence folder.

Exit status: 0 when nothing failed, 1 on a FAIL, 2 when the test could not run.
`accept.sh` exits 1 when any test failed or errored, and writes its log to
`~/.cache/omaspaces-native/accept/<date>-<mode>.log`.

Evidence: `~/.cache/omaspaces-harness/<instance>/out/accept-t<n>/` has
`checks.tsv` (every line above), `scene.log`, `load.log`, `stop.log`, the
analysis' raw lines in `summary.txt` (T1, T2, T3, T8), and each test's own files
(listed in its header).
The instance folder also keeps the nested Hyprland's log
(`logs/hyprland.stdout.log`), every client's output (`logs/client-<name>.log`),
the plugin's timing log (`xdg/state/omaspaces/timing.log`) and crash reports
(`xdg/cache/hyprland/`). Instance folders stay after the run (their processes
are stopped); remove old ones by hand.

## The tests

| Test | Design | Scene | What | `--quick` / `--full` |
|---|---|---|---|---|
| T1 `t1_latency.sh` | R1 | m1 + a 60 fps mpv on 11 and 31 | Alt+Up at random phases: cold after a load, cold after a config reload, idle (clients frozen), busy (a flip pending everywhere); frames, the first frame after the key, its e, latency (RELATIVE) | presses 1+1+6+6 / 3+3+25+25 |
| T2 `t2_smooth.sh` | R1, O24 | m1 + a floating conflog | open, 2 s mosaic, close; double presses 50/100/150 ms; intervals over 1.5 refreshes (each with its cause from the timing log), delta-e at the predicted times, prediction error (RELATIVE) | 4 / 20 runs of each |
| T3 `t3_live.sh` | R3 | live (Chrome) + mpv, a counter, conflogs | hidden clients keep drawing while open: first commit after the key, mpv rate and drops, conflog rates, `suspended` configures, the browser's first frame and rate (RELATIVE), a pass-through switch and a window move while open; a light phase at full rate | 3 / 10 opens (+2 light) |
| T4 `t4_double.sh` | R4 | m1, frozen | a second press at 0 ... 300 ms and triple presses: end state in time, screen equal to the reference (the open overview within 1 level on at most 8 px: the corner flake, `docs/status.md`), nothing drawn after CLOSED, e continuous | 2 / 20 runs per case |
| T5 `t5_handover.sh` | R5, §9.4 | live-light, frozen | the last overview frame against the first plain frame (framecap), with and without a switch; the cover; no nested pre-blur; a moved workspace | 4-10 / 10-24 runs per case |
| T6 `t6_input.sh` | R7, O8, O9, O21, O22 | live-light + bind stand-ins | stand-in binds while open, the overview's keys, no keys to clients, lone Alt, tile clicks per board, clicks that must not commit, titlebar buttons, pointer lock, grabbing popup, pointer leave, a button held across the open, drag and drop, follow_mouse 0, 1 and 2, screenshot, Socket2 events | first two and last tile / every tile |
| T7 `t7_robust.sh` | §10 | live-light + a conflog | in CLOSED, OPENING, OPEN and CLOSING: an overlay layer, a window close, a workspace destroyed, two window opens under a fullscreen-matcher probe rule (exactly one FS-handler line per window), a reload, a lock, an unload, an output removed; then clean state after each; wrong option types; seeded key and pointer fuzz; Hyprland exiting while open | fuzz 250+50 / 1000+200 steps |
| T8 `t8_perf.sh` | R6 | live + foot windows: 3 per workspace on 11-17, 21-27, 31-37 | backdrop_blur 1 and 2: the plugin's draw CPU (judged), intervals, mosaic pacing, summed render time, GPU (RELATIVE) | 5 cycles + 4 s / 20 cycles + 10 s |
| T10 `t10_smooth_live.sh` | R1, Round A | live-light, Omasense stand-ins redrawing every frame (blurred) | open, single arrows, key repeat, a close with a switch (settled and fast), an arrow 150/200/250 ms into the open, a switch while open (framecap): intervals over 1.5 refreshes, Mesa driver-thread and main-thread CPU per presented output frame (`/proc`), key wait, the selection zoom's first-frame progress and frames to settle, per-tile zoom continuity, QML z order, the wait from the commit key to the first CLOSING frame (its e reported: the curve at the frame's predicted time), the target's full-size wallpaper in time, the origin's overlap with the zooming tile (the arrow's own first frame and the frames after it apart; judged only when the arrow came on time), the old origin still after the switch, the CLOSING intervals on their own, the full-size upload of a commit 120 ms after its select (reported); timing and CPU checks RELATIVE on a host seen contended (sampled every 0.25 s); a gate only on an idle host (load it cannot see, such as the GPU, slows every state alike), so accept.sh runs it up to three times and the first passing run counts | one pass / three passes |
| T9 `t9_load.sh` | §11.2 T9 | fake worlds; instance `scripts` | every branch of `load.sh` and `unload.sh` (the crash-loop guard's verdicts: our build, another plugin, Hyprland only, once and twice), real loads and unloads in a nested instance, 20 successive ids, each build's own unload counts (nothing left registered), `symgate.sh` | fake + symgate / all |
| T11 `t11_reorder.sh` | §9.6 (M3a) | m1 + foot windows on 13 (a custom split) and 14, a guest 27 on NESTED-1, a Lua event counter, s2log | a click and a sub-threshold move still switch; a drag (preview at the pointer, the others one place over), its commit (the windows, their sizes, the focus kept; exactly the expected `changeworkspaceid` events and no other; the instance's `workspace-backgrounds.json` re-keyed), frame intervals on 3 outputs and a framecap over the drop (no one-frame flip, and the renumbered active tile's pixels unchanged at the renames); Escape and other keys mid-drag; Shift+arrows, held too; guests and merged ids refused; a failed rename rolled back; Alt+Up, an output removed and an unload mid-drag; a drag picked up while the previous move settles; a close while the tiles glide (no jump, no abort) | the same checks |
| T12 `t12_quality.sh` | §7.8 (M2) | live-light + foot terminals with source text on 13, 33, 36, a red mpv with `no_screen_share` on hidden 34, a translucent edge window on 22; clients frozen, cursor hidden | per tile PSNR against the dual ideal (the full-size reference downscaled with EWA, dimmed as the tile, the wallpaper at 1 or 0.9) with `tile_pictures` 0 and 1 in the same instance: text tiles >= 37 dB, no tile worse than its direct value - 0.5 dB, OPEN = rest = reopen (>= 60 dB); the card boxes frosted (>= 30 dB, no worse than unfrosted) and nothing frosted outside them; grim of the open overview with <= 16 red pixels in tile 34 on both paths; the selection away and back exact, a zoomed tile = its z = 1 picture magnified (>= 33 dB); a terminal closed on hidden 13 while closed is gone at OPEN and the opening renders the pictures before its tiles show; a window opened on hidden 12 while open shows within 0.3 s; after Shift+Left on 33 each tile shows the workspace now at its id; memory < 160 MB, 0 pictures 10 s after a close with keep_ms 4000; `fails` and `mip_fails` 0 | the same checks |

Each script's header lists its checks and evidence files in detail.

Scenes (`acc_scene`): `m1` (`harness/scene-m1.sh`: 3 outputs, 5 tiles each,
light: 60 frames per second in the harness), `live` (`harness/scene-live.sh`:
the user's session's options, workspaces, windows and shell layer stand-ins,
with Chrome on an isolated profile under the instance folder) and `live-light`
(the same without the browser). A test adds rules and clients with a Lua file
(`acc_extra`), kept in the instance folder.

## Writing a test

```sh
source "$(dirname "$(readlink -f "$0")")/lib/acc.sh"
acc_init T5 "$@"                       # SO [--quick|--full]; instance, $EV, the EXIT trap
extra=$(acc_extra t5 <<'LUA'
hl.window_rule({ name = "t5-x", match = { class = "^t5-x$" }, workspace = "14 silent" })
LUA
)
acc_scene live-light "$extra"          # starts the instance
client t5x "$T/conflog" --app-id t5-x --log "$EV/x.log"
acc_load                               # the build, debug_timing = 1, must start CLOSED
kb alt+up; acc_waitstate OPEN 3        # vkbd steps; polls the plugin's state
...
acc_pass NAME "detail"                 # or acc_fail, acc_rel, acc_log, acc_error
acc_health health                      # no crash, Hyprland alive, no fault in the timing log
acc_done                               # summary, stop, exit status
```

Helpers (see `lib/acc.sh`): `hc` (hctl.sh), `kb` (vkbd), `ptr`, `click`,
`move` (vptr through `input.sh`), `client` / `client_stop` (run-client.sh),
`acc_opt` (an option at runtime), `acc_state`, `acc_waitstate`, `acc_dump`,
`acc_clean` (the dump holds no input, grab, handler or override),
`acc_logmark` / `acc_logerrs` (new ERR lines in the nested log, known harness
noise filtered), `acc_freeze` / `acc_thaw` (SIGSTOP the scene's clients),
`acc_shot` / `acc_pixdiff`, `acc_tile` / `acc_tile_center` (tile geometry from
the dump), `acc_wait_class`, `acc_active`, `acc_now` (`CLOCK_MONOTONIC` ns, the
timing log's clock).

Rules the tests keep, and pitfalls they work around:

* Never type into a shell: scene terminals run `cat` or a counter, and keys go
  to `conflog` windows.
* Read the timing log at least 0.3 s after the events: the plugin flushes it
  250 ms after a write.
* Judge frame timing at the plugin's predicted times (`begin t=`), not at the
  headless `presented` times (see RELATIVE above).
* Frame rates in the harness: scene m1 60 frames per second; the live scene
  about 31 while the overview is open with Chrome; T8's 63-window scene 22-25.
  In the loaded live scene, hidden shm clients (foot, conflog) get a frame
  callback on about half of their output's frames and mpv (dmabuf) on 98 %; at
  60 frames per second all of them get one on every frame.
* Pointer input must be a valid sequence: Hyprland logs an ERR for a press of a
  held button or a release of a free one (T7's fuzz generates only valid ones).
* Hyprland's Lua config takes a boolean for an integer option (`true` is 1), so
  a type test must use a string or a table.
* `WAYLAND_DEBUG=client` stamps lines with the wall-clock time of day
  (`CLOCK_REALTIME`): convert with the offset between `CLOCK_REALTIME` and
  `CLOCK_MONOTONIC` before comparing with the timing log (T3 does).
* One instance at a time per runner, named with its prefix; stop it on every
  path (`acc_done`, `acc_error` and the EXIT trap do).

## Runs on build b6cc855d78ad (2026-12-08)

The final acceptance of main (`docs/status.md`, "Final acceptance"): the sources
of commit 4829b62 (Round A, M3a and M2 with the review fixes) built without a
salt, one instance at a time (`acb-t<n>-<pid>`), no other nested Hyprland on the
host. **The host was contended**: from 21:07 an ollama `llama-server` (not ours,
not stopped) ran a language model on the GPU (54 of 54 layers offloaded) in
bursts of requests, the load average rose to 4-9 of 12 cores, and the live
session drew about as much GPU time as the nested instance under test.
`accept.sh --full` with every test: 27 min 26 s
(`~/.cache/omaspaces-native/accept/20261208-205415-full.log`). Counts are pass /
fail / relative and the seconds each test took:

| Test | `--full` |
|---|---|
| T1 | 13 / 0 / 4, 91 s |
| T2 | 4 / 0 / 4, 99 s |
| T3 | 12 / 1 / 2, 64 s (\*) |
| T4 | 42 / 0 / 0, 276 s |
| T5 | 19 / 0 / 1, 98 s |
| T6 | 23 / 0 / 0, 99 s |
| T7 | 36 / 0 / 0, 202 s |
| T8 | 3 / 0 / 8, 100 s (\*\*) |
| T10 | 35 / 3 / 1, 29 / 4 / 6, 22 / 0 / 17 (contended), 243 s (\*\*) |
| T9 | 75 / 0 / 0, 153 s (fake, real, symgate) |
| T11 | 36 / 0 / 0, 76 s |
| T12 | 17 / 0 / 1, 145 s |

On the same build: `smoke.sh` passes (12 checks); `review_regress.sh`, 11 of
11. Then an interleaved A/B of T10, T8 and T3 `--full` against Round A's
`ce8873bc3c48`, two rounds with the order swapped (instances
`acb-t10-<pid>`, `acb-t8-<pid>`, `acb-t3-<pid>`), with the ollama requests taken from its
journal to tell contended stretches from quiet ones:

(\*) **T3.mpv-first is a check at the edge of its limit, not a regression.**
One open of ten: 39.7 ms against 33.4 (before the ollama load). mpv's first
commit comes exactly one of its own frames (16.7 ms) after the first frame
callback it gets, in every open of every build, so the check leaves the
compositor one refresh; the callback goes out from `live::pump` at the toggle,
code unchanged since Round A. In the A/B, Round A's build failed the same check
in both runs (34.6 and 37.5 ms) and this build passed both (worst 32.3 and
32.2 ms). The other T3 failures of the A/B (mpv-drops, conflog-closed) came in
the contended opens of both builds.

(\*\*) **T10 and T8 failed only where the GPU was contended.** T10's first
attempt: its quiet cases had 3 late intervals in 5623; its failing
`intervals-switch` (101/822) and `intervals-closing` came from the
`switch-open` and `switch-close` cases, which ran during a 47 s request (101 of
139 intervals late); the second and third attempts were mostly contended (the
third was judged contended by T10 itself, load average 6.6-7.2). In the A/B,
the one run with no request during it was this build's: 38 / 0 / 1, 5 late
intervals in 6043, as Round A's acceptance (38 / 0 / 1, 1 in 6028); each other
run, of either build, failed or went RELATIVE in the stretches that overlapped
requests. T8 (first run in `--full`; Round A ran `--quick` only): in the
quiet stretches the open-close cycles had 11/844, 38/1559 (29 of them in one
burst in one cycle) and 12/2081 late intervals with this build and 5/2824 with
Round A's, the mosaics 0 late with both; the contended stretches had 20-70 %
late with both builds. This build's first cycle after the load had 3-5
intervals of 96-126 ms: the first open after a load, which builds the frosts
and every picture in its first frame (`docs/status.md`, "M2 review fixes",
open).

Against `ce8873bc3c48` and `57f6883e9865` (the runs below), uncontended:

* T1: latencies within the noise (idle p50 2.9, 3.4, 4.2 ms against 2.6, 3.3,
  4.6; busy p50 10.6, 9.7, 11.0 against 6.3, 11.1, 13.6; cold load p95 at most
  21.8 ms).
* T2 (scene m1): 0 intervals over 1.5 refreshes in 20 open-close runs, 1
  (busy) in 20 double presses, mosaics 100 %, as before.
* T3 (live scene, before the ollama load): mpv 59-60 commits per second while
  open, 0-1 % frame-drop growth, the conflogs and foot 1.00 per frame, the
  browser 60 fps p50, as Round A.
* T4, T6, T7: every check passes as before (T7 36 / 0 / 0 in `--full`).
* T5: the handover max 0 plain and 1 with a switch, the cover 1, as before.
* T9: 75 of 75 (RSS per reload: median step 864 kB, against 672 kB for
  Round A: the larger build).
* T11 (reorder) and T12 (pictures): every check passes in `--full`; T12's text
  tiles 37.15 / 42.31 / 42.18 dB, big-cards within 0.2 levels, nss-zoom 0 red
  pixels, stale-anim 99 dB, 94 MB open.

**Fractional scale, by hand** (not a test of the suite; the live monitors are
two 3840x2160 at scale 1.5 and one 2560x1440 at 1): NESTED-1 and NESTED-3 set to
3840x2160 at scale 1.5 in a live-light instance (`acb-tfs-<pid>`): open,
arrows, Return, open and Escape work, no log error, no fault, the pictures are
sharp and in place; the dump's picture memory is 184 MB with 13 pictures (94 MB
at scale 1).

## Runs on build ce8873bc3c48 (2026-12-08)

The acceptance run of Round A (`docs/status.md`, "Round A"): the sources of
commit b859cc4 built without a salt, one instance at a time (`aca-t<n>-<pid>`)
and no other nested Hyprland on the host (T10's samples: load average 1.3-2.4
of 12 cores).
`accept.sh --quick` with every test: 10 min 2 s. `accept.sh --full` for T2,
T4, T5, T7 and T10: 12 min 34 s. Counts are pass / fail / relative and the
seconds each test took:

| Test | `--quick` | `--full` |
|---|---|---|
| T1 | 13 / 0 / 4, 28 s | |
| T2 | 4 / 0 / 4, 27 s | 5 / 0 / 3, 98 s |
| T3 | 13 / 0 / 2, 36 s | |
| T4 | 42 / 0 / 0, 34 s | 42 / 0 / 0, 277 s |
| T5 | 19 / 0 / 1, 46 s | 19 / 0 / 1, 98 s |
| T6 | 23 / 0 / 0, 79 s | |
| T7 | 36 / 0 / 0, 186 s | 36 / 0 / 0, 202 s |
| T8 | 3 / 0 / 8, 39 s | |
| T10 | 24 / 2 / 1 three times, 116 s (\*) | 38 / 0 / 1, 79 s (first attempt) |
| T9 | 61 / 0 / 0, 11 s (fake, symgate) | |

(\*) In all three `--quick` attempts T10 failed two checks whose limits did
not fit the design, not the build; both were fixed in commit 4e0bc94 and the
`--full` run used the fixed checks. `close-first-e-switch` (e 0.45-0.50 against
0.4): the first CLOSING frame was drawn 6-11 ms after the commit key, and its e
is the curve at its predicted presentation, 9-10 ms or 25-29 ms after the key
depending on the key's phase (e 0.17-0.19 or 0.45-0.50). The check now judges
that wait (at most 1.5 refreshes) and reports e; the evidence of
`57f6883e9865` from the earlier T10 runs gives waits of 37-72 ms, which still
fail. `origin-overlap-open-arrow-150` (1 frame, 23.9-24.6 px against 12): the
arrow's own first frame, which design §8.5 allows (up to about 25 px); it is
now judged on its own (30 px), the frames after it at most 1 frame and 12 px.
Re-analysed with the fixed checks, the three `--quick` attempts pass.

Against `57f6883e9865` (the runs below):

* T1: the same latencies within the noise of 6 presses (idle p50 2.6, 3.3,
  4.6 ms against 2.9, 3.3, 4.0; busy p50 6.3, 11.1, 13.6 against 8.2, 12.9,
  13.3).
* T2 (scene m1): `--full`, 0 intervals over 1.5 refreshes in 20 open-close
  runs (1864) and 20 double presses (994), as before; `--quick` counted one
  busy interval (RELATIVE), as before.
* T3 (live scene with Chrome and mpv): NESTED-1 at 59.7-60.0 frames/s while
  open (31-32 before), mpv 1.00 commits per frame and 0 % frame-drop growth
  (46-50 %), the browser 60 fps p50 (20), conflogs and foot 1.00 per frame
  (0.5): the rate checks that were RELATIVE now pass.
* T8 (3 x 7 x 3 scene, `--quick`): intervals over 1.5 refreshes in the
  animations 2, 2, 2 with `backdrop_blur` 1 (skipped frames) and 0 with 2
  (44, 44, 41 and 43, 47, 46 before); mosaics 99.6-100 % at 1 refresh (0-2.4 %);
  summed render per refresh p50 7.5 and 5.4 ms (15.5 and 17.2), p99 14.2 and
  14.8 ms (29.2, 29.3); plugin draw CPU p50 102-104 us (115-117).
* T10 `--full`: 1 of 6028 intervals over 1.5 refreshes in its cases, 0 of 588
  while CLOSING; driver thread 0.22 ms and main thread 2.38 ms of CPU per
  presented output frame; key wait p50 0, max 3 ms; first-frame zoom progress
  p50 0.39, settle 8 frames.

On the same build: `smoke.sh` passes (12 checks); `review_regress.sh`, 11 of
11; `t9_load.sh` with all three parts, 75 of 75 (RSS per reload: median step
672 kB; threads 14, 17 while loaded, 15 after: the one more than with
`57f6883e9865`, 16 and 14, is Mesa's shader disk-cache thread `disk$1`, which
stays for the life of the process).

## Runs on build 57f6883e9865 (2026-12-08)

The build of the hardening round (`docs/status.md`, "Hardening round"), one
instance at a time. `accept.sh --quick`: 8 min 7 s; `accept.sh --full` (the
acceptance run, instances `acceptance-t<n>-<pid>`): 18 min 14 s. Every test
PASS in both. Counts are pass / fail / relative and the seconds each test took:

| Test | `--quick` | `--full` |
|---|---|---|
| T1 | 13 / 0 / 4, 29 s | 13 / 0 / 4, 92 s |
| T2 | 4 / 0 / 4, 27 s | 5 / 0 / 3, 98 s |
| T3 | 10 / 0 / 5, 36 s | 10 / 0 / 5, 65 s |
| T4 | 42 / 0 / 0, 36 s | 42 / 0 / 0, 279 s |
| T5 | 19 / 0 / 1, 47 s | 19 / 0 / 1, 103 s |
| T6 | 23 / 0 / 0, 89 s | 23 / 0 / 0, 114 s |
| T7 | 32 / 0 / 0, 171 s | 32 / 0 / 0, 183 s |
| T8 | 3 / 0 / 8, 41 s | 3 / 0 / 8, 102 s |
| T9 | 61 / 0 / 0, 11 s (fake, symgate) | 75 / 0 / 0, 58 s |

T2's `--quick` run counted 3 intervals over 1.5 refreshes in its double presses
as RELATIVE (slow renders of Hyprland's, the plugin's draw 0.03-0.04 ms); the
`--full` run had none. The numbers of the `--full` run are in
`docs/status.md`.

On the same build: `smoke.sh` passes (12 checks); `t9_load.sh` with all three
parts, 75 of 75 checks; `review_regress.sh`, 11 of 11 (on `fcead38d6c1d` its 9
finding checks and gap c all fail). Every failure of the dry runs below is
fixed: T5's handover differs by at most 1 level and the cover by 2 (full-size
textures), T6's right-hand tiles take clicks, the lone-Alt client keeps its menu
closed, the pointer leaves at open and focus stays under `follow_mouse` 0, 1 and
2, and T7 logs no FS handler error.

## Dry runs (build fcead38d6c1d, 2026-12-08)

The build before the hardening round; the failures listed here are fixed in
`57f6883e9865` (above). `accept.sh --quick`: 8 min 26 s. `accept.sh --full`:
18 min 33 s. One instance at a time, on a machine where other harness instances
were running too. Counts are pass / fail / relative and the seconds each test
took:

| Test | `--quick` | `--full` |
|---|---|---|
| T1 | 13 / 0 / 4, 28 s | 13 / 0 / 4, 92 s |
| T2 | 5 / 0 / 3, 27 s | 4 / 0 / 4, 98 s (\*) |
| T3 | 10 / 0 / 5, 37 s | 10 / 0 / 5, 66 s |
| T4 | 42 / 0 / 0, 35 s | 42 / 0 / 0, 280 s |
| T5 | 15 / 3 / 2, 48 s | 15 / 4 / 1, 103 s |
| T6 | 15 / 6 / 0, 104 s | 15 / 6 / 0, 129 s |
| T7 | 27 / 5 / 0, 176 s | 27 / 5 / 0, 188 s |
| T8 | 3 / 0 / 8, 41 s | 3 / 0 / 8, 102 s |
| T9 | 58 / 0 / 0, 10 s (fake, symgate) | 72 / 0 / 0, 55 s |

(\*) Run again on its own after T2 got its per-interval causes: in the suite's
full run, its 6 long intervals (all slow renders of NESTED-1, 14-17 ms with
the plugin's draw under 0.1 ms) had been 2 FAILs.

The failing checks are the build's; each failed in both runs:

* T5 `plain-long-handover` (and `plain-handover` when a last frame at e = 1 is
  caught): the last overview frames of a close, at e = 1.00000 to five
  decimals but not exactly 1, lack the last pixel row and column of the window
  on NESTED-3 (its bottom and right border pixels show the wallpaper), so the
  picture changes by one pixel at the handover. A last frame at exactly e = 1
  matches (an earlier run caught one: no difference), so a run whose last
  frames all land exactly on 1 passes.
* T5 `switch-handover`, `switch-cover`: the cover after a switch shows the
  wallpaper from a texture at a quarter of the output's width and height,
  upscaled (a mean difference of 2.1 levels over about 830,000 pixels against
  the desktop that follows; the reference downscaled to a quarter and back
  matches the cover to 0.6).
* T6 `tile-click-NESTED-1/2/3`: a click on the right-hand tiles (15, 25, 35)
  does not commit: they lie under the shell's 640x1440 notifications layer,
  and the plugin tests the layer's geometry, not its input region.
* T6 `lone-alt` (O22), `leave` and `follow-mouse-1` (O21): a lone-Alt client
  toggles its menu over an Alt+Up open and close; the client under the pointer
  gets no pointer leave at open; with follow_mouse 1, an open and an Escape
  close move the keyboard focus to the window under the pointer.
* T7 `winclose` and `wsdestroy` in OPENING, OPEN and CLOSING (in CLOSING it
  depends on timing whether the tile is still drawn): when a window of a drawn
  tile closes while the overview is visible, Hyprland logs 8-16 times
  "CFullscreenController::isFullscreen ... doesn't have FS handler assinged.
  This should never happen" (8 per animation tick between the client's unmap
  and its destroy, from the wobble's shouldEnable() on a window that no longer
  has a workspace: Hyprland's own, also with the overview closed and without
  the plugin, as in some of T8's teardown closes; see `src/render.hpp`).
