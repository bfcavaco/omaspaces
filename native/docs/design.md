> **Where this file comes from.** This is the design that `status.md`, `live-trial.md` and the tests cite as
> "design §N". It was written and reviewed on 2026-12-07 in the working session's scratchpad (`design-final.md`,
> condensed from `architect-final/design-final-full.md`) and copied here unchanged on 2026-12-08, so the citations
> keep resolving. Paths under `/tmp/claude-1000/...` below point at that scratchpad, which does not survive a reboot.

# Omaspaces native: a Hyprland 0.57.2 plugin with a live zoom

Final design after review (architect, 2026-12-07), condensed for hand-off. The same design with every header citation, the disassembly addresses and the complete Appendix A (code sketches and scripts) is `/tmp/claude-1000/s/390765279229/scratchpad/native/architect-final/design-final-full.md`. The reviewed version is `/tmp/claude-1000/s/390765279229/scratchpad/native/design.md`.

Nothing in this design has been loaded into the live compositor. Every Hyprland API named here was checked in the installed headers (`/usr/include/hyprland/src`, 0.57.2, commit `11cbc6c5`), and `file:line` is relative to that directory. Compile-only evidence is in `/tmp/claude-1000/s/390765279229/scratchpad/native/architect-final/`:

- `probe.cpp` → `probe.so`: every API this revision adds, built with the final flags and never loaded.
- `symgate.sh`.
- `vis-hidden.so` and `vis-default.so`: the visibility experiment.
- `onkey.s`: the keyboard path.
- `check/`:
  - `appendix-check.cpp` compiles A.1–A.6 verbatim.
  - `guard-test.sh` runs the crash-loop guard on six fake states.
  - `gate-dry.sh` runs the staleness gates read-only against the live session, plus failing cases.

QML reference: `~/Work/OMASPACES/Service.qml` 1.7.5.

**Changes after review:**

- **Build.** No `-fvisibility=hidden`, which gave the plugin private null copies of Hyprland's singletons. The flags are `-fno-gnu-unique -Wl,-z,now -Wl,-z,nodelete`, plus a symbol gate (§5.2, F20).
- **Speed.** The zoom is anchored at the key's own timestamp. Each output evaluates it at its frame's predicted presentation time. The default open curve, easeOutQuint, starts at full speed (§6.2, F23).
- **Keyboard.** A handler on the seat's keyboard handler stack, which Hyprland calls after its binds. Every user bind keeps working, and only keys that no bind used are swallowed (§9.1, F21).
- **Pointer.**
  - An empty seat grab while the overview is open (titlebars.so).
  - Unconstrain at open, refocus at close.
  - The bar and dock never commit a tile (§9.2, F22).
- **Liveness.**
  - Hidden clients are woken in the toggle itself.
  - The pump runs once per refresh, from each workspace's own output.
  - Suspension is re-asserted after Hyprland's own updates.
  - M2 keeps idle mosaics presenting (§7.5, F26).
- **Rendering.**
  - Nested renderer calls cannot queue pre-blurs.
  - Covered tiles and a covered scrim are not drawn.
  - The Omasense cards are live in every tile, so D2 is gone (§7.2, §7.4, F24, F29).
- **Safety.** A lock listener, a drawn-or-cancel watchdog, crash-loop markers, staleness gates, a smoke test per new build, unload ordering, typed option reads and XDG paths (§5.3, §10).
- **Tests and plan.** T1–T9 have pass criteria measured at presentation (§11), the milestones have exit criteria (§12), and §15 lists what needs the user's OK.

## 0. Decision

**Architecture A: Omaspaces becomes a full Hyprland plugin.**

- The compositor draws the overview inside its normal render pass, from the real buffers of the clients of every workspace.
- The zoom's clock starts at the Alt+Up key event, so the first frame after the key is already part of the motion.
- While the overview is up, hidden workspaces get frame callbacks and lose the xdg `suspended` state, so videos keep playing in the zoom and in the mosaic.
- A close ends with the real desktop drawn at identity, so nothing is swapped.
- The QML plugin stays installed as the fallback. The Alt+Up bind calls the plugin's Lua function, and uses the QML global shortcut when the plugin is not loaded or declines the press.

| | QML 1.7.5 (today) | Native M1 (estimate; T1 and T3 measure it) |
|---|---|---|
| Alt+Up → first zoom frame on screen | 260–350 ms (measured, commit `8072784`) | The next presentation after a 2–4 ms render: ≈ 5–21 ms on an idle output (mean ≈ 12 ms). At most 2 refreshes when a flip is already pending |
| Motion in that first frame | None (two frames held at full screen) | The curve at the frame's presentation time: 7–28 % of the shrink |
| What the tiles show | Toplevel-export pictures | The windows themselves |
| Video on a hidden workspace | Frozen, or ≈ 13 fps | Clients that draw on frame callbacks (mpv, terminals): full rate from about the second refresh. Browsers and Electron: after their own resume time (T3) |
| Double press | Prepare and reveal races give ghost frames | Nothing is cached, so nothing can ghost |
| End of close | The picture is replaced by the desktop | The same surfaces at identity; no swap |

## 1. Requirements and constraints

From the user's request (pt-PT, paraphrased):

- **R1** The zoom starts on the next frame after Alt+Up.
- **R2** A real zoom on the running desktops, not snapshots.
- **R3** A video on any workspace keeps playing during the zoom and in the mosaic.
- **R4** A quick double Alt+Up never shows ghost images.
- **R5** Closing hands over to the real desktop without a jump.
- **R6** As fast as possible ("nem que tenhas de o escrever em assembly").

Derived from the setup:

- **R7** Whatever works while the QML overview is open keeps working: every Hyprland bind (workspace jumps, screenshots, menus, media keys, Alt+Tab) and Alt+Up itself.
- **R8** A plugin fault costs at most one crash, never comes back at the next login, and Alt+Up always works (QML fallback).

Platform (§2):

- Hyprland 0.57.2 on aarch64 (Asahi, M2 Max, GLES), Lua config, plugin API 0.2. Function hooks and plugin dispatchers do not work in this build.
- Three 2560×1440 outputs at 59.951 Hz, scale 1, no VRR, legacy frame scheduling.
- The Omarchy shell provides:
  - the wallpaper layer (`omarchy-background`);
  - the Omasense cards (`bfcavaco-omasense`, bottom layer);
  - the bar and dock (top);
  - notifications (overlay).
- titlebars.so (a hyprbars fork) is loaded.

Rules:

- Build and test only in the nested headless harness.
- Loading into the live session, changing binds or autostart, and touching other repositories need the user's OK (§15).
- No hooks and no binary patching.

## 2. Verified facts

Full evidence (every `file:line` and the disassembly addresses) is in `design-final-full.md` §2.

| # | Fact | Evidence | Consequence |
|---|---|---|---|
| F1 | Plugin API `"0.2"`. Hyprland exports `__hyprland_api_get_hash()` and the plugin compiles in `__hyprland_api_get_client_hash()`, but nothing compares them. Live `abiHash` `11cbc6c5…_aq_0.16_hu_0.14_hg_0.7_hc_0.1_hlg_0.6` matches the headers | `plugins/PluginAPI.hpp:21,394-395`; `version.h`; `hyprctl version -j` | `PLUGIN_INIT` compares the two hashes and refuses on a mismatch; `load.sh` checks before `dlopen` |
| F2 | `CFunctionHook::hook()` and `unhook()` are stubs that return false on this aarch64 build | Disassembly | No hooks: only bus events, pass elements and calls |
| F3 | `addDispatcherV2` is a no-op. `addLuaFunction` works | `PluginAPI.hpp:290,359` | The bind calls `hl.plugin.omaspaces.toggle()` |
| F4 | Render stages PRE … POST_WINDOW. `render.stage` carries the monitor and a `CRenderContext&` borrowed for the emission (none in PRE and POST) | `SharedDefs.hpp:19-30`; `event/EventBus.hpp:34-39` | Elements are added from a stage listener |
| F5 | The main pass emits POST_WINDOWS once per monitor frame: after the active workspace's windows, before the top and overlay layers and the cursor. No PRE_WINDOWS is emitted | Disassembly of `CMonitorScene::draw` and `renderAllClientsForWorkspace` | POST_WINDOWS is the insertion point: above the windows, below the bar, dock, notifications and cursor |
| F6 | `renderAllClientsForWorkspace(ctx, mon, ws, now, mode, translate, scale)` is protected. It draws one workspace's windows and pushes a hint, TRANSLATE then SCALE, so a point maps to (p + t)·s. It ignores the slide offset and re-emits PRE_WINDOW, POST_WINDOW and POST_WINDOWS | `render/Renderer.hpp:248,292-295`; `render/skel.cpp` (compiles) | This draws the live tile. It is reached through a pointer-to-member formed in a derived struct. The stage listener needs a re-entrancy guard |
| F7 | `addPassElement`. `IPassElement::disableSimplification`. `CRenderPass::simplify` and the element list are private. The hints element carries `optional<SRenderModifData>` | `Renderer.hpp:158`; `pass/PassElement.hpp:30-43`; `pass/Pass.hpp:24-37`; `types.hpp:67-83`; `RendererHintsPassElement.hpp:7-9` | Culling is switched off by an element, so the plugin culls (§7.2) |
| F8 | Drawing primitives: `CRectPassElement` {box, color, round, blur, xray, clipBox}, `CTexPassElement`, `CBorderPassElement`, `renderLayer`, `createTexture(cairo)`, `renderText`, `createFB`, `bindTempFB` | `RectPassElement.hpp:9-26`; `TexPassElement.hpp:36-74`; `BorderPassElement.hpp:7-15`; `Renderer.hpp:187-207,298` | Everything QML draws has a native equivalent, except desaturation (M2: a framebuffer and a shader) |
| F9 | Liveness calls: `sendFrameEventsToWorkspace`, `CWindow::setSuspended`, `updateSuspendedStates`, `CWLSurfaceResource::frame`, `breadthfirst`, `m_events.commit`. Hyprland sends frame events only to visible workspaces: a hidden 60 fps mpv advanced at ≈ 13 fps in the harness | `Renderer.hpp:223`; `Window.hpp:222`; `GlobalWindowController.hpp:9,13`; `protocols/core/Compositor.hpp:84,97,122`; harness pitfall 13 | R3 needs a wake and a per-frame pump |
| F10 | `CRenderContext` has `m_renderingSnapshot`, `m_renderingCapture` and `sceneResources()` | `render/Context.hpp:45,80-81` | Never draw into window snapshots |
| F11 | Bus input events are cancellable. In `onKeyboardKey` the bus emit comes first, and a cancelled event returns before everything else. `SKeyEvent` is {timeMs, keycode, updateMods, state}. The keyboard has `m_xkbState`, `m_repeatRate` and `m_repeatDelay` | `EventBus.hpp:129-135`; `devices/IKeyboard.hpp:25-30,87,111-112` | The bus listener only stamps key times. Keys are taken as in F21 |
| F12 | Actions: `changeWorkspace`, `changeWorkspaceID`, `moveToMonitor`, `focusMonitor`, `moveToWorkspace`. Workspace: `changeID`, `numberedID`, `m_monitor`, `visible()`. Slide animvars: `m_renderOffset`, `m_alpha` | `ConfigActions.hpp:48-89`; `HLWorkspace.hpp:32-38,60`; `WorkspacePresentable.hpp:17-18` | Switch without Hyprland's slide; renumbering for M3 |
| F13 | Monitor: `m_size` (:71) and `m_layerSurfaceLayers[4]` (:197). It lists direct-scanout block reasons but has no API to add one. Live `render:direct_scanout` = 0 | `output/Monitor.hpp` | Layers 0 and 1 can be drawn into tiles. The plugin declines while direct scanout is on |
| F14 | IPC: Socket2 `postEvent`, `registerHyprCtlCommand`, `addEvent`, `addConfigValueV2`, `addNotification` | `ipc/s2/S2.hpp:8-26`; `PluginAPI.hpp:232,334,350,373` | Compatibility events |
| F15 | `CEventLoopTimer`, `doLater`, `doOnReadable` | `EventLoopTimer.hpp:12-16`; `EventLoopManager.hpp:55-75` | Key repeat, the watchdog and deferred side effects |
| F16 | `isSessionLocked()`; the focus state; the cursor shape override; `warpTo` | `SessionLockManager.hpp:61`; `FocusState.hpp:54,64`; `CursorShapeOverrideController.hpp:33-34`; `PointerManager.hpp:52` | |
| F17 | `CBezierCurve::setup` and `getYForPoint` | hyprutils `animation/BezierCurve.hpp:16,22` | Curves without Hyprland's animation manager |
| F18 | Live session (read-only queries). Outputs HDMI-A-1, DP-2, DP-3 at x = 0, 2560, 5120. Layers: `omarchy-background` (0), `bfcavaco-omasense` (1), bar and dock (2), notifications (3). `workspaces` animation: slide, 300 ms, easeOutQuint. Rounding 6, border 2, blur 12 × 4 passes, xray off. Background `#1a1b26`, green `#9ece6a`. Shell base-size 13 | `hyprctl -j` monitors, layers, animations, getoption; the theme's `colors.toml`; `shell.toml` | The numbers in §8 |
| F19 | QML timing: a prepare phase (≥ 2 hidden frames; captures up to 150 ms; Omasense up to 400 ms), then 2 frames held, then a 300 ms shrink. The close takes 220 ms and waits for the switch. workspace-osd and focus-radar go quiet on the Socket2 events `openlayer` and `closelayer` with `bfcavaco-omaspaces` | `Service.qml:95-130,619-700,786-866`; the siblings' `Service.qml` | R1 is lost in the prepare phase. The native plugin posts the same events |
| F20 | Hyprland's singletons (`g_pHyprRenderer`, `g_pSeatManager`, `g_pInputManager`, `g_pSessionLockManager`, `g_pEventLoopManager`, `g_pCompositor`, `Log::logger`, …) are header `inline` variables, exported as GNU-unique data together with their init guards. With `-fvisibility=hidden` a plugin defines LOCAL, zero-initialised copies; with default visibility they bind to Hyprland's | `nm -D /usr/bin/Hyprland`; `vis-hidden.so` vs `vis-default.so`; `symgate.sh` passes `probe.so` (76 globals bound) and fails `vis-hidden.so` | No visibility flags; own code in an anonymous namespace; `symgate.sh`; a `dladdr` check in `PLUGIN_INIT` |
| F21 | Key order in `onKeyboardKey`: bus emit → input capture → hotkeys → keybinds → `CKeyboardEventHandlerStack::dispatch(event, kb, allowNewPress)` → the client, only if nothing took the key. A new press reaches the top handler only if no bind used it, and the handler then owns it until the release. A release nobody owns goes to the client. Nothing in Hyprland pushes a handler | `managers/SeatManager.hpp:17-43,87`; `onkey.s`; disassembly of `dispatch` | Our handler gets exactly the presses no bind used. Every bind keeps working, and releases stay balanced |
| F22 | `CSeatGrab` {`m_keyboard`, `m_pointer`, surfaces, `accepts()`}. `setGrab(nullptr)` removes the grab and refocuses. titlebars.so checks `CSeatGrab::accepts` but ignores `cancelled` on mouse buttons | `SeatManager.hpp:45-71,160-161`; `InputManager.hpp:134,145`; `nm -DC titlebars.so` | An empty pointer grab while open |
| F23 | `m_events.presented` carries timestamps; `m_refreshRate`; `getRenderTimes(mon)`. Live `render:new_render_scheduling` = false (legacy scheduling). FIFO and commit-timing barriers release only when an output presents | `Monitor.hpp:93,194`; `Renderer.hpp:110`; `protocols/Fifo.hpp:28,56`; `CommitTiming.hpp:58` | Prediction of presentation time (§6.2); M2 keep-alive (§7.6) |
| F24 | `m_blurFBDirty` and `m_blurFBShouldRender` are public. The scene resources have `blurDirty`, `setBlurDirty`, `blurQueued` and `setBlurQueued`. The monitor adapter shares the monitor's flags | `Monitor.hpp:374-375`; `render/SceneResources.hpp:18,36-39`; `Renderer.hpp:219-220` | Nested calls run with both dirty flags cleared and restored (§7.6) |
| F25 | `isSessionLocked()`; `m_events.lock` and `.unlock` | `SessionLockManager.hpp:61,77-78` | Cancel on lock, synchronously |
| F26 | `setSuspended` sets the xdg `suspended` state through a deferred state update. Hyprland re-runs `updateSuspendedStates` inside workspace changes and window or monitor moves. The bus events `workspace.active`, `.specialActive`, `.moveToMonitor` and `window.moveToWorkspace` fire in those calls. Surfaces have `m_events.newSubsurface` | `Window.hpp:222,240`; `protocols/XDGShell.hpp:122,170,220`; `EventBus.hpp:112,194-196`; `Compositor.hpp:100,120` | Re-assert in those listeners (§7.5, O23) |
| F27 | `getConfigValue` returns {dataptr, type, setByUser}. `CConfigValue::operator*` asserts (SIGABRT) on a type mismatch. `CIntValue::value()`. `IValue` keeps raw name pointers | `config/ConfigManager.hpp:20-25,53`; `ConfigValue.hpp:74-94`; `values/types/IntValue.hpp:22,29`; `IValue.hpp:13-14` | Typed handles and checked reads only (§5.6). `-z nodelete` keeps the name strings mapped |
| F28 | `doLater`, `removeDoLater`, `doLaterLock`, `doOnReadable`, `removeReadableWaiter`; `m_isShuttingDown`; bus `exit`. At logout, `CCompositor::cleanup` unloads plugins early | `EventLoopManager.hpp:64-68,75-76`; `Compositor.hpp:72`; `EventBus.hpp:92` | Deferred work is tracked. No side effects during shutdown (§10.10) |
| F29 | Omasense draws the same cards on every workspace of a monitor (layer 1, rule `blur`, `ignore_alpha 0.05`). Only bfcavaco.background slides on a switch. Live binds (318): a non-consuming plain Escape (Superwhisper); a transparent Alt release (Alt+Tab); locked Alt+Home/End. Plain arrows, Return, Tab, Home, End, Space and Alt+Left/Right are unbound. Hyprland's PID is in `hyprland.lock`, and its mapped libraries match `version.h` and pkg-config | `looknfeel.lua:109-115`; `Background.qml:74,838-905`; `bindings.lua:166-177`; `hyprctl -j binds`; `/proc/<pid>/maps` | Live Omasense in every tile (§7.4); the key table (§9.1); the staleness gates (§5.3) |

## 3. Architectures compared

The candidates:

- **A. Full plugin.** Model, layout, animation, drawing, liveness and input all live in Hyprland (§4–§9).
- **B. Hybrid.** The plugin draws the live tiles and pumps the hidden clients. A Quickshell overlay keeps the chrome and the keyboard, and drives the plugin over IPC.
- **C. Optimised QML.** Keep the overlays mapped but invisible, drop the prepare wait, and capture windows continuously with toplevel export.

Estimates follow. Only the QML figure was measured; M0 and M1 measure A.

| | A | B | C |
|---|---|---|---|
| Key → first frame | The next presentation after the render, showing the motion due then | Tiles as A; the chrome 1–8 refreshes later | 2–4 refreshes when pre-mapped. The first frames show old captures (ghosts) or wait 1–3 refreshes more |
| Hidden-workspace liveness | Full rate for frame-callback clients; browsers after their resume time (T3) | As A | Frozen, or ≈ 13 fps |
| Frame cost, 3 outputs | +1–3 ms CPU and +0.5–1.5 ms GPU per monitor-frame; no copies | A, plus a QML scene per monitor | ≈ 2–4× A: one capture per window per frame |
| Close | Exact | The chrome may trail by a frame | Picture → desktop swap |
| Effort | M1 ≈ 2,500–3,000 lines of C++; 16–25 days to parity | 12–16 days, for a worse result | 3–5 days, but cannot meet R2 or R3 |
| Crash risk | The compositor and the session | The same, plus the shell | The shell only |

**Choice: A.** It is the only option that meets R1–R5 together.

- C cannot meet R3: only the compositor can send frame callbacks to hidden clients and lift their `suspended` state. It cannot meet R2 either, because its tiles are pictures.
- B fails on layer order. QML layers are drawn either below all windows or above everything the plugin draws, so each tile's wallpaper and frame would have to be in the plugin anyway. Whatever stays in QML runs on another clock. Once everything that moves is in the plugin, B is A plus an IPC dependency.

§5 and §10 handle A's crash and maintenance costs.

**Why not assembly.**

- The display sets the latency floor: a frame can appear only at a vblank, ≤ 16.7 ms away.
- A removes everything between the key and that frame (process hops, surfaces, captures, waits), and the frame that does appear carries the motion due at that moment.
- What remains per frame is ≈ 20–60 µs of plugin bookkeeping, plus Hyprland's own element building, which the plugin calls rather than reimplements.

Hand-written aarch64 would save microseconds out of a 16,680 µs frame. It would also have to call C++ members with smart pointers and `std::any` hints by hand, and would break on every header change.

C++ at -O2, with no allocation and no exceptions on hot paths, is the fast option. The speed comes from the architecture.

## 4. Plugin overview

```
key (evdev) ─► CInputManager::onKeyboardKey                                        (F21)
                 ├─ bus input.keyboard.key ──► Omaspaces: stamp the key's time (never cancels)
                 ├─ hotkeys, keybinds ──► Lua bind ALT+UP ──► hl.plugin.omaspaces.toggle() → handled?
                 │        toggle: state, anchor = key time, take input, wake hidden boards, damage all
                 ├─ keyboard handler stack ──► Omaspaces handler (OPENING/OPEN only): presses no bind used
                 └─ client: only what nobody took
next vblank, each monitor independently:
  RENDER_BEGIN        t = predicted presentation time of this frame; due transitions at t
  … wallpaper, bottom layer, windows of the active workspace (normal Hyprland) …
  RENDER_POST_WINDOWS add: scrim (unless covered), no-cull, tiles not covered by the big tile:
                      wallpaper (texture or live layer 0), live layer 1 (Omasense), live windows,
                      all nested calls without re-entry or pre-blur, identity restored; frame
  … top layers (bar, dock), overlay (notifications), cursor (normal Hyprland) …
  RENDER_POST         pump this output's hidden board workspaces (once per refresh); damage
monitor presented     store the timestamp (prediction, test log)
```

Principles:

1. **Nothing slow happens on the toggle path.** It sets state, takes input, wakes clients and damages. There is no IPC, process, surface, capture, file I/O, texture upload or decoding. Wallpapers and the shadow texture are prepared at load time and when their sources change.
2. **Animation is a pure function of time.** Timelines are anchored at the key and evaluated at each frame's predicted presentation time. There is no frame stepping. A reversal starts a new segment from the current value.
3. **The model is rebuilt from Hyprland's state every frame** (≈ 30 workspaces, a few microseconds), so no cached board can go stale.
4. **Only live pixels plus static images.** Textures exist only for wallpapers and the shadow. There are no captured pixels, and nested calls cannot write into the blur cache.
5. **Input is held only in OPENING and OPEN**, and only what no bind used.
6. **Every entry point is `noexcept`** (§10).

## 5. Source tree, build and load

### 5.1 Tree (`~/Work/OMASPACES/native/`, with the user's OK, §15.1)

**Scripts:**

- `build.sh`: compile only, symbol gate, prints the .so path.
- `symgate.sh`: the symbol gate (F20).
- `load.sh`: at login. Kill switch, crash-loop guard, staleness gates, build, smoke test, load, verify.
- `unload.sh`: rollback.
- `Makefile`.

**`src/`:**

- `main.cpp`: entry points, the hash and `dladdr` checks, registration, unload order.
- `guard.hpp`: `guarded()`, logging, file-write rules.
- `access.hpp`: SRendererAccess, CNestedScope, CTileHint, CIdentityAfter, CNoSimplifyElement.
- `anim.hpp`: SAnim, curves, presentation prediction, key time.
- `state`: the state machine and the watchdog.
- `model`: boards, layout, culling.
- `render`: stage listener, draw list, shader warm-up.
- `live`: wake, pump, re-assert, hand-back.
- `input`: seat key handler, key stamps, key repeat, pointer grab.
- `actions`: commit and switch; reorder and remove in M3.
- `assets`: wallpapers (decoded on a `std::jthread`), the shadow, theme values.
- `options`: typed handles and checked reads.
- `compat`: Socket2, the bus event, Lua, hyprctl, QML overlay detection.

**`test/`:**

- `harness/`, moved from the scratchpad.
- `smoke.sh` (§11.4).
- `tools/`: `vkbd.c`, `lockclient.c`, `conflog.c`, `presented.py`, `framediff.py`.
- `pages/video.html`.
- `t1_latency.sh` … `t9_load.sh`.

**`README.md`**, including TTY recovery: `touch ~/.local/state/omaspaces/native-disabled`.

### 5.2 `build.sh` (compile only)

**Flags:** `-shared -fPIC -std=c++26 -O2 -DWLR_USE_UNSTABLE -fno-gnu-unique -Wl,-z,now -Wl,-z,nodelete`, plus the pkg-config cflags of pixman-1, libdrm, hyprland, pangocairo, libinput, libudev, wayland-server, xkbcommon, aquamarine, hyprutils, hyprlang and hyprgraphics (as `~/src/hypr-focus-wobble/load.sh` builds). Why each choice:

- **No visibility flags.** With default visibility, the plugin's references to Hyprland's singletons bind to Hyprland's own (F20). With `-fvisibility=hidden` they would be private zero copies, and the first `g_pHyprRenderer->damageMonitor` would dereference null. Our own symbols get internal linkage from an anonymous namespace instead.
- **`-fno-gnu-unique`.** Our inline variables are WEAK, so they are never shared with another plugin.
- **`-z now`.** A missing symbol fails the load instead of crashing later (Hyprland uses RTLD_LAZY).
- **`-z nodelete`.** Unloading never unmaps the code, so a pointer Hyprland still holds into the plugin stays valid: a queued idle callback, an option's name string, a listener mid-emission. Each build has its own file name, and old builds stay mapped and inert (a few hundred KB per development reload).

**Symbol gate.** After linking, `symgate.sh` fails the build if:

- the .so holds a private copy of any data object Hyprland exports; or
- it does not export `pluginAPIVersion`, `pluginInit` and `pluginExit`.

**Output:** `~/.local/lib/hyprland/omaspaces-native-<id>.so`.

- `<id>` is the first 12 hex digits of a sha256 over:
  - the sources and the flags;
  - `pacman -Q hyprland hyprutils aquamarine hyprlang hyprgraphics hyprcursor`;
  - `version.h`;
  - the GNU build-id of `/usr/bin/Hyprland`.

  So a same-version rebuild of Hyprland also gets a new id and a new smoke test.
- `<id>` is in the plugin's description, so `hyprctl plugin list` shows which build is loaded.
- The build goes to a temporary file, then `install -m 755`. The last two builds are kept.

### 5.3 `load.sh` (at login, from `autostart.lua`, in the background)

State lives in `$XDG_STATE_HOME/omaspaces`. The script runs with `set -Eeuo pipefail`. A `trap ERR` sends a notification with the log path (`load.log`, rotated at 1 MB). Every refusal also notifies, and Alt+Up keeps working through QML.

1. **Kill switch.** Exit if `native-disabled` exists.
2. **Crash-loop guard.**
   - `session` holds `<loading|loaded> <id> <instance> <boot-id> <time>` and is written around the load.
   - The plugin appends `<id> <instance>` to `clean-exit` on the bus `exit` event and in `PLUGIN_EXIT`.
   - If `session` names a previous instance and `clean-exit` has no matching line, that session ended uncleanly with our build in it. Then:
     - if a crash report newer than `session` has a `Backtrace:` that does not name `omaspaces-native-`, someone else crashed (for example the titlebars crash in report 1364), and nothing happens;
     - otherwise (our frame is in the backtrace, or there is no report: a hang or a power-off), the id goes into `strikes`, with a notification.
   - A struck id is never loaded again. A new id gets a new chance.
3. **Staleness gates.** The PID comes from `hyprland.lock`.
   - `/proc/$pid/exe` is `/usr/bin/Hyprland`, not `(deleted)`, and no `libaquamarine` or `libhypr*` mapping is `(deleted)`.
   - The exe's GNU build-id equals that of `/usr/bin/Hyprland`.
   - `hyprctl version -j .abiHash` equals the hash built from `version.h`.
   - The pkg-config versions and the mapped library versions equal `version.h` (0.16.0, 0.14.4, 0.7.0, 0.6.8, 0.1.14).

   On any mismatch, notify "entra de novo na sessão depois da atualização" and exit.
4. **Build**, only when `<id>` changed (≈ 20–60 s). A struck id stops here.
5. **Smoke test**, for an id not yet in `smoke-ok` (§11.4, ≈ 1–2 min). Failure strikes the id; success records it in `smoke-ok`.
6. **One instance.** If `omaspaces-native` is already listed:
   - with this id, stop;
   - with another id, unload it by the path `loaded-path` records for this instance, or stop with a notification if there is no such path.
7. **Load and verify.**
   - Write `session` = `loading …`, then run `hyprctl plugin load "$so"`.
   - Only if `hyprctl -j plugin list` shows this `<id>`, write `session` = `loaded …` and `loaded-path`.
   - If it is not listed (`PLUGIN_INIT` refused it, or the load failed), strike the id at once and remove `session`, so the next login does not read it as a crash.

Optional (M4): a user systemd path unit on `version.h` runs the build and the smoke test right after an upgrade.

### 5.4 Kill switch, recovery and rollback

- `unload.sh` unloads the build in `loaded-path`, and the bind falls back to QML at once.
- `touch ~/.local/state/omaspaces/native-disabled`, also from a TTY, stops loading at the next login.
- One instance only: `PLUGIN_INIT` registers the bus event `omaspaces.toggled`, and refuses to start if that fails.
- `PLUGIN_INIT` also refuses (it throws, and Hyprland unloads it) if:
  - the API hash differs; or
  - `dladdr(&g_pHyprRenderer)` and `dladdr(&g_pSeatManager)` do not resolve inside `/usr/bin/Hyprland`.

### 5.5 Lua binds with QML fallback (`~/.config/hypr/bindings.lua`, §15.4–15.5)

```lua
-- ALT + UP: workspace overview. Omaspaces native (Hyprland plugin) when it is loaded and
-- takes the press; the QML overview (plugin bfcavaco.omaspaces) otherwise.
o.bind("ALT + UP", "Workspace overview", function()
  local native = hl.plugin and hl.plugin.omaspaces
  local ok, handled = false, false
  if native and native.toggle then ok, handled = pcall(native.toggle) end
  if not (ok and handled) then
    hl.dispatch(hl.dsp.global("bfcavaco-omaspaces:toggle"))
  end
end, { dont_inhibit = true })

-- ALT + SHIFT + UP: the QML overview, for reorder, remove and drag (until native M3).
o.bind("ALT + SHIFT + UP", "Workspace overview (QML)", function()
  hl.dispatch(hl.dsp.global("bfcavaco-omaspaces:toggle"))
end, { dont_inhibit = true })
```

- **No caching.** The function is looked up at every press. Unloading sets `hl.plugin.omaspaces.toggle` to nil, so loading or unloading needs no config reload (O7). Alt+Shift+Up is unbound today.
- **`toggle()` returns `handled`.** It declines, and QML takes the press:
  - while the session is locked;
  - after the watchdog has marked the plugin broken;
  - while `render:direct_scanout` ≠ 0;
  - while the QML overlay is mapped, so Alt+Up closes a QML overview opened with Alt+Shift+Up.
- **Errors.** `pcall` contains Lua errors; the C++ side never raises one.
- **Autostart.** `o.exec_on_start("/home/bfcavaco/Work/OMASPACES/native/load.sh")`.

### 5.6 Options

- **Plugin options** are registered with `addConfigValueV2` as `plugin:omaspaces:<name>`, through typed handles (`CIntValue`, `CFloatValue`, `CStringValue`) that the plugin reads directly.
- **Hyprland's options** (`animations:enabled`, `decoration:rounding`, `render:direct_scanout`, the `workspaces` animation) are read with `getConfigValue` and a `typeid` check, falling back to the default on a mismatch.
- **Never `CConfigValue`**: its `operator*` aborts on a type mismatch (F27).
- Options are re-read on `config.reloaded`. Setting them before the load is O18.

| option | default | meaning |
|---|---|---|
| open_ms, close_ms | 300, 220 | Shrink and grow durations (0 when `animations:enabled` is false) |
| open_bezier, close_bezier | `0.23,1,0.32,1` for both | `0.3,0,0.15,1` gives the QML 1.7.5 open |
| scrim_alpha | 0.72 | Alpha of the background colour over the desktop |
| backdrop_blur | 1 | 0 off; 1 live blur (the QML look); 2 xray (reuses the cached pre-blur). T8 sets the default |
| live_hidden | 1 | Wake and pump the hidden tile workspaces (R3) |
| small_tile_hz | 0 | 30 = small tiles get frame callbacks at 30 Hz during OPENING (only if T8 shows contention) |
| prewarm_on_alt | 0 | Wake the hidden boards on a lone Alt press; revert after 400 ms without Up (M2 experiment) |
| keep_video_awake | 0 | Keep video windows unsuspended while closed (M2 experiment; changes desktop behaviour) |
| render_margin_ms | -1 | Margin for the presentation prediction; -1 = from `getRenderTimes` |
| damage | full | `full` (M1) or `commit` (M2) |
| debug_timing | 0 | Timestamp log for the tests (§11) |

## 6. State machine

### 6.1 State

```cpp
enum class EState { CLOSED, OPENING, OPEN, CLOSING, CANCELLED };
struct SOverview {
  EState   state = EState::CLOSED;
  uint64_t serial = 0;                               // ++ per transition (logs, tests)
  SAnim    zoom;                                     // e: 0 = in its tile, 1 = full screen; one timeline for all monitors
  SAnim    others;                                   // opacity of the tiles that are not big
  std::map<MONITORID, WsNum> big;                    // origin (opening) or target (closing) per monitor;
                                                     // WsNum = Workspace::WorkspaceIDContainer (HLWorkspace.hpp:32)
  SSelection sel;                                    // {monitor id, workspace id, last index, shown}
  std::optional<Time::steady_tp> coverUntil;         // M1 handover (§9.4)
  std::optional<SKeyStamp> lastKey;                  // {key time, when seen}: the anchor of §6.2
  bool     inputHeld = false;                        // key handler pushed, pointer grab set
  bool     broken = false;                           // the watchdog fired: toggle() declines (QML)
  bool     drawnSinceOpen = false;                   // watchdog
  int      framesSinceOpen = 0;                      // main-pass frames since the toggle (watchdog)
  bool     closedPending = false;                    // CLOSED side effects queued, not yet run (§6.3)
  // per tile: SAnim zoom (1 ↔ 1.09, keyed by monitor and workspace, Round A4), shadow, frame;
  // per monitor: SAnim grey and
  // SMonFrame {lastPresented, t, drawn, main, postsWithoutDraw, lastPump}
};
```

`SAnim` holds {from, to, start, durMs, curve}. `value(t)` is a pure function of t. `retarget(to, t, dur, curve)` starts a new segment from `value(t)`.

### 6.2 Time and curves

- **Anchor.** The bus key listener stamps every key press with `SKeyEvent::timeMs` (CLOCK_MONOTONIC milliseconds), converted to `Time::steady_tp` and clamped to [now − 50 ms, now]. A toggle made by that key (the bind runs inside the same `onKeyboardKey` call; O7 checks it) starts its timeline at the key's time. A toggle from hyprctl starts at now.
- **Evaluation.** Each monitor evaluates every timeline at its frame's predicted presentation time t:
  - t = the last `presented` timestamp + n periods, the first vblank after now + margin;
  - the margin comes from `getRenderTimes`, clamped to 2–12 ms;
  - transitions use the same t.

  The first presented frame shows the motion due when it appears (≈ 250 px on average on an idle output). Steps between frames follow the vblanks, not the jitter in when each render starts.
- **Open** (CLOSED → OPENING only). e goes 1 → 0 in 300 ms with easeOutQuint (0.23, 1, 0.32, 1), which is Hyprland's own `workspaces` curve and QML's `Style.easeOut`. It starts at full speed: 0.118 of the shrink at 8.3 ms, 0.232 at 16.7 ms, 0.602 at 50 ms. The QML curve (0.3, 0, 0.15, 1) starts at zero speed (0.013 at 16.7 ms) and stays available as `open_bezier`.
- **Close and every reversal.** easeOutQuint. A full grow takes 220 ms. A reversal's duration is proportional to the distance left: T = 220·(1 − e0) towards the desktop and 300·e0 towards the mosaic, never less than one refresh.
- **Other durations.**
  - The other tiles fade 1 → 0 in 120 ms (OutCubic) when closing, and back in 180 ms.
  - Selection: 1 → 1.09 in 130 ms (OutBack 1.4). Each tile has its own zoom timeline, as QML's `Behavior on scale` per delegate (Round A4): whenever a tile's target changes (selected or not, active or not, big or not) it is retargeted from the value it has, so fast navigation and key repeat never snap a tile, and a tile selected again continues from where it is. The timelines are cleared at each open: the selection then is the active tile, drawn at 1.
  - Grey: 220 ms. Shadow and frame: 160 ms.
- `animations:enabled = false` sets every duration to 0.

### 6.3 Transitions

| from | event | to | actions |
|---|---|---|---|
| CLOSED | toggle | OPENING, or declined | **Declined** (returns false, QML takes the press) when locked, broken, `direct_scanout` ≠ 0, or the QML overlay is mapped. **Otherwise:** anchor = key time; big[m] = active(m) for every m; sel = the focused monitor's active workspace; zoom 1 → 0; others = 1; warp any running workspace slide; **take input** (push the key handler, set the empty pointer grab, `unconstrainMouse()`); **wake** the hidden board workspaces; arm the watchdog; cursor override `default`; Socket2 `openlayer>>bfcavaco-omaspaces`; damage all |
| OPENING | t ≥ end of zoom | OPEN | None |
| OPENING, OPEN | toggle, Escape, close | CLOSING | targets = active(m); zoom e0 → 1; others → 0; release input (deferred, §9.1). The pump stops, so the tiles fading out freeze for ≤ 120 ms and are suspended once |
| OPENING, OPEN | commit (Enter, Space, click) on workspace W of monitor M | CLOSING | As above, with target[M] = W and the switch done now (§9.3). If a switch happened, coverUntil = now + wsAnim + 30 ms |
| CLOSING | toggle | OPENING | big = targets (they shrink back from where they are); zoom e0 → 0; others → 1; coverUntil cleared; take input again (a pending release is cancelled); wake again |
| CLOSING | zoom at 1 at t, and now ≥ coverUntil | CLOSED | Nothing is drawn from this frame on. Then, in a tracked `doLater` (never inside RENDER_BEGIN): `updateSuspendedStates()`, unset the cursor override, Socket2 `closelayer>>bfcavaco-omaspaces`, `simulateMouseMovement()`, damage all. A toggle that comes before that callback runs drops it; the new open then keeps the cursor override and does not post `openlayer` again, so Socket2 stays balanced |
| any except CLOSED | session lock, QML overlay opened, no monitors left, watchdog, unload, exception in our code | CANCELLED → CLOSED | At once and without animation: release input, stop the pump, run the CLOSED cleanup (`cancelNow`, A.3). The lock listener does all of it synchronously. Calls from inside a render stage or the key dispatch defer the input release and the cleanup to a tracked `doLater` |
| OPEN | workspace, window or monitor changes | OPEN | The next frame's model reflects them. Suspension is re-asserted (§7.5). The selection is found again by workspace id, otherwise by its last index, clamped |

Each monitor decides what it draws from its own t, so the monitors never disagree about the timeline. A transition happens at the first RENDER_BEGIN whose t passes it.

### 6.4 Double press (60 Hz; easeOutQuint; open 300 ms, close 220 ms; time-anchored)

| second press after | e at the second press | reverse duration | frames with overview content after it |
|---|---|---|---|
| 0 ms (before the first frame) | 1 | none | 0: the next frame is the plain desktop |
| 8 ms | 0.886 | 25 ms | 2 |
| 17 ms | 0.764 | 52 ms | 4 |
| 50 ms | 0.398 | 132 ms | 8 |
| 100 ms | 0.123 | 193 ms | 12 |
| 150 ms | 0.034 | 213 ms | 13 |
| 300 ms (OPEN) | 0 | 220 ms | 14 |

A third press reverses again from the current e. Every frame is computed from the state and its own t only.

### 6.5 Why there are no ghosts

A ghost is something on screen that no longer exists: the mosaic, or a tile from an earlier opening. The plugin can put only three kinds of pixels on screen:

1. client and layer buffers, which Hyprland's element builders take from the surfaces in this frame;
2. wallpaper and shadow textures, which never show windows;
3. rectangles and borders.

There is no capture, no snapshot, no cache of the last opening, and no asynchronous preparation that could finish after a later press. The QML failure modes (prepare and reveal timers, capture callbacks, kept tiles) have no counterpart. State changes only on the main thread, and the frame reads it synchronously. In CLOSED the plugin adds no element at all.

Two places could still hold older pixels, and neither leaks overview content:

- **The blur cache.** Nested calls cannot queue pre-blurs (§7.6). T5 checks translucent windows without masking them.
- **A hidden client's last buffer.** This is the client's real current state. It shows until the client's first new commit: about 2 refreshes for frame-callback clients, longer for browsers (T3).

## 7. Per-frame pipeline (per monitor)

### 7.1 Hooks and listeners

| hook | work |
|---|---|
| Stage RENDER_BEGIN | t = predicted presentation time (§6.2); run due transitions at t; `drawn = false`; count main-pass frames (not snapshot renders) |
| Stage RENDER_POST_WINDOWS | If not CLOSED and drawing is allowed (§7.6): build the draw list (§7.2); `drawn = true` |
| Stage RENDER_LAST_MOMENT | Fallback when POST_WINDOWS did not come on this path: draw here and log once |
| Stage RENDER_POST | Pump this monitor's hidden board workspaces (§7.5); `damageMonitor` while not CLOSED; watchdog count (§10.9) |
| Stages re-emitted by our nested calls | Ignored (`CNestedScope`) |
| Monitor `m_events.presented` | Store the timestamp |
| Bus `input.keyboard.key` | Stamp key presses; lone-Alt prewarm (option); never cancels |
| Seat keyboard handler | The overview's keys (§9.1), only while input is held |
| Bus `input.mouse.move/button/axis` | §9.2, only while input is held |
| `g_pSessionLockManager->m_events.lock` | CANCELLED, synchronously |
| Bus `workspace.active`, `.specialActive`, `.moveToMonitor`, `window.moveToWorkspace` | Re-assert unsuspended board windows (§7.5) |
| Bus `layer.opened` | The QML overlay mapped: CANCELLED |
| Bus `monitor.added`, `.preRemoved`, `.removed` | Per-monitor listeners and frame data |
| Bus `config.reloaded` | Re-read options; shader warm-up again |
| Bus `exit` | Append to `clean-exit` |

Every handler runs inside `guarded()` (§10.2).

### 7.2 Draw list

Tiles are drawn in this order: plain tiles by index, then the selected tile, then the big tile (origin or target).

The plugin does its own culling, because the no-cull element turns off Hyprland's culling for the whole pass:

- a tile whose box, shadow included, lies inside the big tile's opaque box (its box inset by its radius) is not drawn;
- the scrim is not drawn while the big tile covers the monitor.

At e ≈ 1 a frame is just the big tile. Covered tiles are still woken and pumped (§7.5), so they are live when they appear.

| # | element | data |
|---|---|---|
| 1 | Scrim, unless covered | `CRectPassElement` {(0, 0, W, H), background·0.72, blur = (backdrop_blur ≥ 1), xray = (backdrop_blur = 2)} |
| 2 | No culling | `CNoSimplifyElement` (`disableSimplification` → true). Hinted elements report unscaled boxes, so Hyprland's culler would drop visible things |
| 3 | Shadow | `CTexPassElement` {shadow texture, tile grown by the blur pad and moved 9 px down, a = 0.45·shadow}. Not drawn for the big tile |
| 4 | Backdrop | `CRectPassElement` {tile, background, round = r} |
| 5 | Wallpaper | The monitor's active tile: live layer 0 under the tile hint. Every other tile: `CTexPassElement` {wallpaper (small or full), a = 0.9 small, 1 − 0.1·(1 − e) big (0.9 at the tile's size, 1 full screen, as the live path), round = r, clipBox = tile} |
| 6 | Omasense | Live layer 1 under the tile hint, in every tile (F29) |
| 7 | Windows | `renderAllClientsForWorkspace(ctx, mon, ws, t, WORKSPACE_WINDOWS, T, S)`. Skipped for a workspace that does not exist yet |
| 8 | Identity | Appended by RAII after 5–6 and after 7, also when one of them throws |
| 9 | Grey (M1) | `CRectPassElement` {tile, background·0.45·grey, round = r}. Exact grey comes in M2 |
| 10 | Active frame | `CBorderPassElement` {tile, theme green, a = frame, round = r, borderSize = 3, outerRound = r + 3}. Only on the monitor's active workspace, and not while it is big |

Every call in 5–7 runs inside a `CNestedScope` (A.1): our listener ignores the stages it re-emits, and it cannot queue a pre-blur. When the big tile is exactly at 1 and no cover is pending, the list is empty, and the state goes to CLOSED at that frame's BEGIN.

### 7.3 Geometry

- **Sizes.** (W, H) = `m_size`, which equals `m_transformedSize` here (scale 1, no transform). Fractional scale and transforms are M4.
- **Tiles.** A tile box is b = (x, y, w, h), with a uniform scale S = b.w / W.
- **Layers.** TRANSLATE (b.x, b.y)/S, then SCALE S.
- **Windows.** (p + T)·S, with T = (b.x, b.y)/S − D and D = ws.m_monitor.m_position − mon.m_position, computed per tile. D = 0 under the board rule of §8.1, but computing it keeps a workspace that moves between monitors in the right place.
- **Big tile.** b(e) = lerp(mosaic box, full screen, e) and r(e) = R·(1 − e). At e = 1, S = 1 and T = 0, which is the identity.
- **Selection.** The selection zoom z scales b about its centre. A commit's target leaves its zoom as it grows: z(e) = 1 + (z − 1)·(1 − e), exact at e = 1.
- **Draw order.** QML's z (`Service.qml:1557`): the tiles in index order, then the zoomed selection, then the big tile. The big tile exists only while OPENING and CLOSING (`Service.qml:1512`, `:1519`): at OPEN the origin is a plain tile (its picture at 0.9, zoomable once it is no longer active), and only its shadow and frame still fade in (Round A2).
- **Wallpapers.** Pre-cropped to W:H (centred) in two sizes: W×H and W/4×H/4. No UV mapping is needed.

### 7.4 Wallpaper and layer source per tile

| tile | wallpaper | Omasense cards |
|---|---|---|
| The monitor's active workspace while OPENING or OPEN, and while CLOSING if that monitor does not switch | Live layer 0 | Live layer 1 |
| Every other tile | Texture: the `workspace-backgrounds.json` entry, otherwise the current background | Live layer 1 |
| The target on a monitor that switches (M1) | Texture; the cover hides the real layers until bfcavaco.background's slide ends (§9.4) | Live layer 1 |

The cards are the same on every workspace of a monitor (F29), so the live layer is exact in every tile, and the old D2 (a card pop at the end of a switch) is gone. The cards' frosted glass under a tile hint is O3b; since M2 small tiles and the zooming big tile frost them from the tile's own wallpaper (D11, §7.8). With the live layers, the origin tile at e ≈ 1 is pixel-identical to the desktop.

Paths come from the XDG variables: `$XDG_CONFIG_HOME/omarchy/workspace-backgrounds.json` and `$XDG_STATE_HOME/omarchy/current/background`.

The tile that grows to full screen with a switch, and the cover after it, use a full-size texture of the likely target (the selection when it is not the active tile; the commit's target), as QML's `fullWallpaper`. Round A5: navigation does not pay for it on the main thread. A second worker decodes it; the upload (1-11 ms on the main thread) waits until the selection has stayed on the tile for 100 ms while the overview is open, or happens on the next pickup when a commit needs it. A deferred upload never runs while CLOSING or CLOSED: after an Escape it would land on the close's animation for a picture nothing shows. The last 3 full-size textures per monitor are kept, so a tile selected again needs no upload; up to 2 decoded images per monitor are kept while open and freed at CLOSED with every pending request (`releaseIdle`, `assets.hpp`). Cost: up to 3 × 14.7 MB of textures per 2560×1440 output (59 MB each at 5K) stay until unload, against 1 before Round A; Asahi's memory is shared by the GPU. A commit that comes between the select and the end of the 100 ms (or of the decode, about 85 ms of CPU) pays the upload in the close's first frames; T10's `commit-upload` reports it.

### 7.5 Liveness: wake, pump, re-assert, hand back

- **Wake at the key.** `toggle()` (an open, or a reversal to OPENING) unsuspends the board's hidden windows and sends them frame callbacks at once, one frame before the first RENDER_POST.
- **Pump.** At RENDER_POST of monitor M, at most once per refresh, for each board workspace ws with `ws->m_monitor == M` and `!ws->visible()`:
  - `sendFrameEventsToWorkspace(M, ws, now)`;
  - for every mapped, not hidden window: `setSuspended(false)` (a no-op when unchanged);
  - `breadthfirst(… frame(now))` over its surfaces, because Hyprland skips the subsurfaces (video) of windows it did not render.

  Visible workspaces, including a special workspace shown on a monitor, are never pumped. Their own output already sends their frame events, and a second, unsynchronised source would let clients render at up to twice the refresh rate.
- **Re-assert.** Hyprland re-runs `updateSuspendedStates` inside workspace changes, window moves and monitor moves (F26), including binds that pass through while the overview is open. In OPENING and OPEN, the four bus listeners of §7.1 unsuspend the board's hidden windows within the same call. The XDG update is deferred, so the configure carries only the final state (O23 checks the order).
- **CLOSING.** The pump stops. The target gets Hyprland's own frame events. The tiles fading out freeze and are suspended once.
- **Hand back.** At CLOSED or CANCELLED, `updateSuspendedStates()` runs in a tracked `doLater`.
- **Options.** `small_tile_hz`, `prewarm_on_alt` and `keep_video_awake` are off by default.

### 7.6 Damage, scheduling, re-entrancy, blur, captures

- **Damage (M1).** A toggle and every visible change damage all monitors. While not CLOSED, each monitor damages itself at RENDER_POST: a full repaint at 60 Hz while open.
- **Damage (M2).** Commit-driven, but never idle while a board client is waiting:
  - FIFO and commit-timing barriers release only on presentation (F23), and the pump runs only when a frame renders;
  - so while any board surface has a pending frame callback, FIFO barrier or commit-timer lock, its monitor keeps presenting (1 px of damage per refresh);
  - each board surface's `m_events.commit` damages its tile box, following subsurfaces, including new ones (`newSubsurface`).
- **When not to draw.**
  - Never into `m_renderingSnapshot` renders.
  - Never while locked.
  - Do draw into capture renders, so screenshots and screencasts show the overview (O9, must pass).
- **Re-entrancy.** A `CNestedScope` wraps every nested call (A.1).
- **Blur.**
  - The problem: `renderAllClientsForWorkspace` queues a full-monitor pre-blur whenever one is due, and pre-blurs run at the end of the frame. Unprotected, later tiles would capture desktop + scrim + earlier tiles into the blur cache. Translucent windows (Omarchy's terminals at 0.96–0.985) would then show a blurred overview, in tiles and on the desktop after the close.
  - The fix: `CNestedScope` clears `m_blurFBDirty` and the scene resources' dirty flag for each nested call and restores both after it. Both are read first, and the monitor's flag is restored last, because the monitor adapter shares it (F24).
  - Only Hyprland's own desktop pre-blur runs.
  - `backdrop_blur = 2` makes the scrim use `xray`, which reuses that cached pre-blur.
  - **Layers' live blur (Round A, D11).** Hyprland gives background and bottom layers with a blur rule the live-blur path whatever `xray` says (`blockBlurOptimization`, Renderer.cpp:1053; SurfacePassElement.cpp:97), and every live blur blurs the whole output behind it again: about 1.2 ms of GPU and of Mesa's driver-thread CPU per copy and output frame with blur 12 × 4. With the Omasense cards in 5-6 tiles per output that was about ten live blurs per output frame, 30 frames per second per output on 3 outputs. So the plugin turns the blur rule of a monitor's layer-0 and layer-1 surfaces off at the setprop level just around its own layer calls in small tiles (`shouldBlur()` reads the rule, LayerSurface.cpp:520-530; `renderLayer()` reads it once per call), and for the desktop's own layers 0 and 1 from RENDER_BEGIN to POST_WINDOWS when the overview is drawn over them (under the scrim or the big tile). Each slot goes back to what it held before the render ends; nothing else is changed. The big tile keeps the blur, weighed by its e on the surface elements its own call added (Hyprland takes the weight as the blur strength: the blur radius and the blurred backdrop's alpha both grow with e, as in its own fades), so its cards frost in as it grows and the handover stays exact (T5). While the big tile covers the output (the open's first frame, the close's last frames, the cover) the desktop's layers keep their blur, and the first such render after an unblurred one marks the monitor's pre-blur dirty, so translucent windows in the big tile sample a pre-blur of the blurred layers and the handover stays exact (T5). At CLOSED every monitor's pre-blur is marked dirty as well. What remains per output frame: the scrim, the bar and the dock, plus the big tile while it grows or shrinks (the timing log's `blurs` lines).
- **Direct scanout.** If `render:direct_scanout` ≠ 0, a fullscreen window could skip composition while input is held, and Hyprland has no API to block that (F13). So `toggle()` declines and QML opens. The live value is 0.

### 7.7 Cost (estimates per monitor-frame; T8 measures them)

- **Plugin CPU** (model, layout, culling, ≈ 60 elements): 20–60 µs.
- **Hyprland element building:** 5–15 µs per window, plus one layer per tile for Omasense.
- **GPU:**
  - scrim live blur 0.3–0.6 ms (xray ≈ 0);
  - tile fill for 7 tiles (≈ 1.5 MP) 0.1–0.3 ms;
  - Asahi draw overhead ≈ 5–15 µs per draw, ≈ 10 draws per window.

For 7 tiles × 3 windows that is +1–3 ms CPU and +0.5–1.5 ms GPU per monitor. The three outputs render one after another on Hyprland's thread, so T8 judges the sum per refresh period.

The first frames are the most contended. The woken clients render their first fresh frames into the same GPU queue, and a late fence pushes a flip to the next vblank. The levers:

- clients are woken at the key;
- covered tiles are not drawn;
- `small_tile_hz` is ready if T8 shows repeated frames.

A cold first open can also stall on shader compilation. The plugin warms its shader variants at its first frame and after config reloads (O25).

### 7.8 Tile pictures (M2)

Since M2 every small tile is drawn from its own picture (`tilefb.hpp`, `tilefb.cpp`) instead of from the window, layer and wallpaper elements on the direct path. `plugin:omaspaces:tile_pictures = 0` restores the direct path (M1 with Round A and M3a) at runtime; the rest of the pipeline is the same on both.

**What a picture is.** The tile's content (backdrop, wallpaper at 0.9 or the live layer 0 with its 0.1 dim, the Omasense cards, the windows, the no_screen_share boxes) rendered at four times the rest tile (1704 × 960 at 2560 × 1440; the canvas scale `Sfb = 4·tileW/W`), reduced 2:1 into a stored picture of twice the tile (852 × 480: an exact 2 × 2 box average, every stored pixel's centre samples the middle of a 2 × 2 block), with mipmaps (`glGenerateMipmap`, then `GL_LINEAR_MIPMAP_LINEAR`; a GL error falls back to linear and counts `mip_fails`). It is drawn as one textured quad with the tile's rounding, so windows are clipped to the rounded tile (D4 gone in small tiles). A zoom (1.09, the drag's 0.92, a glide) is the same quad at another box: a zoomed tile is its z = 1 picture magnified, with no re-render and nothing that can shimmer.

**The canvas** is a monitor-sized work buffer from Hyprland's pool (it has the monitor's stencil, which the frost needs), content in its top-left corner. Rules learnt from the prototype (design M2 items 1 and 1b): every canvas render uses `renderingTransformedSource = true`, because a hinted surface's damage is intersected with its untransformed box before the hint maps it (`ElementRenderer.cpp:295-302`) and a smaller damage clips windows at a vertical line; and no live blur runs inside a canvas (it would frost the main pass's backdrop, `Renderer.cpp:2022-2024`): every surface element of the private pass has its blur cleared.

**The cards (Omasense, layer 1).** Once per opening and per monitor, the layer-1 surfaces are rendered without blur at the canvas scale into an ARGB snapshot (QML's per-opening widget snapshot, `Service.qml:206-213`), again when the set of layer-1 surfaces or the layout changes. In a canvas the snapshot goes through Hyprland's own stencil path (`OpenGL.cpp:1885-1975`, `blurredBG` with `DISCARD_ALPHA` at 0.05): the frost where a card's alpha is at least 0.05, then the cards. The frost of a wallpaper texture is made once (on first use) by drawing it at monitor size and running Hyprland's own blur on it (`blurFramebuffer`: the desktop's size, passes, brightness, contrast, vibrancy and noise), kept at a quarter of the monitor; in a canvas it is laid at the content box, so the blur is the desktop's scaled to the tile (QML's `widgetsGlass`, `Service.qml:1684-1724`, blurs the tile's wallpaper at `glassRadius·thumbScale`). A frost is kept for the session, one per wallpaper texture, and goes with its texture (the wallpaper LRU), at a config reload (the blur settings may have changed) and at unload: in f051985 it expired with the pictures, and rebuilding each one (a monitor-sized 12 × 4 blur) in the first frame of every open after `keep_ms` made that frame 4-15 ms longer than with pictures off (review rvbperf). D11.

**The stamp.** A picture is rendered again only when its stamp changes: the CWorkspace object, the picture size, the theme background, the config generation, the frost option, the tile's wallpaper texture pointer (the same `wallpaper(id, mon, false)` the canvas draws and frosts with), the commit counters of the live layer 0 (active tile), the snapshot's generation and layer-1 set, and per window of the workspace (mapped or still fading): pointer, bounding box (1/4 px), alpha and dim (1/255), focus, mapped, no_screen_share, title, and the commit counters of its surface tree and its popups. Commit counters are `commit` listeners per `wl_surface`, made on first use, dropped at `destroy`. A window with a running animation (any animated variable Hyprland made for it or one of its decorations: position, size, alpha, dim, border colour and angle, shadow; read once per `decide` from the animation manager's active list) changes its tile's stamp on every frame while it runs: the busy-tile rule re-renders it (hz-capped), and the settled state's stamp differs from the last rendered one, so one more render shows the end state. In f051985 a picture rendered on an event's first frame kept that state: a focus change's border fade (in OPEN, or just before an open, for the whole opening) and a window's move or close while OPEN (review rvbpic; T12 `stale-anim`). The layer-1 set also hashes each card's blur and no_screen_share rules, so a rule change takes the snapshot again.

**The budget** (`decide`, once per monitor-frame before the tiles are drawn):

| state | rule |
|---|---|
| OPENING | A picture not yet made for this opening is made before its tile shows: at once for a tile drawn in this frame, within `tile_pictures_budget` (2) per monitor-frame for one the big tile still covers (its first frames cover most of them, so the work spreads). One made for this opening stays as it is until OPEN (QML: one capture per opening before the reveal, `Service.qml:2026-2038`). |
| OPEN | Dirty pictures within the budget, the selection first, then the oldest; a busy tile that is not selected at most `tile_pictures_hz` (30) times per second. Over the budget a dirty tile keeps its picture for a frame or two. |
| CLOSING | Pictures stay as they are (a missing one is made within the budget). |
| captures, snapshots, rotated outputs, three failures on a monitor | the direct path |

A tile larger than its picture and a placeholder (no workspace) are direct. Pictures are keyed by the board's monitor and the CWorkspace object, never by its id: M3a's renumbering (`changeWorkspaceID`) keeps the object, so a picture follows its workspace through a rename, and a weak reference drops it when the workspace goes.

**The big tile.** While it zooms (OPENING, CLOSING), its elements are collected as on the direct path (same hints and positions) into a private pass, rendered into a monitor-sized work buffer with full-monitor damage, and the tile's box of it is drawn back with the tile's rounding; at e = 1 (radius 0) it hands over to the plain direct path. With frosted pictures its cards are frosted the way a picture's are (`addBigCards`, the dump's `big_cards`): its live layer 1 is rendered without blur into a monitor-sized ARGB buffer at the tile's place and drawn into the canvas through the same stencil path, with the frost of the tile's own wallpaper laid at the tile's box. f051985 kept the cards' full live blur here (`blurW = 1`): Hyprland's blur kernel is the desktop's in pixels, so at the tile's scale it reached past the tile into the scrim and the neighbours and the cards were about 19 levels darker, with seams, for the whole zoom (review rvbpic; T12 `big-cards`: within 0.2 levels of the desktop at e 0.5, 0.25 and 0.1 now). At full screen the wallpaper frost equals the desktop's live blur where only the wallpaper is behind the cards, which is where they sit (a bottom layer), so the hand-over to the direct path (live blur, `blurW = 1`) has no step. The cards stay live in the big tile (only small tiles show the opening's snapshot). Windows with a blur rule keep their live blur in the canvas. Near the slot (e < 0.1: about the last 130 ms of an open, the first 20 ms of a close) the tile's own picture is drawn over the canvas at alpha 1 - e/0.1, so the hand-over to the plain tile at OPEN (Round A: the origin is a tile like the others) and from it at CLOSING has no step in sharpness, frost or corners. The picture of the origin is made while OPENING for this purpose (`WARM`).

**no_screen_share.** A monitor screencopy copies the presented frame, tiles included (57f6883e9865 leaked such a window from a hidden workspace's tile: 32975 red pixels in T12's scene). On every path the surfaces of a window or a layer surface with the rule are dropped and a black box stands in, as Hyprland's own share does for a visible one (`ScreenshareFrame.cpp:263-320`); pictures and the card snapshot never contain them. The big tile does the same until it is full screen (e ≥ 0.999), where Hyprland's own box covers the window in a capture; then its surfaces show. f051985 faded the box with 1 - e instead, which showed the window at intensity e in a capture taken during the zoom, beside Hyprland's box at its real place (review rvbpic: 24524 red pixels at e 0.5; T12 `nss-zoom`), and did not hide layers at all (T12 `nss-layer`). The cost is a step on screen at the last frame of a close: the black box becomes the window (D16).

**Memory and lifetimes.** A stored picture is 852 × 480 × 4 bytes with mipmaps (2.2 MB); the snapshot 1704 × 960 ARGB (6.5 MB) per monitor; the big tile's card buffer 2560 × 1440 ARGB (14.7 MB) per monitor once a zoom has drawn cards; a frost 640 × 360 (0.9 MB) per wallpaper texture. T12 measures about 94 MB in the dump's `bytes` with three boards open after zooms on each (about 50 MB before the card buffers). Each render also takes two monitor-sized work buffers from Hyprland's pool, which stays allocated: the review measured the nested Hyprland's GPU memory 150-200 MB above Round A while open (drm fdinfo), freed at expiry and unload, with no growth over 8 reload pairs. On unified memory that is the price of the pictures. Pictures are kept after a close for `tile_pictures_keep_ms` (30 s) by a 5 s timer, then freed; `tile_pictures_cap` (12) bounds the pictures per monitor that are not on its board this frame (a visible picture is never evicted); a workspace that goes takes its picture. Everything is freed with the EGL context current (`makeEGLCurrent`) at expiry (pictures, snapshots, card buffers; frosts only with their texture), at a monitor's removal (its pictures, snapshot and card buffer), when `tile_pictures` is turned off by a config reload (every config reload drops the frosts), and at unload (step 8). A GL error left pending before a picture's `glGenerateMipmap` is counted (`gl_errors`) and logged once, not discarded. The dump's `tilefb` line has the counts (`fbs`, `bytes`, `renders`, `fails`, `mip_fails`, `stale`, `evicted`, `nss`, ...), one `picture` line per picture.

**Options.** `tile_pictures` (1), `tile_pictures_frost` (1), `tile_pictures_budget` (2), `tile_pictures_hz` (30), `tile_pictures_cap` (12), `tile_pictures_keep_ms` (30000); for tests `debug_hold_e` (OPEN drawn at a fixed e, the origin as the big tile) and `debug_gpu` (a glFinish-timed monitor pass in the timing log, diagnostic only).

## 8. Layout and visuals

### 8.1 Which tiles (per monitor)

This follows QML `workspaceIdsFor` (`Service.qml:454-475`), with one change. Let block = ⌊(active − 1)/10⌋. A monitor's board lists, in order:

1. the ids block·10 + 1 … + 5, always, even when those workspaces do not exist yet (empty placeholders);
2. every other existing numbered workspace of that block, sorted;
3. guests: existing numbered workspaces of other blocks that are on this monitor, sorted.

Special workspaces are not tiles. Monitors are ordered by x, then y.

**Change (D9).** An existing workspace is a tile only on the board of the monitor it lives on. QML lists a block workspace that moved to another monitor on both boards. Every existing workspace still appears exactly once.

### 8.2 Layout (`Service.qml:596-609`)

space(px) = max(1, round(px·k)), where k = `[spacing] scale` × (base-size/12 when `scale-with-font` is set). Here k = 13/12.

| quantity | formula |
|---|---|
| gap | space(28) |
| maxW, maxH | 0.88·W, 0.78·H |
| cols | clamp(n, 1, 5) |
| rows | ⌈n/cols⌉ |
| tileW | ⌊max(space(140), min(space(460), (maxW − gap·(cols − 1))/cols, ((maxH − gap·(rows − 1))/rows)·W/H))⌋ |
| tileH | round(tileW·H/W) |

The grid is centred on the monitor. Columns are mirrored for right-to-left languages.

On this machine:

- gap = 30;
- n ≤ 4 gives 498×280 tiles;
- n ≥ 5 gives 426×240 tiles (S = 0.1664), with the grid at (155, 600) for n = 5, (155, 465) for 6–10 and (155, 330) for 11–15;
- the tile radius is R = max(rounding 6, space(10) = 11) = 11.

### 8.3 Look (values from `Service.qml` 1.7.5)

- **Scrim:** `#1a1b26` at α 0.72, plus Hyprland blur (live, or xray, per T8).
- **Tile backdrop:** `#1a1b26`.
- **Wallpaper:** α 0.9 in small tiles, 1 when big (full screen; in between it follows the zoom, §7.2 step 5).
- **Shadow:** black, α 0.45, blur 48, 9 px down; hidden for the big tile.
- **Active-workspace frame:** 3 px in the theme green (`#9ece6a`), radius R + 3, outside the picture; hidden while big.
- **Selection:** the selected tile is scaled ×1.09, unless it is the active one.
- **Colour:** the monitor with the selection is in colour; the others are grey.
- **Bar, dock and notifications:** stay above the overview, inert while it is open (D1).

### 8.4 What comes free and what is drawn

**Free** (Hyprland draws it, live and identical to the desktop):

- window contents, subsurfaces (video) and popups;
- borders, rounding, shadows, opacity, dim, blur behind windows;
- titlebars.so bars (O1);
- window animations;
- the active tile's wallpaper and every tile's Omasense cards (live layers).

**Drawn by the plugin:**

- the scrim and its blur;
- the textured wallpapers of the other tiles;
- each tile's backdrop and rounding, shadow and green frame;
- the selection zoom;
- grey (approximate in M1, exact in M2);
- drag and step-aside (M3).

### 8.5 Differences from QML 1.7.5

- **D1 (on purpose).** The bar, dock and notifications stay above the overview. This makes the handover exact and keeps notifications readable. While the overview is open they are inert, as under the QML overlay: the pointer grab gives them no input, and a click over them never commits the tile below. M4 makes them usable. Adding their surfaces to the grab needs care, because `setGrab` focuses the first grab surface when none is under the pointer (`SeatManager.hpp:53-54`).
- **D2 (gone).** The Omasense cards are live in every tile.
- **D3.** M1 dims the other monitors' tiles (background·0.45) instead of greying them. M2 uses a desaturation shader on tile framebuffers.
- **D4 (gone with tile pictures).** M1 does not clip windows to the tile: a floating window hanging off its monitor overflows the tile, and window corners poke out ≤ 2 px. Since M2 small tiles are pictures drawn with the tile's rounding and the zooming big tile goes through a canvas drawn back rounded (§7.8): windows and the live layer 0 are clipped to the rounded tile. With `tile_pictures = 0` M1's look returns.
- **D5.** There is no prepare phase and no hold at full screen.
- **D6.** Borders, title bars, opacity and blur are Hyprland's own, not QML replicas.
- **D7.** Keyboard focus never leaves the client: no focus churn, no switch retry (unless the O22 fallback is needed).
- **D8.** Hidden clients run while the overview is up, which adds load until the close.
- **D9.** A workspace is not repeated on another monitor's board (§8.1).
- **D10.** The open starts at full speed from the key's time. `open_bezier = 0.3,0,0.15,1` restores the QML curve. An arrow while it opens ends the open within 80 ms (Round A3), so the origin does not cover the neighbour that zooms in.
- **D11 (M2; decided for the user).** The Omasense cards in small tiles are frosted as in QML: from the tile's own wallpaper, with the desktop's blur scaled to the tile, cut to the cards (§7.8; QML `Service.qml:1684-1724`). Round A drew them unfrosted (no live blur in small tiles, which cost the frame rate in 57f6883e9865); that interim is gone with `tile_pictures = 1` and comes back with `tile_pictures_frost = 0` or `tile_pictures = 0`. As in QML the cards of small tiles are a snapshot taken once per opening: animated cards move in the big tile and on the desktop, not in small tiles until the next open. The zooming big tile frosts its live cards the same way (from its wallpaper, at its scale), so the look is the desktop's at both ends and in between; near the slot its picture covers the canvas (§7.8). The desktop's own layers under the scrim still lose their blur (Round A), which the scrim's blur hides (at most 4 levels).
- **Round A behaviour (parity with QML, `Service.qml:1495-1530`).** Each tile has its own zoom timeline (§6.2): the old selection shrinks back from where it is while the new one zooms in, key repeat never snaps a tile, and no tile is seeded at 1.09 at the open. Every close drops the selection's zoom (QML's `entering` is set at each close, `Service.qml:815`, and `zoomed` needs `!entering`), a commit's target as it grows (§7.3). Draw order is QML's z (§7.3), and at OPEN the origin is a plain tile. An arrow while the open still runs ends it within 80 ms of now (D10; counted from the select, not from the key's time, so a late key does not end the open in one frame); the arrow's own first frame may still show the enlarged origin over the neighbour by up to about 25 px (scene m1; 33 px for 3-4 frames before Round A).
- **Known (Round A).** After a switch while open the old origin's wallpaper changes in one frame from the live layer 0 to its texture (a small follow-up; with tile pictures the change is one picture render). The live layer 0 in the active tile is clipped to the rounded corners since M2 (its picture). (A commit target that shows a wallpaper texture no longer steps from 0.9 to 1 at the first CLOSING frame: since M3a the big tile's texture follows 1 - 0.1·(1 - e), as the live path does.)
- **D12 (M3a, confirmed by the user on 2026-12-08).** Escape during a drag cancels the drag only: the tiles glide back and the overview stays open. Alt+Up during a drag closes without a reorder. Every other key during a drag is swallowed. In QML, Escape closes and the reorder still lands at the release, and Enter during a drag switches and also reorders. The user confirmed it: Escape cancels the drag.
- **D13 (M3a).** Guests (workspaces of another block shown on this board) and the ids in Omarchy's merged records (`$XDG_STATE_HOME/omarchy/monitors/workspaces-merged`, read at each drag or Shift+arrow) can be neither moved nor passed. Their press does not lift and stays a click. QML moves them: Omarchy then sends the wrong content back to a returning monitor, and its reconcile pulls a renumbered guest back to its own monitor.
- **D14 (M3a).** Delete (remove a workspace) is still QML's: M3b. Alt+Shift+Up keeps opening the QML overview until then.
- **D15 (M3a).** A reorder renumbers workspaces instead of moving windows (§9.6), so layouts, custom splits, fullscreen, focus and custom names stay with the content, and Socket2 carries only `changeworkspaceid` events. QML moves every window and re-tiles visibly.
- **D16 (M2; changed by the user on 2026-12-08).** Windows and layer surfaces with a `no_screen_share` rule are shown in the tiles like any other (`hide_no_screen_share = 0`, the default): the user wants to see them. A capture taken while the overview is open then shows them in their tiles (Hyprland's own box covers only the window at its real place). `hide_no_screen_share = 1` brings back the earlier behaviour: a black box in every tile (surfaces dropped), opaque in the big tile until it is full screen (e ≥ 0.999), with a step at the last frame of a close; T12 `nss-zoom` and `nss-layer` test that mode, `nss-shown` the default.
- **D17 (M3a; confirmed by the user on 2026-12-08).** No reorder during the reveal: Shift+arrows during OPENING (about 300 ms) are dropped (the log's `shift ignored state=OPENING`), and a press that passes the click threshold during OPENING is neither a drag nor a click. QML allows both as soon as the overview is open (`Service.qml:1168-1169`, `2106`). Plain arrows work during OPENING (Round A). Kept: a drag or a renumbering under the moving big tile has no tile to land in yet; to revisit if the user reaches for Shift+arrows straight after Alt+Up.
- **D18 (the user's choice, 2026-12-08; unlike QML).** The active tile zooms like the others when the selection passes over it, once the selection has moved since the open (`navigated`, state.cpp `zoomTarget`); at the open the selection is the active tile and stays at 1, so the reveal ends without a bump. QML never zooms the active tile (`Service.qml:1506`). The zoomed active tile is drawn above the others as a zoomed tile is (model.cpp); T10's per-selection zoom checks now include it. A switch from outside the overview (followActive) is not navigation: the new active tile stays at 1 unless the user had already moved the selection.
- **D19 (the user's choice, 2026-12-09; supersedes D18's open).** The active tile is zoomed from the open: the open's selection starts at `kSelZoom` (state.cpp toggle), and the big tile blends that zoom in with the reveal (`z = 1 + (z - 1)(1 - e)`, model.cpp), so it shrinks straight from full screen to its zoomed place with no spring at the end. `zoomTarget` no longer excludes the active tile or the big one while OPENING. T14 checks it (the big tile only shrinks; it lands within 1.5 px of the tile x 1.09; every OPEN draw has it at 1.09).

## 9. Input and actions

### 9.1 Keyboard

Keys are taken with a handler on `g_pSeatManager->m_keyboardEventHandlers` (`SeatManager.hpp:17-43, :87`). It is pushed when input is taken (OPENING) and removed when input is released (CLOSING, CANCELLED, lock, unload). Hyprland calls that stack after its hotkeys and binds, and before the client (F21). Therefore:

- **Every Hyprland bind runs exactly as without the overview**, with no matching logic of ours. That covers `code:`, keypad, locked, release, transparent and non-consuming binds, and submaps. Examples: Alt+Up (closes the overview), Ctrl+Alt+S, Alt+Shift+S, Ctrl+Space, Alt+Tab, Alt+Home/End, Ctrl+Alt+M, Ctrl+Alt+Space, Ctrl+Alt+Tab, Ctrl+Alt+Delete, Super binds, media keys.
- **Every press no bind used goes to our handler**, which owns it until its release. The client sees neither, so its key state stays balanced.
- **A release whose press the client saw** (for example the Alt of Alt+Up) goes to the client.

| key (keysym) | action |
|---|---|
| Escape | Close without switching (the user's non-consuming Superwhisper bind on Escape still runs first) |
| Left, Right | Previous or next tile in the monitor's order, across its rows; past its first or last tile, the neighbouring monitor's last or first (T18) |
| Up, Down | The row above or below |
| Alt+Left, Alt+Right | The monitor beside, on its active workspace |
| Tab, ISO_Left_Tab | Next, previous |
| Home, End | First or last tile; pressed again, on to the neighbouring monitor |
| Return, KP_Enter, space | Commit the selection |
| Shift+arrows | Move the selected tile one place (Left, Right) or one row (Up, Down) within its block, and commit (M3a, §9.6) |
| Delete | Remove (M3b): calls the Lua global `omaspaces_remove(monitor_id, workspace_id)`, see T15 |
| Shift+Alt+Left/Right | Move the selected tile across to the neighbouring monitor, every monitor's own tiles as one list: the first place to the right, the last to the left (reorder.hpp, "Across monitors"; T17) |
| First arrow after the pointer hid the selection | Only shows the selection again |
| Any other key | Swallowed without action |

- **Keysyms** come from the keyboard the handler is given: `xkb_state_key_get_one_sym(kb->m_xkbState, keycode + 8)`. Layouts and options such as `caps:escape` behave as expected. Evdev codes are the fallback (O6).
- **Key repeat.** Swallowed keys get no repeat from anyone, so a `CEventLoopTimer` repeats held arrows and Tab, using the keyboard's `m_repeatDelay` and `m_repeatRate`.
- **Stack safety.** The stack is never changed from inside its own dispatch. Releasing input after a key our handler received goes through a tracked `doLater` (A.6). Taking input from the Alt+Up bind is safe, because binds run before the dispatch.
- **Lock.** The lock listener removes the handler at once, so password keys always reach the lock surface. The handler also ignores keys while locked.
- **Bus listener.** The bus `input.keyboard.key` listener cancels nothing. It only stamps key times and, with `prewarm_on_alt`, notices a lone Alt.
- **Lone Alt (O22).** The client sees Alt down and Alt up, with the bound Up between them, exactly as for Alt+Tab today. If an app toggles a menu bar on that, the fallback is QML's behaviour: a keyboard leave at open and an enter at close.

### 9.2 Pointer

- **Grab.** While input is held, an empty pointer seat grab is set (`CSeatGrab`, `m_pointer = true`, no surfaces). No surface accepts the pointer:
  - clients get a leave and no hover;
  - an open popup menu is dismissed;
  - titlebars.so, which ignores cancelled bus events but checks the seat grab, cannot press a title-bar button or start a window drag through a tile (F22).

  The grab is removed at CLOSING, CANCELLED and unload. Removing it refocuses.
- **Constraints.** `unconstrainMouse()` at open, because a client's pointer lock or confinement would keep the cursor away from the tiles. `simulateMouseMovement()` at CLOSED, so hover and focus-follows-mouse are current.
- **`input.mouse.move`** is cancelled while input is held: the pointer still moves, but clients get nothing. After ≥ 2 px of motion, the tile under the pointer becomes the selection (a zoomed tile wins), and empty space hides the selection.
- **`input.mouse.button`.** A press and release on the same tile, within space(8) = 9 px of motion, commits to that tile. On empty space, or over the bar, dock or notifications (the boxes of layers 2 and 3), nothing happens and the overview stays open. A longer move picks the tile up (M3a, §9.6); one that reorder refuses stays a click. A release is cancelled only if its press was, including after a close.
- **`input.mouse.axis`** is cancelled.
- **Cursor.** `setOverride("default")` at open, `unsetOverride` at CLOSED. In OPEN, `grab` (the open hand) over a tile and `grabbing` while one is dragged, as QML's Open/ClosedHandCursor (M3a).
- Touch, tablet and gestures pass through (M4 decides).

### 9.3 Commit and switch

`switchTo(M, W)`:

1. If M is not the focused monitor, `focusMonitor(M)` and warp the pointer to M's centre, as QML does.
2. `changeWorkspace(ws)`, or `changeWorkspace(std::to_string(W))` for a workspace that does not exist yet (Omarchy's monitor rules put it on M; O15).
3. `warp()` the old and new workspace's `m_renderOffset` and `m_alpha`, so Hyprland's slide never plays.

Keyboard focus was never taken, so QML's focus-restore race and its switch retries do not exist. The switch runs Hyprland's `updateSuspendedStates`. In CLOSING nothing re-asserts, so the fading tiles are suspended once.

### 9.4 Handover at close

- **Close without a switch.** The targets grow for 220 ms. The frame after they reach 1 is Hyprland's own frame: the same surfaces and layers, so nothing changes.
- **Close with a switch** (monitor M goes from A to B). bfcavaco.background slides the wallpaper for 300 ms on every workspace change; Omasense does not slide (F29).

```
M1 "cover"   t=0 commit: switch at once (no Hyprland slide) ─ B grows 220 ms ─ full screen, held (cover)
             ─ t = 300 + 30 ms: CLOSED, real desktop (the wallpaper slide finished underneath)
M2 "instant" t=0 commit: Socket2 hint "omaspaces>>switch,<monitor>,<ws>"; bfcavaco.background skips its
             slide for that switch ─ B grows 220 ms with the live layers ─ CLOSED once the wallpaper
             has committed (≈ 1–3 frames)
QML today    commit ─ switch at +30 ms ─ grow 220 ms ─ unmap when the switch has settled (≈ 350–380 ms)
```

During the cover, the full-screen tile is the live B at identity and input is already released, so typing and clicks reach the real windows underneath. M2 changes bfcavaco.background, which is another repository (§15.7).

### 9.5 Compatibility and IPC

- **Socket2.**
  - `openlayer>>bfcavaco-omaspaces` when leaving CLOSED, and `closelayer>>bfcavaco-omaspaces` on reaching CLOSED, so workspace-osd and focus-radar keep going quiet as they do now.
  - Also `omaspaces>>opened` and `omaspaces>>closed`, and the bus event `omaspaces.toggled`.
- **Lua.**
  - `hl.plugin.omaspaces.toggle([open])` returns `handled`.
  - `.state()` returns {open, monitors}.
  - Errors become a false return and a log line, never `luaL_error`.
- **QML.** Native declines while the QML overlay is mapped (Alt+Up then reaches QML and closes it). Native cancels itself if the QML overlay opens while native is open (`layer.opened`). The two never stack.
- **hyprctl.** `hyprctl omaspaces toggle|open|close|state|dump` (O8). `omarchy-shell bfcavaco.omaspaces …` keeps driving QML.

### 9.6 Reorder (M3a) and remove (M3b)

The QML behaviour to match:

- Shift+arrows and drag: the picked-up tile follows the pointer at ×0.92, and the other tiles step aside in 200 ms.
- Delete: the deleted workspace's windows join the previous workspace, and the later workspaces move back one place (M3b, still QML's).

**Gesture (M3a, `src/reorder.cpp`, QML's orderFrom/orderTo, slotFor, beginDrag, dragOver, endDrag, settle and shift).**

- A left press on a tile that moves more than space(8) = 9 px (Manhattan, `input.cpp` clickSlop) while OPEN picks the tile up. It becomes the selection, scales from its own zoom to 0.92 (130 ms OutBack 1.4) and is drawn above everything at its grid place plus the pointer's travel since the press (the pointer minus the grab offset).
- The target is the place whose grid box is under the pointer (QML's tileAt: the grid, not the boxes drawn now). The tiles between the two places, placeholders included, glide one place over (200 ms, Bezier 0.23,1,0.32,1, QML's Style.easeOut; 0 ms with animations off). Over a gap, a refused place, another monitor or off the board the last target stays (QML's dragOver).
- Hover selection is suspended while a tile is dragged or settling (QML's pointerWatch).
- The release drops the tile: it glides from where it is drawn into its place and back to its zoom, and the move commits if the place changed.
- Shift+arrows (QML's key set: Shift with Left, Right, Up, Down, keypad included, after Alt+Up and Alt+Left/Right) move the selected tile one place or one row with the same glide, and commit. Not while a move is under way, and not beyond the block. A held Shift+arrow repeats at the keyboard's rate (the plugin's own repeat, as for arrows); repeats during a settle are ignored, so a held key moves the tile once per settle, as QML's shift() with Qt's auto-repeat.
- A press can pick a tile up while the previous move settles (QML's beginDrag stops settleTimer). Once the previous commit is done (or there was none), the settle ends there: on the same board the tiles keep their glides (every target is then the tile's own place), the new tile is picked up where it is drawn, and the previously moved tile keeps the rest of its scale's way back on top of its own zoom. While the previous commit is still queued (until the next idle) the pick-up waits for the next motion.
- Keys during a drag: Escape cancels the drag (the tiles glide back, the overview stays OPEN); Alt+Up closes without a commit; every other key is swallowed (D12).
- Not movable and never targets: guests, and the ids in Omarchy's merged records (D13). A move that would shift a merged id is not a target either. A refused press does not lift and stays a click candidate: released on the same tile, it switches there.
- A close (`beginClose`) never commits: a drag or a queued commit is dropped (counted as an abort) and the tiles glide home during CLOSING, the dragged one back to its zoom; a move that already settles (committed, or nothing to commit) glides on. planFrame's close moves the boxes and the glides are added to them, so nothing jumps on the close's first frame (the double Escape: cancel, then close). The move ends when its glides are done, or at CLOSED; a reopen while it closes ends it.
- Every cancel (`cancelNow`: lock, broken, seat grab replaced), monitor added or removed, config reload and unload ends a move at once without a commit; a queued commit is dropped. So does any change of the dragged monitor's board (a workspace created, destroyed or renumbered by someone else, Omarchy's reconcile included), checked in every frame. The press's release stays taken, so no client sees it.
- planFrame applies all of it in one post-pass (`reorder::applyToPlan`): the offsets, the moving tile's box and scale, and the moving tile drawn last (while CLOSING, planFrame's own order and boxes, the growing tile on top, with the offsets and the rest of the lift added).

**Commit.** The native version renumbers workspaces with `Config::Actions::changeWorkspaceID` (declared and exported in 0.57.2), so windows keep their layout, custom splits, focus history and fullscreen state (D15). It runs from a tracked `doLater` queued by the release or the Shift+arrow, never inside a render stage or our nested renderer calls:

1. The board must still be the one the move started on, the overview OPEN and the session unlocked; otherwise the tiles glide back.
2. The mapping is QML's applyOrder over the places from..to: place k's id goes to the id of place slotFor(k). The renames cover the workspaces that exist: chains that end at a free id run from their free end; each cycle goes through one temporary id, the highest free id of the block that no step uses, else one above every id. A 3-cycle is 4 renames, a swap 3.
3. `$XDG_CONFIG_HOME/omarchy/workspace-backgrounds.json` is re-keyed first, as QML's remapBackgrounds: each moved entry goes to its new id with `desktop` = ((id−1) mod 10)+1, every other byte (unknown fields, other entries, layout) kept. It is a read-modify-write into a temporary file in the same folder, renamed over the original (atomic for readers; no fsync, which cost 8.8 ms on the compositor's thread; a rename over an existing file is crash-safe on ext4 and btrfs). With `HARNESS_DIR` set, a path outside it is refused, so a test never writes the user's file.
4. Each rename is checked first (the workspace still on the monitor with the expected id, the new id free). A failure rolls the done renames back in reverse, restores the JSON and leaves the tiles gliding home, with one notification. `debug_reorder_fail_step` makes the Nth rename fail, for tests.
5. The plugin's own id-keyed state follows: the selection and the previous selection (ids and indices), the big tile per monitor, the wallpaper assets (the path map, the full-size textures, and a source read that may have seen the old file is re-requested).
6. The glides are re-keyed from each tile's old index k to its new index slotFor(k), shifted by the difference of the two grid places, so nothing moves on screen at the renames; placeholders are keyed by their new id the same way (FLIP).
7. If the monitor's active workspace got a new id, its tile shows the wallpaper texture instead of the live layer from that frame on, and any close is held until wsAnimMs + 150 ms after the commit (M1's cover, §9.4). The texture is drawn at the live path's brightness: a big tile's texture alpha is 1 − 0.1·(1 − e), the same factor as the 0.1 backdrop rect over the live layer, so the active tile's pixels do not change at the renames (it was drawn at 1, a 10 % brightness step, until the review of `4ea1651`), and an M1 switch-close's chosen tile brightens continuously with the zoom. The installed Quickshell (0.3.2) follows `changeworkspaceid` by itself, so the bar and bfcavaco.background see the new id at once, and bfcavaco.background starts its slide then.

The commit takes 0.25-0.4 ms on the compositor's thread in the harness (JSON 0.2-0.3 ms, 3-4 renames 30-60 µs). Hyprland coalesces the renames' REFRESH_ALL into one doLater. QML (§9.6 before M3a) moved every window instead; that fallback is no longer needed (O17).

**Known effects.** Omarchy's merged records are keyed by id, hence D13. A move that turns an extra tile (an id above base+5) into a placeholder shrinks the board: the layout changes in one step after the commit (the glides are re-keyed against the old layout, and offsets cannot carry a change of tile size), as in QML. Omarchy's workspace-modes react to `window.move_to_workspace`, which a renumber never fires: with per-id modes or per-id layouts the content keeps the old id's floating or tiled state while the id's rules follow the id (no modes or layouts are saved today). Each temporary id shows up in Socket2 as two `changeworkspaceid` events.

Per-workspace wallpapers follow by rewriting `$XDG_CONFIG_HOME/omarchy/workspace-backgrounds.json`. That is the only user file the plugin writes, and only on these explicit actions.

## 10. Safety

1. **No hooks or patches.** The plugin uses only exported functions, plus protected members of the exact headers the running binary was built from. The gates of §5.3 cover the pointer-to-member trick.
2. **No exception or longjmp crosses into Hyprland or Lua.**
   - Every listener, timer, handler, Lua function and hyprctl handler runs inside `guarded()`, which is `noexcept`: it catches everything, logs, moves the state to CANCELLED and notifies once.
   - All state is one heap object created in `PLUGIN_INIT` and deleted in `PLUGIN_EXIT`. The only static is its pointer, so a reload starts clean, and no static destructor runs at exit.
3. **No assert is reachable.** Options use typed handles or checked reads, never `CConfigValue`.
4. **Only weak references across frames** (`PHLMONITORREF`, `PHLWORKSPACEREF`, `PHLWINDOWREF`). Frame data is keyed by `MONITORID` and dropped on monitor removal. Every frame resolves everything again.
5. **Monitor and workspace removal.**
   - The model is rebuilt every frame.
   - If the selection's monitor goes away, the selection moves to the focused monitor.
   - With no monitor left, the state becomes CANCELLED.
6. **Lock screen.** The lock listener cancels synchronously:
   - the key handler and the pointer grab go at once;
   - the pump and self-damage stop;
   - the CLOSED cleanup runs without animation.

   While locked, every input path returns early, `toggle()` declines and nothing is drawn.
7. **Snapshots.** Never draw into `m_renderingSnapshot` renders.
8. **Input is held only in OPENING and OPEN**, and released on every way out: CLOSING, CANCELLED, lock, unload, watchdog.
9. **Watchdog (drawn or cancel).**
   - **Broken.** If OPENING or OPEN has drawn nothing on any monitor 100 ms after the toggle although main-pass frames were rendered, or a monitor has two main-pass RENDER_POSTs in a row without our draw stage:
     - the state becomes CANCELLED;
     - the plugin marks itself broken and notifies once;
     - `toggle()` declines from then on (QML).
   - **No frames at all** (outputs off): the overview only cancels.
   - **Not counted:** window-snapshot renders (O9 checks which renders emit stages).
10. **Unload** (`PLUGIN_EXIT`, idempotent), in this order:
    1. Remove the key handler and the pointer grab.
    2. Clear the listeners and remove the timers.
    3. Stop and join the decoder `std::jthread`.
    4. Drop the tracked `doLaterLock`s and readable waiters.
    5. Unless `g_pCompositor->m_isShuttingDown`: `updateSuspendedStates()`, unset the cursor override, post `closelayer` if open, damage all.
    6. Remove the bus event, the hyprctl command and the Lua functions.
    7. Release the textures (main thread).
    8. Append to `clean-exit`.
    9. Delete the state.
11. **The gates run twice:** `load.sh` before `dlopen`, and `PLUGIN_INIT` (API hash and `dladdr`) before anything is registered.
12. **Build hygiene.**
    - One instance.
    - A unique file per build.
    - No visibility flags; `-fno-gnu-unique`, `-z now` and `-z nodelete`.
    - `symgate.sh` on every build.
13. **Files.** The plugin writes only:
    - `$XDG_STATE_HOME/omaspaces/clean-exit`;
    - `timing.log` (with `debug_timing`);
    - in M3, on explicit actions only, `workspace-backgrounds.json`.

    With `HARNESS_DIR` set, it refuses any write outside that directory.
14. **Harness first.** Every build runs in the nested headless Hyprland before any live use, and every new build id passes the smoke test before `load.sh` loads it.
15. **Live session.** Loading, unloading or binding on the live compositor happens only after the user's OK (§15), with `unload.sh` and the kill switch ready. Config changes are committed under the dotfiles rule (§13).

## 11. Testing

### 11.1 Harness

The harness exists at `/tmp/claude-1000/s/390765279229/scratchpad/native/harness`:

- a nested headless Hyprland 0.57.2 under a headless sway, with three 2560×1440 outputs at 59.951 Hz;
- the scripts `hctl.sh` (a guarded hyprctl), `run-client.sh`, `shot.sh`, `rec.sh` (wf-recorder + `framestats.py`) and `input.sh`;
- a verified cleanup; redirected XDG directories; `HARNESS_DIR` set.

Plugins are loaded only there.

Additions:

- **Location.** Move it to `native/test/harness` (§15.1).
- **`tools/vkbd.c`.** A virtual keyboard with the standard `us` keymap, sending millisecond-exact sequences (`vkbd 'alt+up' 50 'alt+up'`). It refuses to run unless `WAYLAND_DISPLAY` and `XDG_RUNTIME_DIR` match the harness, so it can never type into the live session.
- **More tools.**
  - `tools/lockclient.c`: ext-session-lock-v1, no password.
  - `tools/conflog.c`: logs every configure (suspended state) and every key.
  - `pages/video.html`: a local `<video>`.
- **Real clients, isolated.** Chromium and Electron with `--user-data-dir` under the harness; Firefox with `-no-remote -profile`; foot.
- **`conf/extra.lua`:**
  - Omarchy-like monitor-workspace rules (11–20, 21–30, 31–40);
  - the 300 ms easeOutQuint `workspaces` animation;
  - titlebars.so;
  - stand-ins for the user's bind shapes (`exec touch $H/out/bind-<name>`), including a non-consuming Escape and a transparent Alt release;
  - a translucent foot (0.96, blur);
  - a background layer client and a bottom layer client with blurred cards (O3b).
- **`debug_timing = 1`.** Logs CLOCK_MONOTONIC ns for:
  - key stamps and toggles;
  - each RENDER_BEGIN (now, predicted t, e), POST_WINDOWS and RENDER_POST;
  - `presented`;
  - transitions;
  - wake and pump counts;
  - nested pre-blur count;
  - culled tiles.
- **`tools/presented.py`.** Presented-interval histograms per output, key → presentation latency, and Δe against the curve.
- **`tools/framediff.py`.** Per-region differences between consecutive recorded frames.
- **M2 debug builds.** KHR_debug and `glGetError` checks.

### 11.2 Acceptance tests

Each test is a script (`t1_latency.sh` … `t9_load.sh`). A refresh is 16.68 ms.

| test | setup | pass |
|---|---|---|
| **T1 latency** (R1) | 3 outputs, 5 tiles each. 50 Alt+Up presses via vkbd at random phases. Half the runs have a 60 fps mpv on every active workspace (flips pending). Also the first press after a load and the first after a config reload | Per output, from the key's time to the presented timestamp of the first frame with e ≤ 0.95: idle p95 ≤ 20.7 ms (1 refresh + 4 ms) and max ≤ 2 refreshes + 4 ms; busy p95 ≤ 2 refreshes + 4 ms; cold-start presses within the same limits; the first frame's e within 10 % of the curve at its presentation time |
| **T2 smoothness** (R1) | Open, 2 s of mosaic, close, plus double presses; 20 runs | During the 300 and 220 ms animations, no presented interval over 1.5 refreshes. Δe between consecutive presented frames within 10 % of the curve's change between their timestamps. Prediction error ≤ 2 ms p95 (O24) |
| **T3 liveness** (R3) | Hidden workspaces with: mpv testsrc2 at 60 fps; foot with a counter; Chromium playing `video.html`; a Chromium `--app` window; Firefox playing `video.html`; an Electron app; `conflog`. A pass-through bind that really switches workspace (Ctrl+Alt+code:11 → workspace 2) and a window move while OPEN | mpv and foot: first fresh commit ≤ 2 refreshes after the key; the mpv tile changes on ≥ 57 of 60 refreshes per second; mpv `frame-drop-count` < 5 %. Browsers and Electron: first-fresh latency and fps reported (p50, p95), with a target of ≥ 50 fps from 300 ms after the key, and §0 is restated from these numbers. `conflog` sees no `suspended` configure while open. Suspension is Hyprland's again within 2 refreshes of CLOSED |
| **T4 double press** (R4) | A second Alt+Up at 0, 8, 17, 50, 100, 150 and 300 ms; a triple press at 0, 50 and 100 ms; 20 runs each | After the last transition the frame equals the reference desktop shot (outside live regions), and no later frame shows overview content. e is continuous. Each run ends within the §6.4 time + 1 refresh |
| **T5 handover** (R5) | Close without and with a switch (test background layer); a translucent foot on the origin and target, not masked; a block workspace moved to another monitor | Last overview frame vs first plain frame: max channel difference ≤ 2 outside live content, terminals included. No blurred overview behind them after CLOSED. 0 nested pre-blurs in every frame (O19). The moved workspace is only on its own monitor's board |
| **T6 input and parity** (R7) | Stand-ins for Ctrl+Alt+code:10…19 and the keypad, Ctrl+Alt+Left/Right, Ctrl+Alt+Shift+arrows, Ctrl+Alt+S, Alt+Shift+S (grim), Ctrl+Space, Alt+Tab, locked Alt+Home/End, Ctrl+Alt+M, Ctrl+Alt+Space, Ctrl+Alt+Tab, Super+1, XF86AudioRaiseVolume, the non-consuming Escape and the Alt release bind. Also: a focused `conflog`; titlebars.so with a floating window whose close button is under a tile; a pointer-locked client; a lone-Alt-sensitive app | While open, every stand-in fires and the overview's keys act. `conflog` gets no key press while open and has no stuck key after the close. A click on the tile over the close button commits the tile and the window stays open. Hover works with the pointer-locked client. Clicks over the bar and dock never commit. A screenshot taken while open shows the overview (O9). No menu toggle on lone Alt, or the O22 fallback is active |
| **T7 robustness** | In each state (CLOSED, OPENING, OPEN, CLOSING): output off and on, workspace destroyed, tile window closed, config reload, unload, `lockclient` (lock, type, unlock), a test layer `bfcavaco-omaspaces` mapping, `exit` of the nested Hyprland. Options with wrong Lua types. 1,000 random keys, toggles and clicks | No crash, abort or nested log error. State restored: suspension, cursor, no seat grab, no key handler, `closelayer`. Under lock, keys reach `lockclient`, the state ends CLOSED, and there is no pump or self-damage. `exit` while open writes `clean-exit` and no crash report. Wrong types fall back to defaults with a log line |
| **T8 performance** (R6) | 3 outputs × 7 tiles × 3 windows, with Chromium and Electron hidden; 10 s of mosaic; 20 open/close cycles; `backdrop_blur` = 1 and 2 | No presented interval over 1.5 refreshes in any animation. Plugin CPU ≤ 0.5 ms p50 and ≤ 1.5 ms p99 per monitor-frame. Summed render CPU of the 3 outputs ≤ 10 ms p99 per refresh. ≥ 99.5 % of mosaic intervals at 1×. GPU time reported (timer queries, or `glFinish` in a debug build). The `backdrop_blur` default becomes 2 if live blur costs > 0.5 ms GPU or causes any interval over 1.5 refreshes |
| **T9 build, load, recovery** (R8) | `symgate.sh` on every build and on `vis-hidden.so`. `load.sh` and `unload.sh` on the nested instance with faked inputs: the kill switch; no `clean-exit` (no report, a report naming us, one naming only titlebars); a `(deleted)` exe or library; a build-id, `abiHash` or `pkg-config` mismatch; a build failure; a smoke failure; an already-listed build; a load not listed afterwards. Load/unload of the same id and of 20 successive ids. All under a fake `HOME` and `XDG_STATE_HOME` | Each case takes its documented branch and notifies. No load happens in any failure branch. `symgate.sh` fails `vis-hidden.so` and passes the build. After 20 reloads, no stale listener, handler or grab remains, and RSS grows ≤ 1 MB per reload |

### 11.3 Where each number is confirmed

- **Harness:** correctness, smoothness and relative timing, all of T1–T9. Frames come from aquamarine's timer, not a real vblank.
- **Second VT (§15.2):** T1 and T8 absolute numbers on real DRM page flips.
- **Live session (§15.3):** T1 and T8 again, then normal use. The QML baseline was measured there.

### 11.4 Smoke test (per new build id, run by `load.sh`)

`test/smoke.sh SO`:

1. starts a fresh harness and loads SO;
2. runs T4 (a double press at 50 ms, and the triple press);
3. runs a T6 subset: a stand-in bind fires while open; Escape, the arrows and Return act; the focused client gets no key;
4. runs a T7 unload while OPEN;
5. stops the harness.

Any failure, crash or nested log error fails it. It never touches the live instance (`hctl.sh` guards).

## 12. Milestones

| | scope | exit criteria | estimate |
|---|---|---|---|
| **M0** feasibility (harness only) | A probe plugin from `render/skel.cpp`, `plugin/skel.cpp` and `architect-final/probe.cpp`, built by `build.sh` with `symgate.sh`. Scripted answers to O1–O26. First T1, T2 and T8 numbers | The must-pass questions pass (O1, O3, O5 for mpv and foot, O9, O19, O20, O21, O23). Every other question has its fallback chosen. A one-page M0 report goes to the user | 2 days |
| **M1** live zoom, live mosaic, keyboard and pointer | §4–§10 for open, navigate and switch. Includes: the scripts (§5); the state machine with time anchoring and prediction; the draw list with culling and nested scopes; QML's layout and look (grey approximated); the key handler and repeat; the pointer grab, hover and click; switch without slide, plus the cover; wake, pump and re-assert; Socket2, Lua and hyprctl; safety items 1–15; the test tools | T1–T9 pass in the harness; the results go to the user | 6–8 days |
| **M1-live** (needs §15.2–15.4) | The second-VT run; the live trial; then the bind and autostart change, committed in the dotfiles | T1 and T8 pass on real vblank. A day of normal use with no crash and no stuck input. The user's OK to keep it | 0.5–1 day |
| **M2** exact look and efficiency | Tile framebuffers: exact clipping and rounding, the grey shader, small tiles at 2× (O26). Done (§7.8, T12): tile pictures at 4× rendered, 2× stored with mipmaps, frosted cards, the big tile's rounded canvas, no_screen_share boxes; the grey shader and commit-driven damage are still open. Commit-driven damage with keep-alive (§7.6). bfcavaco.background's instant-switch hint (§15.7), so no cover. `prewarm_on_alt` and `keep_video_awake` measured | D3 and D4 gone. An idle mosaic with mpv and a Chromium video on hidden workspaces holds ≥ 57 fps per tile while drawing only on change. A close with a switch ends ≤ 3 frames after the grow. T1–T9 still pass | 3–5 days |
| **M3** reorder, remove, drag | M3a: Shift+arrows, drag with step-aside, renumbering (O17 answered), wallpaper remap (§9.6). M3b: Delete; then the Alt+Shift+Up bind goes (§15.5) | Parity tests against QML for order, removal and wallpapers (M3a: T11). T1–T9 still pass | 3–5 days |
| **M4** polish | RTL, special workspaces, fractional scale, transforms, mixed monitor sizes, reduced motion, options before load (O18), a usable bar, dock and notifications while open, touch, tablet and gestures, README | The parity checklist against QML 1.7.5 passes | 2–4 days |

Total ≈ 16–25 dev-days, plus 0.5–2 days per Hyprland minor release for API ports.

M1 is the smallest version that is clearly better than QML:

- the zoom starts with the key, instead of 260–350 ms later;
- video plays everywhere;
- there are no ghosts;
- the close is exact;
- every bind keeps working.

Reorder, remove and drag stay in QML until M3, one chord away (Alt+Shift+Up).

## 13. Rollout

1. **Harness.** M0 and M1 happen entirely in the harness: in the scratchpad until §15.1 is answered, then in `native/test/harness`. The T1–T9 results go to the user.
2. **Second VT (§15.2).** Confirms T1 and T8 on real vblank.
3. **Live trial (§15.3).** `build.sh`, then `load.sh` once on the live session. `unload.sh` is the rollback and `native-disabled` the kill switch.
4. **Binds and autostart (§15.4–15.6).** The binds (§5.5) and the `exec_on_start` line go into `~/.config/hypr/bindings.lua` and `autostart.lua`. They are committed in `~/Work/omarchy-dotfiles` under the global rule:
   1. check that the paths are in `files.txt`;
   2. run `snapshot.sh`;
   3. `git add` only those paths;
   4. commit with a pt-PT message, for example "Alt+Up usa o Omaspaces nativo quando carregado; QML fica de reserva e em Alt+Shift+Up";
   5. do not push.

   Build outputs (`~/.local/lib/hyprland`) and state (`~/.local/state/omaspaces`) are not dotfiles. The native sources are committed in the Omaspaces repository, which is never mixed with the dotfiles.
5. **After M3.** The Alt+Shift+Up bind goes, in another dotfiles commit.

## 14. Risks and open questions

Risks:

1. **A compositor crash takes down the session.** Mitigation: §10, the harness, T7 fuzzing, the smoke test per build, crash-loop markers, the watchdog.
2. **Hyprland updates.** A rebuild and a smoke test are automatic. Renderer API changes cost 0.5–2 days per minor release, and QML serves Alt+Up meanwhile.
3. **GPU contention in the first frames, and Asahi's per-draw cost.** T8 decides. The levers are culling, xray, `small_tile_hz` and the M2 framebuffers.
4. **Other plugins.** titlebars.so (listed as `hyprbars`) is the only other plugin loaded. It ignores `cancelled` (handled by the seat grab) and sees our nested stages once per tile (T6 runs with it). Any plugin added later gets the same audit.
5. **Browser and Electron resume latency** may show a last frame for 100 ms or more. T3 measures it; `prewarm_on_alt` is the M2 experiment.
6. **Unsuspended clients** cost CPU and GPU while the overview is up (D8).
7. **Lone Alt** (O22).
8. **Busy-output floor.** With the legacy scheduler, a press during a pending flip presents up to 2 refreshes later. The plugin does not touch `new_render_scheduling`.
9. **`nodelete`** leaves old builds mapped until re-login (development only).
10. **Small-tile minification** (O26). Resolved by tile pictures (§7.8): text tiles 37-42 dB against the ideal downscale (the direct path 27-32 dB, T12).
11. **Tile picture memory and first-frame cost.** About 94 MB in the dump with three boards open (pictures, snapshots, the big tile's card buffers, frosts), plus Hyprland's work-buffer pool (150-200 MB of GPU memory above Round A while open), freed 30 s after a close (frosts with their textures); the opening's first frame renders the pictures of the visible tiles (about 1 ms of GPU each on M2 Max, T12, §7.8). Frosts now live for the session, so only the first open after a load or a config reload builds them in its first frame. With real 3840 × 2160 outputs at scale 1.5 the pictures are 2.25× larger (M4).

Open questions for M0, each with its fallback. Must-pass questions are marked.

| | question | fallback |
|---|---|---|
| O1 (must) | Are windows, popups, subsurfaces, titlebars.so bars and fullscreen windows placed right under the hint, via the member pointer from POST_WINDOWS? | Bring the M2 tile framebuffers forward |
| O2 | Does anything clip window elements to the tile? | M1 accepts D4; M2's tile pictures clip (§7.8) |
| O3 (must) | Does `renderLayer` place layers 0 and 1 right under a hint? | Wallpaper textures everywhere |
| O3b | What do the Omasense frosted glass and its cost look like in small tiles? | Omasense only in the active tile until M2 (D2 returns). Round A: the cost was the frame rate (§7.6); the cards were drawn unfrosted in small tiles. M2: frosted from the tile's wallpaper in its picture (D11, §7.8) |
| O4 | Scrim blur, live vs xray: cost and look | T8 picks `backdrop_blur` |
| O5 (must for mpv, foot) | Does the pump give 60 fps with no protocol errors, and restore suspension? What are the browser resume times? | Frame callbacks per surface only |
| O6 | Keysyms through the given keyboard (layouts, `caps:escape`) | Evdev codes |
| O7 | Is `toggle` callable after a runtime load and a config reload, with `pcall` returning the boolean? Does the bind run inside the key's own `onKeyboardKey` (the 5 ms anchor window, A.2)? | Recognise Alt+Up on the bus and cancel it before the binds; widen the window |
| O8 | Is the hyprctl command reachable? Do Socket2 listeners see `postEvent`? | Lua only |
| O9 (must) | Do screenshots and screencasts include the overview? Which renders emit stages (snapshots, captures, mirrors)? | Draw at LAST_MOMENT in capture renders; count frames from `presented` |
| O10 | Does `m_events.lock` fire before the lock surface gets keys? | The `isSessionLocked()` checks (already planned) |
| O11 | Pinned, special, fullscreen and tearing windows in tiles | Hide the special workspace on open (M4) |
| O12 (must, M1) | Output hot-unplug in each state | None |
| O13 | T1 and T8 numbers on 3 outputs | None |
| O14 (must, M1) | 20 successive builds loaded and unloaded, and the same id reloaded, with no leaks | None |
| O15 | Does `changeWorkspace("<id>")` for a new workspace land on the intended monitor? | `moveToMonitor` after creating it |
| O16 | Does the border element draw outside its box? | Grow the box by 3 px |
| O17 | What does `changeWorkspaceID` do to the bar and Socket2 consumers (M3)? Answered: Quickshell 0.3.2 follows `changeworkspaceid` itself (every shell consumer sees the new id at once); Socket2 gets only `changeworkspaceid` events; no window, focus or workspace events (T11) | Move windows, as QML does (not needed) |
| O18 | Do `plugin:omaspaces` options work when set before the load? | Set them after the load |
| O19 (must) | Do nested calls queue 0 pre-blurs, and is the desktop pre-blur intact after a close? | None: it must pass |
| O20 (must) | Do only unbound presses reach us, with every bind shape still running and releases balanced? | Cancel on the bus before the binds, matching with `findConflictingBind` |
| O21 (must) | Seat grab side effects: leave and enter, popups, titlebars, cursor, drag-and-drop, constraints | Add the bar and dock surfaces to the grab; skip the grab during DnD |
| O22 | Does any of the user's apps toggle a menu bar on the lone Alt release? | A keyboard leave at open and an enter at close |
| O23 (must) | Do the bus events fire after `updateSuspendedStates` in the same call, so there is no suspended toggle while open? | Re-assert at RENDER_BEGIN too |
| O24 | Is the prediction error ≤ 2 ms p95 on idle outputs? | Margin from measured render times |
| O25 | Cold start, with and without shader warm-up | Warm up into a 64×64 framebuffer |
| O26 | Text shimmer of live windows at S ≈ 0.17 | M2 tile framebuffers at 2×, downsampled: done (§7.8) |

## 15. Decisions for the user

Only these need the user's OK, and each has a recommended answer. Everything else is reversible engineering inside the harness. The visible differences from QML (D1, D9, D10) need no OK now; the user can object at the live trial.

| # | decision | when | recommended |
|---|---|---|---|
| 15.1 | Develop in `~/Work/OMASPACES/native/` (the Omaspaces repository, remote bfcavaco/omaspaces), and move the harness to `native/test/harness`. Commits there; no push without asking | Before M0 | Yes |
| 15.2 | A test session on a second VT: the user logs in on another VT and starts Hyprland with the harness config (real DRM and vblank, no user apps, about 20 minutes at the keyboard) for T1 and T8 absolute numbers. A crash there costs nothing | After M1 passes in the harness | Yes |
| 15.3 | The first load into the live session (`load.sh` once, run by the user, or by Claude with this OK), with work saved and `unload.sh` and the kill switch ready. A plugin crash would close every window | After 15.2 | Yes, at a moment the user picks |
| 15.4 | Change the Alt+Up bind to the native-with-fallback form (§5.5), and add `load.sh` to `autostart.lua`. Committed in `~/Work/omarchy-dotfiles` (`files.txt`, `snapshot.sh`, `git add` of only those paths, a pt-PT message, no push) | After a few days of 15.3 | Yes |
| 15.5 | Add Alt+Shift+Up → the QML overview, so reorder, remove and drag stay one chord away until M3. The bind goes after M3 (another dotfiles commit) | With 15.4 | Yes |
| 15.6 | At the first login after a Hyprland update, `load.sh` rebuilds and runs the 1–2 minute smoke test in the background before loading. QML serves Alt+Up meanwhile | With 15.4 | Yes |
| 15.7 | M2 changes bfcavaco.background (another repository) to skip its wallpaper slide for a switch made by the overview. This removes the 330 ms cover | M2 | Yes |
| 15.8 | Report to Omarchy that titlebars.so acts on mouse buttons that other plugins cancelled. The overview does not need the fix, and an issue is a public post | After M1 | Yes, optional |

Not asked now: `prewarm_on_alt`, `keep_video_awake` and `small_tile_hz` stay off unless measurements and a later question to the user turn them on.

## Appendix A. Code sketches

The complete sketches and scripts are Appendix A of `/tmp/claude-1000/s/390765279229/scratchpad/native/architect-final/design-final-full.md`. All plugin code lives in an anonymous namespace (F20), and `g` is the single heap state object.

How they were checked:

- **A.1–A.6** compile verbatim against the 0.57.2 headers (`architect-final/check/appendix-check.cpp`), with no warnings from the sketches under `-Wall -Wextra`.
- **A.7** scripts are extracted as `check/block0.sh` (build), `block1.sh` (symgate), `block2.sh` (load) and `block3.sh` (unload). All pass `bash -n`.
  - `symgate.sh` passes `probe.so` and fails `vis-hidden.so`.
  - The crash-loop guard passes six fake-state cases.
  - The staleness gates pass on the live session and fail on an altered `version.h`.
- **Compiled skeletons:** `native/render/skel.cpp` and `native/plugin/skel.cpp`.

| | contents |
|---|---|
| A.1 | `SRendererAccess` (pointer-to-member access to the protected `renderAllClientsForWorkspace` and `renderLayer`), `CNestedScope`, `CTileHint` (TRANSLATE then SCALE), `CIdentityAfter` (RAII), `CNoSimplifyElement` |
| A.2 | `SAnim`, the bezier, OutCubic and OutBack curves, `predictPresent`, `keyTime`, `keyAnchor` |
| A.3 | `toggle`, `enter(state, announce)`, `finish`, `cancelNow`, `closedSideEffects` (with `closedPending`/`closedLater`), `armWatchdog`, taking and releasing input |
| A.4 | `onStage` (BEGIN, POST_WINDOWS, LAST_MOMENT, POST), main-pass frame counting, the draw list |
| A.5 | `wakeBoards`, `pumpHidden(mon, now, fromToggle)`, `reassert` |
| A.6 | The seat key handler, the key-time listener, key repeat, the pointer listeners, `onMouseButton` |
| A.7 | `build.sh`, `symgate.sh`, `load.sh`, `unload.sh` |

The two pieces the review turned on, as compiled:

```cpp
class CNestedScope {
  public:
    CNestedScope(Render::CRenderContext& ctx, const PHLMONITOR& mon) : m_mon(mon), m_sr(ctx.sceneResources()) { // Context.hpp:45
        ++g->inside;
        m_monDirty = mon->m_blurFBDirty;                                                        // Monitor.hpp:374
        m_srDirty  = m_sr && m_sr->blurDirty();                                                 // SceneResources.hpp:36
        if (m_sr) m_sr->setBlurDirty(false);                                                    // SceneResources.hpp:37
        mon->m_blurFBDirty = false;
    }
    ~CNestedScope() {
        if (m_sr) m_sr->setBlurDirty(m_srDirty);
        m_mon->m_blurFBDirty = m_monDirty;
        --g->inside;
    }
  private:
    PHLMONITOR                   m_mon;
    SP<Render::CSceneResources>  m_sr;
    bool                         m_monDirty = false, m_srDirty = false;
};

// SKeyEvent::timeMs is CLOCK_MONOTONIC in ms, wrapped to 32 bits; steady_clock is CLOCK_MONOTONIC.
// Clamped to [now - 50 ms, now]: virtual keyboards send their own clocks, and a stamp a little in
// the future (rounding) counts as now.
Time::steady_tp keyTime(uint32_t timeMs, Time::steady_tp now) {
    const auto    nowMs = (uint32_t)std::chrono::duration_cast<std::chrono::milliseconds>(now.time_since_epoch()).count();
    const int32_t age   = (int32_t)(nowMs - timeMs);                                            // modular difference
    return now - std::chrono::milliseconds(std::clamp(age, 0, 50));
}

Time::steady_tp keyAnchor(Time::steady_tp now) {             // the bind runs inside the key's own dispatch
    return g->lastKey && now - g->lastKey->seen < std::chrono::milliseconds(5) ? g->lastKey->at : now;
}
```
