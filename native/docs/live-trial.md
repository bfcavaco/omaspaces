# Omaspaces native: runbook for the live trial

This is the procedure for loading Omaspaces native into the user's own Hyprland
session (design §15.3), measuring it on real page flips, and comparing it with
the QML overview. The main session follows it. **Nothing in it runs without the
user's explicit OK**, given in chat for this trial. Each step that touches the
live session is marked **[OK]**. A yes to one step covers only that step.

This is the second trial. The first one ran `57f6883e9865` on the three monitors
below and gave four complaints (`status.md`, "Round A"): the zoom of the active
tile while navigating, pixelated tile images, no drag to swap tiles, and the
frame rate of the zoom into a tile. This build carries the fixes: Round A, the
native reorder (M3a) and the tile pictures (M2), with the review fixes.

What is at stake: the plugin runs inside the compositor. If it crashes, Hyprland
crashes with it, the session ends and **every open window closes**. The build
passed every test the nested harness can run (`status.md`, "Final acceptance"),
but this id has never run in the live session.

What the trial changes, and what it does not:

- It loads the build into the running Hyprland and rebinds Alt+Up **at runtime
  only**. Both last until the next config reload, unload or logout.
- No file in `~/.config` changes. The autostart is not touched, so the next login
  has no native overview and Alt+Up is the QML overview again.
- The state folder `~/.local/state/omaspaces/` is created (session marker, logs).

Conventions: commands run from `~/Work/OMASPACES` in a shell of the session (the
main session's Bash tool qualifies: it has the session's
`HYPRLAND_INSTANCE_SIGNATURE`). `ST` below is `~/.local/state/omaspaces`.

## 0. The build this runbook is for

| | |
|---|---|
| build id | `b6cc855d78ad` (`~/.local/lib/hyprland/omaspaces-native-b6cc855d78ad.so` once §1's `build.sh` has built it) |
| sources | `native/src` as committed in 4829b62 and unchanged since (later commits touch docs and tests only) |
| Hyprland | 0.57.2, commit `11cbc6c5`, `hyprland 0.57.2-12`, aquamarine 0.16.0, hyprutils 0.14.4, hyprlang 0.6.8, hyprgraphics 0.7.0, hyprcursor 0.1.14 |
| harness results | `docs/status.md` ("Final acceptance") and `test/README.md` ("Runs on build b6cc855d78ad"), all on this id: the smoke test, `accept.sh --full` (T1-T12, T9 with all its parts) and `review_regress.sh`. T9 runs `load.sh` and `unload.sh` (steps 2 and 8) against a nested instance. Steps 3-5 were dry-run in nested instances for the first trial and are unchanged |
| monitors | the three of `~/.config/hypr/monitors.lua`, left to right: LG HDR 4K, 3840x2160 at 60 Hz, scale 1.5; BenQ SW270C, 2560x1440 at 59.951 Hz, scale 1; LG UltraFine, 3840x2160 at 60 Hz, scale 1.5. All three are 2560x1440 logical. The harness runs three 2560x1440 outputs at scale 1 only. The two scale-1.5 monitors render 3840x2160 pixels, so their tile pictures and buffers are 2.25 times the harness's (design risk 11); fractional scale is M4 (design §12): no test of the suite covers it, and one nested run checked it by hand (open, arrows, Return, Escape at 3840x2160 scale 1.5: no error, sharp pictures; `status.md`, "Final acceptance") |

## 1. Preconditions

**The second VT first?** Design §15.2 puts a test session on a second VT before
this trial: Hyprland with the harness config on real DRM, no user apps, so a
crash there costs nothing. It has not been done, and this runbook does not cover
it. §5 below measures the same numbers in the live session (design §11.3 plans
T1 and T8 there too). Ask the user whether to do the second-VT run first or to go
straight to this trial. It is their call.

Ask the user to pick the moment, and to **save their work first**: unsaved
documents, a half-typed message, anything a crash would lose. Then check, all
read-only:

```sh
cd ~/Work/OMASPACES
git status --short native                       # must print nothing
native/build.sh                                 # must print .../omaspaces-native-b6cc855d78ad.so
                                                # (and "symgate: OK"); the first run compiles it into
                                                # ~/.local/lib/hyprland (about a minute), later runs
                                                # compile nothing
hyprctl -j version | jq -r '.tag, .abiHash'     # v0.57.2 and 11cbc6c5..._aq_0.16_hu_0.14_hg_0.7_hc_0.1_hlg_0.6
pacman -Q hyprland                              # hyprland 0.57.2-12
hyprctl -j monitors | jq -r '.[] | "\(.name) \(.width)x\(.height)@\(.refreshRate) scale \(.scale)"'   # the three of §0
hyprctl plugin list                             # hyprbars, and omaspaces-native 57f6883e9865 if the
                                                # first trial's load is still there (no logout since)
cat ~/.local/state/omaspaces/session 2>/dev/null   # "loaded 57f6883e9865 <instance> ..." in that case
cat ~/.local/state/omaspaces/strikes 2>/dev/null   # no line b6cc855d78ad
```

Stop and report instead of loading if any of these differ:

- **Another build id.** The sources or Hyprland changed after the acceptance run.
  Run the acceptance again first: `native/test/smoke.sh`, `native/test/t9_load.sh`
  and `native/test/accept.sh SO --full` (see `status.md`).
- **Another Hyprland**, or an update installed but the session not restarted
  since. `load.sh`'s staleness gates refuse that case anyway.
- **A strike for `b6cc855d78ad`**, or a build of ours loaded that `ST/loaded-path`
  does not name for this instance (loaded by hand). The first trial's
  `57f6883e9865`, loaded by `load.sh` in this session, is fine: step 2 unloads it
  before it loads the new id (`load.sh`, step 6).

Also, before loading:

1. **The QML fallback works.** Ask the user to press Alt+Up once and Alt+Up
   again: the QML overview opens and closes. If it does not, the shell has a
   problem of its own. Fix that first: QML is the fallback for every refusal.
2. **The escape hatches.** Tell the user, before anything is loaded:
   - one mouse click ends a stale pointer grab;
   - the lock (Super+Ctrl+L) cancels the overview at once, and the lock screen gets
     the keys;
   - on a text console (Ctrl+Alt+F3), log in and run
     `~/Work/OMASPACES/native/unload.sh` to unload the build. It finds the session
     by itself;
   - optionally, keep that console login open for the whole trial (log in on
     Ctrl+Alt+F3, then go back to the desktop's VT). The user's runtime folder
     `/run/user/1000` then outlives a crash, and with it Hyprland's own log (§8).
     `Linger=no` on this machine, so without a second login that folder goes with
     the session.

## 2. Load the build **[OK]**

```sh
~/Work/OMASPACES/native/load.sh; echo "exit $?"
tail -n 25 ~/.local/state/omaspaces/load.log
```

No environment variable is needed: `load.sh` takes the instance from
`HYPRLAND_INSTANCE_SIGNATURE`, and every other default is the real login's
(its header lists them). In about 20-30 s it:

1. takes its lock (`ST/load.lock`); the crash-loop guard has nothing to judge
   (no `ST/session`, or the first trial's marker for this same instance);
2. checks the kill switch (`ST/native-disabled`);
3. runs the staleness gates: the running compositor is `/usr/bin/Hyprland`, not
   deleted, with the same build-id, `abiHash` and library versions as the headers;
4. runs `build.sh`, which only prints the existing path;
5. runs the smoke test once for this id (`test/smoke.sh`, about 15 s): a hidden,
   nested headless sway and Hyprland, with nothing on screen. A pass goes to
   `ST/smoke-ok`;
6. unloads the first trial's `57f6883e9865` if this instance still has it (the
   path in `ST/loaded-path`), loads the new build with `hyprctl plugin load`,
   checks that the plugin list shows `b6cc855d78ad`, and writes `ST/session`
   (`loaded b6cc855d78ad <instance> ...`) and `ST/loaded-path`.

It notifies (notify-send) on every refusal and on the first load of an id. Exit
status 0 also covers "refused by a rule", so check the result:

```sh
hyprctl plugin list | grep -A3 omaspaces-native   # "... live workspace overview, build b6cc855d78ad"
hyprctl omaspaces state                           # {"open":false,"state":"CLOSED","broken":false,...,"build":"b6cc855d78ad",...}
cat ~/.local/state/omaspaces/session              # loaded b6cc855d78ad <instance> <boot-id> <time>
```

If `load.sh` refused, read `load.log`, report it, and **do not load by hand**.
`hyprctl plugin load` skips the gates, the smoke test and the session marker, and
both the crash-loop guard and `unload.sh` rely on those.

A plugin load also reloads Hyprland's configuration, as editing a config file
does. Nothing else changes yet: Alt+Up still opens the QML overview.

## 3. Route Alt+Up to the native overview, for this session only **[OK]**

```sh
hyprctl eval '
hl.unbind("ALT + UP")
local qml_press = nil -- os.time() of a press that went to QML (Hyprland runs this bind again at its release)
hl.bind("ALT + UP", function()
  if qml_press and os.time() - qml_press <= 2 then
    qml_press = nil -- that release: QML only, so the native overview cannot open on it
    hl.dispatch(hl.dsp.global("bfcavaco-omaspaces:toggle"))
    return
  end
  qml_press = nil
  local native = hl.plugin and hl.plugin.omaspaces
  local ok, handled = false, false
  if native and native.toggle then ok, handled = pcall(native.toggle) end
  if not (ok and handled) then
    qml_press = os.time()
    hl.dispatch(hl.dsp.global("bfcavaco-omaspaces:toggle"))
  end
end, { description = "Workspace overview", dont_inhibit = true })
hl.bind("ALT + SHIFT + UP", function()
  hl.dispatch(hl.dsp.global("bfcavaco-omaspaces:toggle"))
end, { description = "Workspace overview (QML)", dont_inhibit = true })'
hyprctl -j binds | jq -c '.[] | select((.key | ascii_upcase) == "UP" and (.modmask == 8 or .modmask == 9)) | {modmask, description}'
```

`hyprctl eval` answers `ok`. The check must list exactly two binds: modmask 8
"Workspace overview" (Alt+Up) and modmask 9 "Workspace overview (QML)"
(Alt+Shift+Up). This is the bind of design §5.5, applied at runtime instead of in
`bindings.lua`, with one guard added (below):

- Alt+Up calls the native overview. When the plugin is not loaded, or declines
  the press, it falls back to the QML overview. The plugin declines while the
  session is locked, after it marked itself broken, while `render:direct_scanout`
  is on, and while the QML overlay is mapped.
- Alt+Shift+Up always opens the QML overview, for comparison and for remove
  (Delete; native in M3b). Reorder and drag are native in this build (M3a).

**The guard (`qml_press`).** Hyprland 0.57.2 runs a Lua bind a second time, at
the key's release, when its press dispatched `global`. A bind that only calls
the plugin runs once. With design §5.5's bind as written, that second run calls
the plugin again. Take a press that closes the QML overview: the plugin declines
it, because the QML overlay is mapped. QML closes and unmaps its overlay
140-250 ms later (`Service.qml`: its exit or tile-grow time plus a margin). If the
key is still held then, the release run finds no overlay, and the native
overview opens. This was reproduced in the nested harness. The guard sends that
release run to QML only, which reacts to presses only. If the release run ever
goes missing, the next Alt+Up within 2 s goes to QML.

Both binds go away at the next configuration reload: a config file edit (a theme
change edits files too), `hyprctl reload`, a plugin load or unload, or a logout.
After that Alt+Up is the QML overview again. Run this step again to get the
native one back while the build is still loaded.

## 4. Try it

The user drives. Suggested tour, at their pace:

- **Open and close.** Alt+Up opens. Alt+Up again or Escape closes without
  switching. The zoom should start with the key, with no pause first.
- **Navigate.** Arrows, Tab, Home, End, and Alt+Left/Right across monitors.
  Return or Space switches to the selection; a click on a tile switches to it.
- **Double and triple presses.** Alt+Up twice quickly ends closed, three times
  ends open. Nothing of the overview may stay on screen after a close (no ghost).
- **Liveness.** Play a video on a workspace that is not shown. It keeps playing
  in its tile, during the zoom and in the mosaic.
- **Binds while open.** Every bind keeps working: Super+number, a screenshot
  (Print), media keys, Alt+Tab, the launcher. A launcher or menu that takes the
  keyboard closes the overview at once. So does the lock (Super+Ctrl+L).
- **Fullscreen.** With a fullscreen video on one monitor, open the overview. That
  monitor draws through a fallback path; the pointer must stay visible there.
  This machine draws the cursor in software.
- **After every close:** the keyboard goes to the window that had it, the pointer
  works everywhere, and no key or button stays pressed.
- **The first trial's four points.** Navigate with the arrows right after
  Alt+Up and while open: the tile you leave shrinks back at once and the zoom
  stays smooth (point 1). Small tiles should look sharp, like QML's thumbnails,
  not pixelated (point 2; tile pictures, design §7.8). Drag a tile onto another
  and use Shift+arrows to move the selected one (point 3; M3a, design §9.6).
  Return on a tile: the zoom into it should keep the frame rate (point 4).
  Watch these on the two scale-1.5 monitors as well as on the BenQ: the test
  suite runs scale 1 only (§0).
- **The Omasense cards.** In small tiles they are frosted from the tile's own
  wallpaper, as in QML, and are a snapshot taken at the open (D11). In the tile
  that zooms they stay live and frosted the same way; at full screen they must
  match the desktop.

A health check after a close (the plugin's own view of itself):

```sh
hyprctl omaspaces dump | grep -E '^(state=|selection |input )' | tr ' ' '\n' \
  | grep -E '^(state|held|seat_grab|our_grab|ours_in_stack|owned_keys|owned_by_us|cursor_override|closed_pending|broken|taken_buttons|leave_held)='
```

It prints 12 fields. Clean after a close is `state=CLOSED`, `cursor_override=-`,
and 0 for all the others. `seat_grab` counts any client's grab, so check with no
menu or popup open.

Known differences from QML. These are not bugs (design §8.5, `status.md`):

- the bar, dock and notifications stay above the overview and do not react while
  it is open (D1);
- other monitors' tiles are dimmed, not greyed (D3);
- a fullscreen window has square corners in its tile (O2);
- fine text shimmers a little during the zoom (O26);
- translucent windows in tiles blur against the desktop behind them, not against
  their tile;
- after a switch, a cover hides the shell's wallpaper slide for about 330 ms;
- a workspace switch by a bind while the overview is open moves the selection to
  the new active tile, where QML keeps the selected workspace;
- the cards in small tiles do not animate until the next open (D11, as in QML);
- a window with `no_screen_share` is a black box in its tile, and stays one in
  the zooming tile until it is full screen: at the last frame of a close the box
  turns into the window (D16, needs your OK);
- reorder is native (drag and Shift+arrow, M3a): it renumbers workspaces
  instead of moving windows (D15). Remove (Delete) stays QML's until M3b: use
  Alt+Shift+Up for it (D14). Shift+arrows and drags are not taken during the
  open's first 300 ms, where QML takes them (D17). The native one refuses to
  move guests and Omarchy's merged workspaces (D13); QML does not, so while a
  monitor is unplugged, do not reorder its merged workspaces in QML (Omarchy
  would send the wrong content back to it). Keys during a drag differ from QML
  on purpose but need your OK (D12): Escape cancels the drag and keeps the
  overview open (QML closes, and the move still lands at the release), Return
  is swallowed (QML switches and moves). Try both, and say which you want.

Decisions taken for you that need your OK: D11 (the cards' frost), D12 (keys
during a drag), D16 (`no_screen_share` in the zoom) and D17 (no reorder during
the open).

## 5. Measure T1 and T8 on real page flips **[OK]**

In the harness a frame's "presented" time is its commit, so latency, smoothness
and the prediction error were only relative (`status.md`, "Headless timing").
Here they come from real vblanks, and every limit of design §11.2 is judged.

**Privacy.** While `debug_timing` is on, the plugin writes **every key press**
(its key code and time) to `ST/timing.log`. During the measurement the user must
not type passwords or private text. Turn it off right after, and delete the log
once the reports are saved. The log grows while the screens update, by about
47 kB per second with 3 outputs in the harness (less with one), up to a 128 MB
cap.

```sh
R=native/test/tools/trial_report.py
L=~/.local/state/omaspaces/timing.log
OUT=~/.cache/omaspaces-native/trial/$(date +%Y%m%d-%H%M); mkdir -p "$OUT"
hyprctl -j monitors | jq -r '.[] | "mon \(.id) = \(.name) \(.refreshRate) Hz"' > "$OUT/monitors.txt"   # the log's mon= ids
HZ=59.951                                                                     # the slowest of the three (§0)
hyprctl eval 'hl.config({ plugin = { omaspaces = { debug_timing = 1 } } })'
```

A configuration reload (a config or theme edit, a plugin load or unload) sets
`debug_timing` back to the file's value, 0, and drops step 3's binds: run both
again after one. This machine has three monitors (§0): two at 60 Hz and one at
59.951 Hz. `trial_report.py` takes one rate for all, so use 59.951: a 60 Hz
output's refresh is about 0.01 ms shorter, far below its limits. T8's "summed over
the outputs" is the three outputs' render time summed per refresh. On three
2560x1440 outputs at scale 1 the harness's p99 was 14.2 ms with
`backdrop_blur` 1 (Round A, `status.md`), already over the 10 ms limit, and two
of these outputs render 2.25 times the pixels: a `T8-render` FAIL is expected
and is a result, not a stop. `monitors.txt` maps the log's `mon=` ids to names.

Then three phases. Before and after each one, take a mark with
`a=$(python3 -I $R --now)` and `b=$(python3 -I $R --now)`. The mark is
CLOCK_MONOTONIC in ns, the log's clock.

1. **Idle** (T1 idle, T2). Nothing plays on the visible workspaces. The user
   presses Alt+Up 20 times as open-close pairs: open, about 1 s, Alt+Up to close,
   about 1 s. Vary the rhythm: the presses should fall at random points of the
   refresh.
   ```sh
   python3 -I $R "$L" --hz $HZ --from $a --to $b --kind idle | tee "$OUT/idle.txt"
   ```
2. **Busy** (T1 busy). A 60 fps video plays on the active workspace of every
   monitor, so that a flip is often pending when the key comes. Any 60 fps video
   will do, or, for each monitor:
   `mpv --no-config --no-audio --loop-file=inf 'av://lavfi:testsrc2=size=1280x720:rate=60'`
   (a test pattern, closed afterwards). Then 20 presses again.
   ```sh
   python3 -I $R "$L" --hz $HZ --from $a --to $b --kind busy | tee "$OUT/busy.txt"
   ```
3. **Mosaic** (T8). A video plays on a hidden workspace. Open the overview, leave
   it open for 10 s without touching anything, then close it.
   ```sh
   python3 -I $R "$L" --hz $HZ --from $a --to $b | tee "$OUT/mosaic.txt"
   ```

Optional:

- **Cold start** (T1 cold, O25). The first press after a load: after an
  `unload.sh` and a `load.sh`, take a mark and have the user press once, then
  report with `--kind cold`. The unload and the load reload the config, so step 3
  and `debug_timing = 1` must be set again before the press.
- **`backdrop_blur`** (O4, T8's blur rule). Set
  `hyprctl eval 'hl.config({ plugin = { omaspaces = { backdrop_blur = 2 } } })'`,
  repeat phase 1, then set it back to 1. The §11.2 rule makes 2 the default if
  live blur (1) causes any interval over 1.5 refreshes. GPU time is not measured
  in M1.

Afterwards:

```sh
hyprctl eval 'hl.config({ plugin = { omaspaces = { debug_timing = 0 } } })'
python3 -I native/test/tools/presented.py --hz $HZ "$L" > "$OUT/presented-all.txt"   # the whole log, per output
rm -f "$L"                                                                   # key codes: do not keep
```

What `trial_report.py` prints is one line per check, `PASS`, `FAIL` or `INFO`:

| check | limit (design §11.2) |
|---|---|
| `T1-latency-idle` | per output, key -> first presented frame with e <= 0.95: p95 <= 20.7 ms, max <= 37.4 ms, and a frame for every key |
| `T1-latency-busy`, `-cold` | p95 and max <= 37.4 ms |
| `T1-first-e` | the first frame's e within 10 % of the curve at its presented time |
| `T2-intervals` | no presented interval over 1.5 refreshes inside the 300 and 220 ms animations (each one listed with its likely cause) |
| `T2-delta-e` | e between consecutive frames within 10 % of the curve's change |
| `O24-prediction` | presentation prediction error p95 <= 2 ms per output |
| `T8-cpu` | the plugin's draw CPU per monitor-frame: p50 <= 0.5 ms, p99 <= 1.5 ms |
| `T8-render` | the outputs' render time summed per refresh: p99 <= 10 ms |
| `T8-mosaic` | presented intervals while open: >= 99.5 % at one refresh |
| `health` | no fault, broken or watchdog event; cancels and declined toggles listed |

Read the results this way:

- **A FAIL here is a performance result, not a safety problem.** Report it with
  its line. Expected from the harness:
  - idle latency to the predicted vblank was p95 17.5-20.2 ms, close to the
    20.7 ms limit;
  - the plugin's draw CPU was p50 0.02-0.12 ms (limit 0.5 ms);
  - Hyprland's own render of a busy output is the main cost.
- **A `health` FAIL is a robustness problem.** Report it at once, with the
  timing log's `fault`, `broken` or `watchdog` lines (`grep -E ' (fault|broken|watchdog) ' "$L"`)
  and the Hyprland log (§7).

Keep `$OUT` (it holds no key codes) for the status update that follows the trial.

## 6. Compare with the QML overview

Alt+Shift+Up opens the QML overview in the same session. Compare, on the same
desktops:

- **Time to the first movement.** QML measured 260-350 ms from the key to its
  first zoom frame (commit `8072784`). The native one should move in the first
  refresh after the key (`T1-latency` above).
- **Videos.** In QML they freeze, or run at about 13 fps, in the tiles. In the
  native overview they keep playing.
- **Quick double Alt+Up.** QML could leave ghost frames; the native overview must
  not.
- **The close.** The native close ends on the live desktop with nothing swapped.
- **Look.** The layout and colours should match QML's. The differences are listed
  in §4.

The two do not mix:

- Alt+Up while the QML overview is open goes to QML and closes it: the plugin
  declines while the QML overlay is mapped. Its release goes to QML too (step
  3's guard), so the native overview does not open after it, however long the
  key is held.
- Alt+Shift+Up while the native overview is open opens QML, and the native one
  closes itself when the QML overlay maps.

## 7. What to watch for

Red flags. Stop the trial and roll back (§8) on any of these:

- **Input that stays stuck after a close:** keys reach no window, or the pointer
  reaches no window. Try one click, then Escape, then lock and unlock
  (Super+Ctrl+L). If it stays stuck, run `unload.sh`. Note what was on screen.
- **A notification "[Omaspaces native] an error in ... closed the overview"**
  (the plugin caught an exception), or **"[Omaspaces native] disabled for this
  session"** (three errors, or the drawn-or-cancel watchdog).
  `hyprctl omaspaces state` then shows `"broken":true`, and Alt+Up falls back to
  QML by itself. The build stays loaded but inert.
- **Anything of the overview left on screen after a close**, or a frozen frame.
- **A freeze of the whole desktop**: the compositor hangs. Give it 10 s, then go
  to a text console (§8).

Report, but no need to stop:

- visual differences not listed in §4;
- a tile that shows the wrong content;
- stutter during the zoom;
- a bind that did not work while the overview was open;
- the pointer missing over the overview on one monitor;
- keyboard focus in the wrong window after a close.

Things the harness could not test. Look at them on purpose:

- **X11 (XWayland) windows.** The harness runs without XWayland. Watch for an X11
  window that should get the keyboard after a close and does not.
- **The bar's popups and menus** (quickshell) opened while the overview is
  closing.
- **A real Chromium `--app` window or an Electron app** in a hidden tile.
  Chrome stood in for them.
- **Monitor hot-plug** (a DP or HDMI cable) while open: tested only with
  simulated outputs.
- **VT switching** (Ctrl+Alt+F3) while the overview is open: it goes through
  Hyprland's binds, which run before the overview's keys, so it should work.

Where to look:

```sh
grep -a '\[omaspaces\]' "$XDG_RUNTIME_DIR/hypr/$HYPRLAND_INSTANCE_SIGNATURE/hyprland.log" | tail -20   # the plugin's lines in Hyprland's log
hyprctl omaspaces state                                                                                  # open, state, broken, build
tail -n 20 ~/.local/state/omaspaces/load.log                                                             # load.sh and unload.sh
```

At load the plugin logs "Omaspaces native b6cc855d78ad loaded (state folder
...)". During use it logs nothing unless something is wrong. Expected
exceptions:

- with a fullscreen window on a monitor, one warning: "RENDER_POST_WINDOWS did
  not come on this render path; drawing at RENDER_LAST_MOMENT" (the fallback path
  in §4);
- "debug_timing log: ..." when the timing log is turned on.

A warning about theme colours or a wallpaper that was not found means the tiles
fall back to default colours or plain backgrounds. The trial can go on; report
it.

## 8. Roll back

**Unload.** This can be done from the desktop or from a text console:

```sh
~/Work/OMASPACES/native/unload.sh; echo "exit $?"
hyprctl plugin list                  # no omaspaces-native
```

`unload.sh` unloads the path `load.sh` recorded and checks the build is gone. The
plugin writes `b6cc855d78ad <instance>` to `ST/clean-exit`, and `unload.sh`
removes `ST/session` and `ST/loaded-path`. The unload reloads the configuration:
the file's Alt+Up bind (QML) comes back, and step 3's binds go away.

**From a text console**, when the desktop no longer takes input: Ctrl+Alt+F3, log
in, run `~/Work/OMASPACES/native/unload.sh`. It finds the instance in
`ST/loaded-path`. Then go back to the desktop's VT. If `hyprctl` gets no answer
there either (`hyprctl plugin list` hangs or fails), the compositor itself hangs.
Ending it closes every window, the same as a crash. It is the user's call:
`uwsm stop` ends the session.

**Kill switch:** `touch ~/.local/state/omaspaces/native-disabled`. It stops
`load.sh` from loading anything, also a run already in progress. It matters only
once `load.sh` runs at login (§10). During this trial, nothing loads the build
again unless someone runs `load.sh`.

## 9. After a crash

What happens:

- Hyprland dies and the session ends: every window closes, and the user is back
  at the login screen.
- At the next login nothing loads the build, because `load.sh` is not in the
  autostart. Alt+Up is the QML overview.
- `ST/session` still says `loaded b6cc855d78ad <old instance>`, and
  `ST/clean-exit` has no line for that instance.
- The next time `load.sh` runs, its crash-loop guard reads the newest Hyprland
  crash report newer than `ST/session`:
  - its backtrace names `omaspaces-native-`, it has no backtrace, or there is no
    report (a hang or a forced power-off): the id goes into `ST/strikes`, and it
    is never loaded again;
  - the backtrace names another plugin (for example `titlebars.so`, as in report
    1364): no strike;
  - only Hyprland and system frames: noted in `ST/hl-crashes`; the second such
    crash of the same id strikes it.

  A new build (any source change gives a new id) gets a new chance. To clear a
  strike by hand: `sed -i '/^b6cc855d78ad$/d' ~/.local/state/omaspaces/strikes`.
- A forced power-off or a hard reset while the build is loaded also counts as a
  crash: no `clean-exit` line and no report. A normal logout, reboot or shutdown
  writes `clean-exit`.

Collect the evidence first, before running `load.sh` or anything else. Do it from
the new session or a text console:

```sh
C=~/omaspaces-crash-$(date +%Y%m%d-%H%M); mkdir -p "$C"
r=$(ls -t ~/.cache/hyprland/hyprlandCrashReport*.txt 2>/dev/null | head -n 1); echo "newest report: ${r:-none}"
[[ -n $r ]] && cp "$r" "$C/"
pid=$(basename "${r:-x}" .txt); pid=${pid#hyprlandCrashReport}                  # the crashed Hyprland's pid
[[ $pid =~ ^[0-9]+$ ]] && coredumpctl info "$pid" > "$C/coredump-info.txt" 2>&1
cp ~/.local/state/omaspaces/{session,clean-exit,load.log,strikes,hl-crashes} "$C/" 2>/dev/null
sig=$(awk '{print $3}' ~/.local/state/omaspaces/session 2>/dev/null)               # the crashed instance
[[ -n $sig ]] && cp "/run/user/1000/hypr/$sig/hyprland.log" "$C/" 2>/dev/null     # only if /run/user/1000 survived (§1)
ls -la "$C"
```

`coredumpctl` also lists crashes of nested test instances. Match the core dump
by the pid in the report's file name, as above.

- The **crash report**, `~/.cache/hyprland/hyprlandCrashReport<pid>.txt`, has the
  signal, the backtrace and the tail of Hyprland's log. A frame naming
  `omaspaces-native-b6cc855d78ad.so` points at the plugin.
- The **core dump** (`coredumpctl info`, or the `omarchy-diagnose-crash` skill)
  has the full backtrace with symbols.
- `ST/timing.log` exists only if `debug_timing` was on. It holds key codes: look
  at its last lines (`tail -n 50`) for the state at the crash, then delete it.

How to report: give the folder to the main session and say what was happening,
roughly when, and whether the overview was open. Keep it private: the log tail
can name windows and files. Then the build stays off (no `load.sh`) until the
cause is fixed. The fix gets a new id, and that id goes through the harness again
(`smoke.sh`, `t9_load.sh`, `accept.sh --full`) before another trial.

## 10. After a successful trial: the bind and the autostart **[done 2026-12-08, user OK; dotfiles 8e54e27]**

The design waits a few days of trial use before this step (§15.4-15.6). Each
change needs its own OK, and they go together into one dotfiles commit.

1. **`~/.config/hypr/bindings.lua`.** Replace the Alt+Up block (today
   `hl.dispatch(hl.dsp.global("bfcavaco-omaspaces:toggle"))` in an `o.bind`) with
   design §5.5 plus step 3's release guard:

   ```lua
   -- ALT + UP: workspace overview. Omaspaces native (Hyprland plugin) when it is loaded and
   -- takes the press; the QML overview (plugin bfcavaco.omaspaces) otherwise. Hyprland runs
   -- this bind again at the key's release when its press dispatched `global`: that run goes
   -- to QML only (which reacts to presses only), so a press that closed QML cannot open the
   -- native overview on its release.
   local omaspaces_qml_press = nil
   o.bind("ALT + UP", "Workspace overview", function()
     if omaspaces_qml_press and os.time() - omaspaces_qml_press <= 2 then
       omaspaces_qml_press = nil
       hl.dispatch(hl.dsp.global("bfcavaco-omaspaces:toggle"))
       return
     end
     omaspaces_qml_press = nil
     local native = hl.plugin and hl.plugin.omaspaces
     local ok, handled = false, false
     if native and native.toggle then ok, handled = pcall(native.toggle) end
     if not (ok and handled) then
       omaspaces_qml_press = os.time()
       hl.dispatch(hl.dsp.global("bfcavaco-omaspaces:toggle"))
     end
   end, { dont_inhibit = true })

   -- ALT + SHIFT + UP: the QML overview, for comparison and for remove (until native M3b).
   o.bind("ALT + SHIFT + UP", "Workspace overview (QML)", function()
     hl.dispatch(hl.dsp.global("bfcavaco-omaspaces:toggle"))
   end, { dont_inhibit = true })
   ```

   The function looks the plugin up at every press. Without the build loaded,
   Alt+Up is exactly today's QML overview.
2. **`~/.config/hypr/autostart.lua`.** Add:

   ```lua
   -- Omaspaces native (Hyprland plugin): load it at login, in the background, after its
   -- crash-loop guard, kill switch, staleness gates and (once per build) smoke test.
   o.exec_on_start("/home/bfcavaco/Work/OMASPACES/native/load.sh")
   ```

   `o.exec_on_start` runs at Hyprland's start only, not at a config reload. From
   then on, every login runs `load.sh`. Alt+Up uses QML until the build is
   loaded, and every refusal notifies. After a Hyprland update, the first
   login's `load.sh` rebuilds and runs the smoke test (1-2 min) before loading.
3. **Commit in `~/Work/omarchy-dotfiles`**, under the global rule:
   - both paths are already in `files.txt`;
   - run `snapshot.sh`;
   - `git add` only `home/.config/hypr/bindings.lua` and
     `home/.config/hypr/autostart.lua`;
   - commit with a pt-PT message, for example "Alt+Up usa o Omaspaces nativo
     quando carregado; QML fica de reserva e em Alt+Shift+Up";
   - no push.

   Check where `snapshot.sh` puts the files before adding them.
4. **Rollback of this step.** For one login, `touch
   ~/.local/state/omaspaces/native-disabled`: the bind then always falls back to
   QML. For good, revert the two edits and commit again.

After this step, M1-live's exit criterion still applies: a day of normal use with
no crash and no stuck input, then the user's OK to keep it (design §12).
