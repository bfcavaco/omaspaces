# Omaspaces native: test tools

Test tools of design section 11.1, for the nested Hyprland of the test harness
(`native/test/harness`). They never touch the live session: the C tools refuse
to connect anywhere but the harness's nested compositor, and the Python tools
only read logs and recordings.

| Tool | What it is for |
|---|---|
| `vkbd` | virtual keyboard with the standard "us" keymap and millisecond-exact sequences (`'alt+up' 50 'alt+up'`) |
| `layerclient` | a wlr-layer-shell surface on any layer: wallpaper, bar, card or overlay stand-ins, optionally live (moving bar and counter) |
| `lockclient` | ext-session-lock client without a password: locks, logs every key, unlocks on a signal or a timer |
| `conflog` | xdg-toplevel window that logs configures (including `suspended`), focus, keys, pointer and frame callbacks |
| `presented.py` | analyses the plugin's `debug_timing` log: presented intervals, key-to-frame latency, delta-e against the curve |
| `trial_report.py` | the T1, T2, O24 and T8 verdicts from a timing log taken on real page flips, between two marks (the live trial, `native/docs/live-trial.md`) |
| `framediff.py` | per-region differences between the frames of a recording (ghost and liveness checks) |
| `framecap` | ext-image-copy-capture of one output: a ring of the last N frames with their presentation times, written as PPM |
| `s2log` | logs the nested instance's Socket2 events (`openlayer>>`, `omaspaces>>opened`, ...) |
| `pixdiff` | per-channel difference of two PPM images, with masks, a region and a histogram |
| `../pages/video.html` | local page: canvas redrawn on every animation frame next to a `<video>` given in the query string |
| `../pages/app.html` | local page: a quiet web-app stand-in (header, list, a clock once per second) |

## Build

```sh
native/test/tools/build.sh            # all C tools; prints the output folder
native/test/tools/build.sh --force vkbd
```

Binaries go to `$HOME/.cache/omaspaces-native/tools/` (override with
`OMASPACES_TOOLS_DIR`; a folder inside the repository is refused). The client
code of the protocols is generated there, in `gen/`, by `wayland-scanner`:
xdg-shell, ext-session-lock-v1, pointer-constraints, relative-pointer,
ext-image-capture-source-v1, ext-image-copy-capture-v1 and
ext-foreign-toplevel-list-v1 from the system's wayland-protocols,
wlr-layer-shell v5 and virtual-keyboard v1 from `proto/` (this system installs
no XML for those two; both were reconstructed and checked against the wire
signatures in Hyprland 0.57.2). `pixdiff` is plain C (no Wayland, no guard). Needs gcc, pkg-config, wayland-scanner,
libwayland-client and libxkbcommon. The build is warning-free with
`-Wall -Wextra -Wshadow -Wformat=2`. A tool is rebuilt only when its sources
or protocol XML are newer.

The Python tools need only `python3 -I` (standard library) and, for
`framediff.py`, ffmpeg and ffprobe.

## The harness guard (all C tools)

Before sending anything, every C tool checks, and exits with status 3 and the
reason (`REFUSING: ...`) on any failure:

- `HARNESS_DIR` is set, absolute and a folder; `WAYLAND_SOCKET` is unset;
- `WAYLAND_DISPLAY` is a plain `wayland-N` and equals `$HARNESS_DIR/state/wl_socket`,
  a socket in `$XDG_RUNTIME_DIR`;
- `state/sig` is a well-formed signature that is not in `state/live.sigs` (the
  instances that existed before `start.sh`, the live session among them), and
  `HYPRLAND_INSTANCE_SIGNATURE`, if set, is not live and equals it;
- that instance's `hyprland.lock` names `state/hypr.pid` and this socket, no
  live instance's lock file names either, and no other instance claims the socket;
- `/proc/<pid>/cmdline` of that pid has `$HARNESS_DIR/conf/hyprland.lua` and
  its environment has `HARNESS_DIR=$HARNESS_DIR`;
- after connecting, `SO_PEERCRED` of the socket is that pid (and our uid).

`run-client.sh` sets all of this up. `vkbd --check-env` runs only the checks
(no connection) and prints `ok sig=... wl=... pid=...`. Tools that talk to
Hyprland's own sockets (`s2log`, `layerclient --workspaces`) open only
`$XDG_RUNTIME_DIR/hypr/<state/sig>/.socket.sock` or `.socket2.sock` of that
checked signature and verify `SO_PEERCRED` against the nested pid, like
`hctl.sh`.

## Running them

All examples assume:

```sh
HS=native/test/harness                    # start.sh, run-client.sh, hctl.sh, rec.sh, shot.sh
T=$HOME/.cache/omaspaces-native/tools
H=$HOME/.cache/omaspaces-harness/default  # the instance dir (HARNESS_DIR)
```

Long-lived clients: `$HS/run-client.sh NAME CMD...` (log in
`$H/logs/client-NAME.log`, pid in `$H/state/clients/NAME.pid`, stopped by
`stop.sh`). One-shot tools: `$HS/run-client.sh -f CMD...`.

The C tools log one event per line, `<CLOCK_MONOTONIC ns> <event> key=value ...`,
the same shape as the plugin's `debug_timing` log, so logs can be merged and
sorted. `--log PATH` writes to a file (line-buffered), `--log -` to stdout.
Key events carry the key's own time (`time_ms`, CLOCK_MONOTONIC ms, like
libinput) and `lag_ms` = receipt minus that time.

## vkbd

```
vkbd [--hold MS] [--type-delay MS] [--settle MS] [--log PATH|-] [-f FILE|-]
     [--dry-run|--check-env] STEP...
vkbd --idle [--log PATH|-]
```

Steps run in order on an absolute schedule (pauses and holds never drift):

| Step | Meaning |
|---|---|
| `CHORD` | tap: press the keys in order, release in reverse (`alt+up`, `super+1`, `ctrl+alt+code:11`, `Return`) |
| `NUMBER`, `sleep:NUMBER` | pause in ms after the previous step |
| `key:CHORD` | tap, for a chord that is a bare number (`key:1`) |
| `press:CHORD` / `release:CHORD` | hold / let go (released in reverse order) |
| `type:TEXT` | ASCII text, Shift added where the "us" layout needs it |

Keys: `a`-`z`, `0`-`9`, `Up Down Left Right`, `Return` (`enter`), `Escape`
(`esc`), `Tab`, `Home`, `End`, `space`, `Delete` (`del`), `BackSpace`,
`Prior`/`Next` (`pgup`/`pgdn`), `Insert`, `F1`-`F24`, `KP_Enter`, any other
keysym name of the "us" layout (case-insensitive), `code:NN` (XKB keycode as in
Hyprland binds, evdev + 8) and `evdev:NN`. Keypad digits need NumLock in "us":
use `code:NN` for them. Modifiers: `ctrl shift alt super` (`logo win meta
mod4`), `altgr`/`ralt`, `rctrl`, `rshift`, `rsuper`.

Options: `--hold MS` press-to-release time of a tap (default 0: both in the
same batch, so `'alt+up' 50 'alt+up'` presses 50 ms apart); `--type-delay MS`
between the characters of `type:`; `-f FILE` reads more steps (whitespace
separated, `#` comments); `--dry-run` resolves and prints the steps without
connecting; `--settle MS` (default 100) see below; `--idle` attaches a keyboard
and sends nothing until SIGTERM/SIGINT. Keys still held at the end or on a
signal are released. Exit 0, 1 error, 2 usage, 3 refused, 130 interrupted.

```sh
$HS/run-client.sh kbd $T/vkbd --idle                  # once per harness session (see below)
$HS/run-client.sh -f $T/vkbd alt+up                   # one Alt+Up
$HS/run-client.sh -f $T/vkbd --log - alt+up 50 alt+up # double press, 50 ms apart
$HS/run-client.sh -f $T/vkbd press:alt up 30 up release:alt   # Alt held over both taps
$HS/run-client.sh -f $T/vkbd --hold 80 super+1
$HS/run-client.sh -f $T/vkbd 'type:Hello, world!' Return
$HS/run-client.sh -f $T/vkbd --dry-run ctrl+alt+Delete
```

Behaviour of the nested Hyprland that vkbd handles:

- **The seat has a keyboard only while a virtual keyboard exists.** When the
  first one appears, clients bind `wl_keyboard`, and a key sent at once can be
  lost by a client still binding (seen with lockclient). Keep one
  `vkbd --idle` running for the whole session (like a real keyboard); without
  it, vkbd waits `--settle` ms before its first step whenever the seat had no
  keyboard. The same holds for the pointer: keep a `tools/vptr ... sleep 600000`
  running if a client must not miss its first pointer event.
- **Modifiers must be sent explicitly.** Hyprland does not derive them from
  virtual key events; vkbd sends a `modifiers` request after every key that
  changes them (without it, Alt+Up binds do not fire and clients see no Alt).
- Hyprland delivers each modifier change to clients twice; keys once.
- The keymap is the standard evdev/pc105/us keymap compiled with the
  `XKB_DEFAULT_*` environment ignored, so binds match both by keycode and by
  keysym. Measured: every Alt+Up press fired the test bind exactly once
  (single, 50 ms double, 0 ms triple, Alt held over two taps).

## layerclient

```
layerclient [--layer background|bottom|top|overlay] [--namespace NAME] [--color RRGGBB[AA]]
            [--moving] [--box X,Y,W,H | --edge top|bottom|left|right [--thickness N]]
            [--exclusive N] [--keyboard none|exclusive|on_demand] [--output NAME]
            [--seconds N] [--log PATH|-] [--log-frames] [--rects X,Y,W,H[:...]]
            [--image FILE.bgra | --workspaces DIR [--slide-ms N]]
            [--input-rects X,Y,W,H[:...]|none]
```

Defaults: layer `top`, namespace `omaspaces-test`, colour `3060a0` (`AA` < `ff`:
translucent), full output, exclusive zone -1 (or the thickness with `--edge`,
default 48), keyboard `none`. `--moving` redraws on every frame callback a bar
that crosses the surface in about a second and a 6-digit frame counter, so
recordings show whether the layer is live; without it the surface is drawn
once. `--output` takes a `wl_output` name (`NESTED-2`). SIGUSR1 unmaps
(destroys the surface), the next SIGUSR1 maps it again; SIGINT/SIGTERM exit
cleanly; the compositor's `closed` exits. Log events: `map`, `configure`,
`closed`, `unmap`, `frame` (with `--log-frames`), `s2` (a Socket2 workspace or
monitor event arrived: `event=` and its arrival time `rx_ns=`), `ws` (the
active workspace of `--output`, asked after that event), `slide_start`,
`slide_end`, `exit`.

Stand-ins for the shell's full-output layers (scene-live.sh):

- `--rects X,Y,W,H[:...]` draws only these boxes (surface coordinates) in
  `--color` on a transparent surface: the cards of a full-size layer. With
  `--moving` the bar and counter go in the first box.
- `--input-rects X,Y,W,H[:...]|none` sets the input region: only these boxes
  take the pointer, the rest passes through (the shell masks its layers the
  same way). Default: the whole surface.
- `--image FILE` shows a raw BGRA image of exactly the configured size
  (`magick in.png -depth 8 BGRA:FILE`).
- `--workspaces DIR` is a per-workspace background like bfcavaco.background:
  `DIR/wp-<id>.bgra` (else `DIR/wp-0.bgra`, else the colour) for the active
  workspace of `--output`, followed through the nested instance's Socket2
  events, with a horizontal easeOutQuint slide of `--slide-ms` (default 300,
  0 switches at once) towards the higher id. The slide's clock starts when the
  Socket2 event arrived (`rx_ns` of the `s2` line), not after the Socket1 query
  that follows it, as a client animating from the event would; `rx_ns` against
  the compositor's change gives Socket2's delivery delay.

```sh
$HS/run-client.sh wall $T/layerclient --layer background --namespace test-wall --color 203040 --output NESTED-1
$HS/run-client.sh bar  $T/layerclient --layer top --edge top --thickness 40 --namespace test-bar --output NESTED-1
$HS/run-client.sh card $T/layerclient --layer bottom --box 200,200,800,500 --moving --output NESTED-2
$HS/run-client.sh qml  $T/layerclient --layer overlay --namespace bfcavaco-omaspaces --keyboard exclusive --color 00000080
kill -USR1 "$(cat $H/state/clients/card.pid)"      # unmap; again to map
```

Note: Hyprland fades layers in and out (about half a second in the harness
config, in steps of 1-2 luma levels per frame at the end); see framediff.py.

## lockclient

```
lockclient [--color RRGGBB] [--seconds N] [--log PATH|-]
```

Locks with ext-session-lock-v1, draws the colour (default `601818`) and the
number of key presses on every output (outputs added later too), logs every
keyboard event, and unlocks on SIGUSR1 (or SIGINT/SIGTERM/SIGHUP) or after
`--seconds N`. If the compositor never sends `locked` within 2 s the lock is
destroyed. Log events: `lock_requested`, `configure`, `locked`, `finished`,
`kbd_keymap`, `kbd_enter` (keys already held), `kbd_leave`, `key` (`time_ms`,
`lag_ms`, `sym`), `mods`, `unlock_requested`, `unlocked`/`not_locked`.
Exit 0 locked and unlocked, 1 never locked or error, 2 usage, 3 refused.

```sh
$HS/run-client.sh lock $T/lockclient --log $H/out/lock.log
$HS/run-client.sh -f $T/vkbd a b alt+up               # keys go to the lock screen, binds do not fire
kill -USR1 "$(cat $H/state/clients/lock.pid)"         # unlock
$HS/run-client.sh -f $T/lockclient --seconds 5 --log -
```

## conflog

```
conflog [--app-id ID] [--title TEXT] [--size WxH] [--color RRGGBB] [--log PATH|-]
        [--motion] [--no-frame-log] [--lone-alt] [--lock-pointer] [--popup-grab] [--dnd]
```

An xdg-toplevel (xdg_wm_base v6, so the compositor can send `suspended`) that
logs `configure` (size, `states=`, `suspended=`, `activated=`), `configure_ack`,
`close` (and exits), `bounds`, `wm_caps`, `surface_enter`/`surface_leave`,
`frame` (`n`, `cb_ms`, `dt_ms` since the previous callback; off with
`--no-frame-log`), `kbd_enter`/`kbd_leave`, `key`, `mods`, `ptr_enter`/`ptr_leave`,
`button` (`lag_ms`), `axis` and, with `--motion`, `motion`. It redraws a
6-digit counter on every frame callback and four status squares at the top
left: activated green, suspended red, keyboard focus yellow, pointer inside blue.
Focus and pointer lines end with `surface=main|popup|other|none`.

Clients that need special care when the overview takes the input (design
§9.1, §9.2; O21 and O22):

- `--lone-alt` behaves like an app with a menu bar on a lone Alt: an Alt
  press with no other key held arms it (`alt_armed`), any other key or button
  disarms it, and the Alt release while armed toggles the menu
  (`menu_toggle shown= n=`, a magenta strip at the top). If the overview's
  Alt+Up reaches the client only as a lone Alt, the menu flips.
- `--lock-pointer` keeps a persistent `zwp_locked_pointer_v1` on the window
  (`ptr_locked`, `ptr_unlocked`; with `--motion` also `rel_motion`; a cyan
  fifth square while locked), like a game or a 3D viewer.
- `--popup-grab` and a right click open a grabbing `xdg_popup` (240x160 at
  the pointer; `popup_open`, `popup_configure`, `popup_done` when the
  compositor dismisses it); `--popup-grab` also opens it on the `p` key.
- `--dnd` starts a drag (text/plain, copy or move) on a left button press
  inside the window and logs both sides: `dnd_start`, `dnd_target`,
  `dnd_send`, `dnd_action`, `dnd_drop_performed`, `dnd_finished`,
  `dnd_cancelled`, `offer_enter` (`own=1` for its own drag), `offer_leave`,
  `offer_motion` (with `--motion`) and `offer_drop`.

```sh
$HS/run-client.sh clog $T/conflog --app-id clog --log $H/out/clog.log
$HS/hctl.sh dispatch 'hl.dsp.focus({ workspace = 12 })'   # hide it: configure ... suspended=1
grep -E ' (configure|frame) ' $H/out/clog.log | tail
```

Measured in the harness: `suspended` arrived about 12 ms after its workspace
was hidden; frame callbacks continued during the workspace slide (about 0.7 s)
and then stopped; on showing it again, `suspended` cleared and callbacks
resumed at the refresh rate within about 13 ms.

## framecap

```
framecap --output NAME --dir DIR [--ring N] [--seconds S] [--log PATH|-] [--cursor]
```

Captures every frame of one output with ext-image-copy-capture-v1 (an
ext-output-image-capture-source of the `wl_output` named `NAME`) into a ring
of the last N shm buffers (2-64, default 12; XRGB8888 preferred). Each capture
asks for the full damage. The log has one line per frame, `frame seq=
pres_ns= ready_ns= dt_ms= damage=x,y,w,h`; `pres_ns` is the frame's
presentation time from the protocol, which Hyprland sets at the output commit
(it matched the plugin's `presented t=` within about 11 us). On SIGUSR1,
SIGINT, SIGTERM or after `--seconds` it writes the ring as
`DIR/frame-<seq>.ppm` (RGB, binary) and `DIR/frames.tsv` (`seq pres_ns
ready_ns dx dy dw dh file`) and exits. `--cursor` paints the cursor. Exit 0,
1 error, 2 usage, 3 refused.

Hyprland copies a frame at the commit of the output, so a capture misses a
frame while the previous copy is still pending: measured on the live-like
scene, about every other frame under load. To compare "the last overview
frame" with "the first plain frame", match the captures to the plugin's
timing log by `pres_ns` and check that the frames you need were caught.

```sh
$HS/run-client.sh cap $T/framecap --output NESTED-3 --dir $H/out/cap --ring 16 --log $H/out/cap.log
$HS/hctl.sh omaspaces toggle; sleep 1; $HS/hctl.sh omaspaces toggle; sleep 1
kill -USR1 "$(cat $H/state/clients/cap.pid)"; cat $H/out/cap/frames.tsv
```

## s2log

```
s2log [--log PATH|-] [--filter PREFIX[,PREFIX...]] [--seconds S]
```

Connects to the nested instance's Socket2 (after the harness guard and a
`SO_PEERCRED` check of the socket) and logs each event as `<ns> s2
name>>data`. `--filter` keeps the events whose line starts with one of the
prefixes (`openlayer,closelayer,omaspaces`). Used for O8: the plugin's
`openlayer>>bfcavaco-omaspaces` and `omaspaces>>opened` at the open,
`closelayer>>bfcavaco-omaspaces` and `omaspaces>>closed` at CLOSED.

```sh
$HS/run-client.sh s2 $T/s2log --filter openlayer,closelayer,omaspaces --log $H/out/s2.log
```

## pixdiff

```
pixdiff A.ppm B.ppm [--mask X,Y,W,H]... [--region X,Y,W,H] [--threshold T] [--max N] [--diff OUT.ppm]
```

Compares two binary PPM images of the same size (8 bits per channel) channel
by channel and prints one line:

```
max=3 over=12 pixels=3686400 mean=0.0001 bbox=100,40,8,3 hist=3686388,0,0,12,0,0,0,0 worst=104,41
```

`max` is the largest channel difference, `over` the number of pixels whose
difference exceeds `--threshold` (default 2), `bbox` their bounding box,
`hist` the pixel counts by difference (0, 1, 2, 3-4, 5-8, 9-16, 17-32, 33+).
`--mask` (repeatable, up to 64) ignores boxes such as live video,
`--region` compares only one box, `--diff` writes an image that is black where
the pixels are equal and shows the difference amplified 8x elsewhere (masked
boxes dark blue). Exit 1 when `--max N` is given and `max` > N, 2 on errors
(sizes differ, not a P6 file with maxval 255; ImageMagick writes 16-bit PPM
unless given `-depth 8`). `shot.sh OUTPUT FILE -t ppm` writes the input.

## presented.py

```
python3 -I presented.py [OPTIONS] LOG [LOG...]       # '-' reads stdin
python3 -I presented.py --selftest
```

Reads the plugin's `debug_timing` log (`hl.config({ plugin = { omaspaces =
{ debug_timing = 1 } } })`; `timing.log` in the plugin's state folder,
`$XDG_STATE_HOME/omaspaces`, which in the harness is
`$HARNESS_DIR/xdg/state/omaspaces`). Per output it prints: presented
intervals in refresh periods (overall and inside zoom animations, with the
count over 1.5 periods and the likely cause of each one, see below),
key-to-first-frame latency (from the key's own time to
the presentation of the first frame with e <= 0.95) with p50/p95/max, and the
same to that frame's predicted presentation (`latency_pred_ms`, the `t=` of its
`begin` line: in the harness the only time that stands for a vblank), the
first frame's e against the curve, delta-e between consecutive presented
frames against the curve's change between their timestamps, the prediction
error |predicted t - presented| and render begin-to-post times. The first
frame's e and delta-e are also checked at the times the plugin predicted (the
`t=` of each `begin` line): "... at its predicted time" and "delta-e vs curve
at the predicted times".

**Headless timing.** In the nested harness a `presented` event comes at the
commit, about one refresh before the vblank the plugin predicted (aquamarine
paces frames with a timer; there is no vblank). There the prediction error is
about one refresh, the latency runs from the key to the commit of the first
zoomed frame, and the checks at presented times fail by construction. Read the
"at predicted" lines (the plugin's own consistency) and the latencies as
relative numbers; absolute latency and the prediction error (O24) need real DRM
page flips.

Lines are `<ns> <event> key=value ...`; event names are matched without case
or punctuation. The plugin's events (see `native/README.md`, Timing log) and
how they are read:

| Meaning | The plugin writes | Also accepted | Keys used |
|---|---|---|---|
| key stamp | `key code= time_ms= at= age_ms=` | `key_stamp`, `keystamped`, `keypress`, `stamp` | `time_ms=` (the key's own time), refined by `at=` (the plugin's stamp) when `at` lies within 1.05 ms after it; a missing or implausible time (wtype sends 0) falls back to `at=`, else the line's time. Also `key_ns=`, `state=pressed\|released` |
| toggle | `toggle source= want= state= anchor= key_age_ms= declined= e=` | `anchor` | `state=` (the state before the toggle), `want=open\|close\|toggle`, `declined=<why>\|-`, `anchor=` ns; without `state=`: `dir=open\|close` |
| close | `close`, `commit` | | a close anchored at the last key stamped within 5 ms before the line, else at the line |
| cancel | `cancel` | `cancelled` | an instant close at the line's time |
| transition | `state from= to= serial= announce=` | `transition` | state names; may carry a segment |
| segment | (none) | `segment`, `seg`, `retarget`, `anim`, `zoom` | `from= to= start= dur_ms=\|dur= curve=` |
| render begin | `begin mon= render= ctx= snap= cap= t= lead_ms= state= e=` | `render_begin`, `frame` | `mon= t=` (predicted presentation) `e=` |
| render end | `post` | `render_post` | `mon=` |
| plugin draw | `draw mon= stage= ... cpu_us=` | | `mon= cpu_us=` (the plugin's own draw time, summed per frame) |
| presented | `presented mon= t= state=` | `present`, `presentation` | `mon= t=` |

`pump`, `wake`, `preblur`, `culled`, `fault`, `load` and `unload` are counted
as "not analysed"; the plugin's other events (`input`, `keyact`, ...),
unknown events and malformed lines are counted and skipped. A render is paired
with the next presentation of its output, never with one more than 250 ms
later (a log cut into windows, as the tests do). Times in ms or us
are converted to ns by the unit that puts them closest to the line's own
timestamp. Curves: `easeOutQuint` (default, bezier 0.23,1,0.32,1), `qml`
(0.3,0,0.15,1), `outCubic`, `linear`, `bezier:x1,y1,x2,y2`. The plugin writes no
segment lines, so segments are inferred from its toggles with its own rules:
open 1 -> 0 in `--open-ms` from the anchor; a toggle while opening or open
reverses to 1 in max(1 refresh, `--close-ms` x (1 - e0)); while closing, back to
0 in max(1 refresh, `--open-ms` x e0). Declined toggles and toggles that change
nothing are skipped. Each opening from the closed desktop takes one key for the
latency: the last one stamped from 50 ms before its start to 1 ms after.

**Long intervals.** Each presented interval over 1.5 refreshes inside an
animation is listed (JSON: `over_1_5_in_animation_gaps`, counted in
`over_1_5_causes`) with its likely cause, read from the renders (begin -> post,
any output: they share one thread) that overlap it: `plugin-draw` (a plugin
draw of 2 ms or more, or plugin draws filling a quarter of the interval),
`slow-render` (one render of 0.75 refresh or more while the plugin's draw in
it was short), `busy` (the renders filled half the interval or more),
`skipped` (other outputs rendered, the thread was mostly idle, and this output
began no frame: no frame was asked for it in time) and `stall` (nothing was
rendered on any output). In the nested harness `slow-render`, `busy` and
`stall` are the compositor's rendering and scheduling; T2 fails only on
`plugin-draw` and `skipped`.

Options: `--hz` (default: from the log, else measured, else 59.951),
`--threshold 0.95`, `--window-ms 1000`, `--delta-tol 0.10`,
`--delta-floor 0.002`, `--open-ms 300`, `--close-ms 220` (the plugin's
`open_ms` and `close_ms`), `--per-key`, `--json`. Checks for scripts, exit 1
when violated: `--max-p95-ms MS`, `--max-ms MS`, `--max-interval N` (more than N
animation intervals over 1.5 refreshes). T1's limits at 59.951 Hz (meaningful
on real hardware only, see above):

```sh
python3 -I presented.py "$H/xdg/state/omaspaces/timing.log" --max-p95-ms 20.7 --max-ms 37.4 --max-interval 0
```

`--selftest` builds a synthetic 3-output log (one output skipping the first
vblank after each key, a 50 ms double press, logged and inferred segments,
ms-rounded key times, junk lines) and checks every number against the known
answer, and the long-interval causes on hand-made renders (one per cause).
Checked on real plugin logs: the integration run's 20 Alt+Up cycles on 3
outputs (see `native/docs/status.md`).

## trial_report.py

```
python3 -I trial_report.py --now                       # a mark: CLOCK_MONOTONIC in ns
python3 -I trial_report.py LOG [--from NS] [--to NS] [--kind idle|busy|cold] [--hz HZ] [--json]
```

For timing logs taken on real page flips: the live trial
(`native/docs/live-trial.md`, §5) or a second-VT session. There a `presented`
time is a real vblank, so the limits of design §11.2 are judged, which the
harness cannot do (see "Headless timing" above). Only the log's lines between
the two marks count, so one log can hold several phases. `--hz` is the
monitors' refresh rate (default 59.951; the live trial passes `hyprctl -j
monitors`' value). It is never measured from the log, as `presented.py` would
without it: frames presented on every other vblank would halve it and double
every limit. `presented.py` does the frame analysis; this script adds the T8
numbers and prints one line per check, `PASS`, `FAIL` or `INFO` (nothing to
judge in the window, or a number with no limit):

| Check | Limit (refresh = 1 / hz) |
|---|---|
| `window` | INFO: lines, toggles, opens, keys and outputs in the window |
| `health` | no `fault`, `broken` or `watchdog` event; cancels and declined toggles listed |
| `T1-latency-<kind>` | per output, key -> presented frame with e <= 0.95: idle p95 <= 1 refresh + 4 ms (20.7 ms at 59.951 Hz), max <= 2 refreshes + 4 ms (37.4); busy and cold p95 and max <= 2 refreshes + 4 ms; a frame on every output for every opening key |
| `T1-first-e` | the first frame's e within 10 % of the curve at its presented time |
| `T2-intervals` | no presented interval over 1.5 refreshes inside the animations (with `presented.py`'s causes) |
| `T2-delta-e` | e between consecutive presented frames within 10 % of the curve's change |
| `O24-prediction` | \|predicted - presented\| p95 <= 2 ms per output |
| `T8-cpu` | the plugin's draw CPU per monitor-frame (`draw ... cpu_us=`): p50 <= 0.5 ms, p99 <= 1.5 ms |
| `T8-render` | render begin -> post of the outputs, summed per refresh while the overview is up: p99 <= 10 ms |
| `T8-mosaic` | presented intervals between two frames presented while OPEN: >= 99.5 % at 1 refresh |
| `render-per-output`, `gpu` | INFO: render times per output; GPU time is not measured (M1 has no timer queries) |

Exit status: 0 nothing failed, 1 a check failed, 2 the log could not be read or
the window is empty. In the harness `T1-first-e`, `T2-delta-e` and
`O24-prediction` fail by construction ("presented" is the commit there).
Checked on the acceptance run's evidence of `57f6883e9865`: on T1's logs it
gives T1's per-output latencies (idle and busy), and on T8's `backdrop_blur` 1
logs T8's intervals, mosaic shares and summed render times, to the digit (the
draw CPU's p99 within 0.5 %: another percentile rule). Also run in a nested dry
run of the live trial's measurement steps.

## framediff.py

```
python3 -I framediff.py [OPTIONS] VIDEO
python3 -I framediff.py --selftest
```

ffmpeg decodes and computes, per region and per pair of consecutive frames
(or each frame against one reference frame), on the luma plane: the mean and
maximum absolute difference and the fraction of pixels above `--thresh`
(default 4 levels). A pair "changed" when more than `--min-pixels` (default 0)
pixels are above the threshold. Per region it prints changed/static pairs,
the longest static run, the longest time without a change, and the time
intervals in which the region changed.

| Option | Meaning |
|---|---|
| `--region [NAME=]X,Y,W,H`, `-r` | region in video pixels, repeatable; default the whole frame (`full`); clipped to the frame |
| `--against prev\|first\|last\|N` | compare with the previous frame (default) or with one fixed frame (index, negative from the end) |
| `--thresh LEVELS`, `--min-pixels N` | what counts as a change |
| `--from S`, `--to S` | analysis window in pts seconds |
| `--expect NAME:static` | exit 1 if the region changed in the window |
| `--expect NAME:live[:MS]` | exit 1 unless it changed in every pair (or at least every MS ms) |
| `--expect NAME:changes=A[-B]` | exit 1 unless the number of changed pairs is A (or A..B) |
| `--pairs`, `--tsv FILE\|-`, `--json` | per-pair table, file, or everything as JSON |

A pair is reported at the time of its later frame. Recordings from `rec.sh`
are variable frame rate (one frame per compositor frame with damage; `-D` for
every refresh) with the compositor's timestamps. Static pixels compare
exactly equal there; `--thresh 4` absorbs encoder noise next to moving
content. Slow fades change by less than that per frame: use `--thresh 0`, or
`--against last` to see when the picture reached its final state.

```sh
f=$H/out/card.mkv; $HS/rec.sh NESTED-2 2 "$f"
python3 -I framediff.py "$f" -r card=200,200,800,500 -r wall=2250,100,250,250 \
    --expect card:live --expect wall:static        # the --moving card of the layerclient example
python3 -I framediff.py "$f" -r tiles=0,0,2560,1440 --against last --from 1.0   # ghosts after settling
```

Measured on a 2 s recording of NESTED-2 (2560x1440, 116 frames): two
`--moving` layers changed in all 115 pairs, static regions had a maximum
difference of 0; unmapping a static layer showed up as one event (2 pairs at
threshold 4, the whole fade with `--thresh 0`). `--selftest` covers exact odd
crops on yuv420p, a faint 12-level box, clipping, windows, the checks,
`--against` and variable frame rate.

## pages/video.html and pages/app.html

A local page (no network, fonts or scripts from elsewhere): a canvas redrawn
on every `requestAnimationFrame` (6-digit counter and a bar crossing it once
per 60 frames) next to a `<video>`. Query options: `src=URL` (required for the
video), `layout=split|video|canvas`, `loop=1`, `muted=1`, `rate=1`,
`fit=contain|cover|fill`, `log=1` (seconds between status lines, 0 = events
only), `title=0` (1: counters in the window title, visible with
`hctl.sh -j clients`), `bg=RRGGBB`, `tag=NAME` (added to every console line,
so several windows of one browser can share its log), `resume=MS` (an event
`name=resume gap_ms= raf= frame_ms=` when an animation frame comes more than MS
ms after the previous one: the page was not drawn, for example while hidden;
T3 uses it for the browser's first frame after the overview opens).

`app.html` stands in for the quiet windows of a desktop (mail, chat, `--app`
windows): a header with a clock that changes once per second, a sidebar and a
list. Options `name=`, `hue=`, `tick=MS` (0: fully static) and `tag=`; it
logs `OMASPACES-APP t_ms= ticks= vis= event=start|tick|visibilitychange`.

It logs to the console, which Chrome writes to stderr with
`--enable-logging=stderr`:

```
OMASPACES-VIDEO t_ms=5047.4 epoch_ms=... raf=298 raf_fps=60.0 raf_maxgap_ms=17.2 vis=visible focus=1 v_time=4.936
  v_frames=254 v_fps=60.0 v_maxgap_ms=17.2 v_presented=296 dropped=4 total=301 paused=0 ready=4
OMASPACES-VIDEO-EVENT t_ms=... epoch_ms=... name=visibilitychange vis=hidden
```

`raf_*` and `v_*` cover the last period; `v_frames` counts
`requestVideoFrameCallback` calls. `epoch_ms` is `performance.timeOrigin +
t_ms`, the wall clock (`CLOCK_REALTIME`) in ms, for matching the lines against
the timing log (`CLOCK_MONOTONIC`: add the offset between the two clocks). Make the video with ffmpeg in the harness
instance folder, never in the repository, and run the browser only inside the
harness, through `run-client.sh`, with a profile (and home) under the instance
folder, or the page opens in the live browser:

```sh
ffmpeg -f lavfi -i testsrc2=s=1280x720:r=60 -t 6 -c:v libvpx-vp9 -deadline realtime \
       -cpu-used 8 -b:v 2M -pix_fmt yuv420p "$H/out/test.webm"
CH=$H/out/chrome-home; mkdir -p "$CH" "$H/out/chrome-profile"
$HS/run-client.sh chrome env HOME="$CH" XDG_CONFIG_HOME="$CH/.config" XDG_DATA_HOME="$CH/.local/share" \
    XDG_CACHE_HOME="$CH/.cache" XDG_STATE_HOME="$CH/.local/state" \
    /opt/google/chrome/google-chrome --user-data-dir="$H/out/chrome-profile" --ozone-platform=wayland \
    --password-store=basic --no-first-run --no-default-browser-check --disable-sync \
    --disable-background-networking --disable-component-update --disable-extensions --mute-audio \
    --autoplay-policy=no-user-gesture-required --enable-logging=stderr --v=0 --new-window \
    "file://$PWD/native/test/pages/video.html?src=file://$H/out/test.webm"
grep -a OMASPACES-VIDEO "$H/logs/client-chrome.log" | tail -3
```

(`/opt/google/chrome/google-chrome` skips the `/usr/bin` wrapper, which reads
the user's `chrome-flags.conf`.) Firefox (not tried here) needs the same
isolation: `firefox -no-remote -profile "$H/out/firefox-profile" URL` with
HOME under the instance folder. Measured in the harness with Chrome: canvas
at 60 fps, the VP9 video at 47-60 fps (`v_fps`) with 4 of 301 frames dropped
in the first 5 s; on a 2 s recording,
the canvas regions changed in every pair, the video region in all but one, and
the toolbar and letterbox stayed static.
