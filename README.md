# Omaspaces

A workspace overview for the [Omarchy](https://omarchy.org) shell, in the spirit of Mission Control.
Press <kbd>Alt</kbd>+<kbd>↑</kbd> and every monitor shows live previews of its own workspaces, with each window in place.

![Omaspaces on a 2560×1440 monitor](docs/screenshot.png)

![Opening and leaving: the workspace shrinks into its tile, and the chosen one grows back](docs/zoom.gif)

Omaspaces comes in two parts that share one look and one key:

- **The shell plugin** (QML, in this folder): installs with `omarchy plugin add` and works on any
  Omarchy setup.
- **Omaspaces native** (optional, C++, in [`native/`](native/)): a Hyprland plugin that draws the
  same overview inside the compositor. It starts moving in the first refresh after the key (the shell
  plugin needs 260–350 ms), the windows in the tiles are the live windows (videos keep playing), and
  blur, titlebars and rounded corners are Hyprland's own. Alt+Up uses it when it is loaded and falls
  back to the shell plugin otherwise. See [Native overview](#native-overview-optional).

## What it does

- **One row of tiles per monitor**, the same list the bar shows: slots 1–5 of that monitor's block,
  any other workspace of the block that exists, then guests from other blocks.
- **Opens with a zoom**: the workspace you are on starts at full screen and shrinks into its tile,
  uncovering the others. Leaving, the chosen tile grows back to fill the screen. Nothing flashes in
  between: the overview waits for the window pictures before it shows.
- **Switch**: arrows move the selection across all monitors, <kbd>Alt</kbd>+<kbd>←</kbd>/<kbd>→</kbd> jump to
  the monitor beside, <kbd>Home</kbd>/<kbd>End</kbd> to the first or last tile, <kbd>Enter</kbd> or a click
  switches, <kbd>Esc</kbd> or <kbd>Alt</kbd>+<kbd>↑</kbd> closes. Only the monitor with the selection is in
  colour; the others turn grey.
- **Reorder**: drag a tile onto another tile of the same monitor, or press <kbd>Shift</kbd>+arrows. The two
  workspaces swap their windows, so the workspace moves to that place.
- **Remove**: <kbd>Delete</kbd> removes the selected workspace. Its windows join the one before it, and the
  later workspaces move back a place.
- **Per-workspace wallpapers**: if `~/.config/omarchy/workspace-backgrounds.json` gives a workspace its
  own wallpaper (`{ "workspaces": { "<id>": { "path": "…" } } }`), its tile shows it, and the wallpaper
  moves with the workspace when you reorder or remove.
- **Desktop widgets**: with [Omasense](https://github.com/bfcavaco/Omasense) 1.2.12 or later, the tiles
  also show its cards. From 1.2.14 Omasense hands the picture over in memory, so opening never holds up
  the shell while it saves one.
- Follows the Omarchy theme and language (English and Portuguese).

## Install

```bash
omarchy plugin add https://github.com/bfcavaco/omaspaces.git --enable
```

Bind it in `~/.config/hypr/bindings.lua`:

```lua
o.bind("ALT + UP", "Workspace overview", function()
  hl.dispatch(hl.dsp.global("bfcavaco-omaspaces:toggle"))
end, { dont_inhibit = true })
```

Optional: blur the desktop behind it, in `~/.config/hypr/looknfeel.lua`. The `ignore_alpha` matters: the
overview maps almost transparent while it prepares the opening zoom, and the blur must not show
until its dark background is drawn.

```lua
hl.layer_rule({
  match = { namespace = "^bfcavaco-omaspaces$" },
  blur = true,
  ignore_alpha = 0.5,
  no_anim = true,
  animation = "none",
})
```

## Native overview (optional)

Omaspaces native draws the overview inside Hyprland, during its normal render pass, instead of in a
shell window. What that changes:

| | shell plugin (QML) | native |
|---|---|---|
| key to the first zoom frame | 260–350 ms (it maps a window and waits for window pictures) | the first refresh after the key (about 17–20 ms at 60 Hz) |
| windows in the tiles | screen captures; videos freeze or run at about 13 fps | the live windows; videos and hidden workspaces keep running at 60 fps |
| blur, titlebars, borders | redrawn to look like Hyprland's | Hyprland's own |
| quick double Alt+Up | could leave a frame behind | the zoom is a function of time since the key, so it just reverses |
| switching, reordering | yes | yes |
| removing a workspace (<kbd>Delete</kbd>) | yes | not yet: use the shell plugin (<kbd>Alt</kbd>+<kbd>Shift</kbd>+<kbd>↑</kbd> below) |

**Experimental.** A compositor plugin runs inside Hyprland: a bug there can take the whole session down.
It is written against **Hyprland 0.57.2**'s internals, so another Hyprland version may need an update
of the plugin before it builds; it never loads into a Hyprland other than the one it was built for. It
has been tested on one machine (Asahi Linux, aarch64, three 2560×1440 monitors).

### Requirements

The shell plugin installed as above, and:

```bash
sudo pacman -S --needed base-devel sway jq grim python
```

`base-devel` builds the plugin against the headers that ship with the `hyprland` package. `sway`, `jq`,
`grim` and `python` run the smoke test: before a new build is loaded into your session, `load.sh` starts
it in a hidden nested Hyprland and checks it there.

### Load it at login

In `~/.config/hypr/autostart.lua`:

```lua
o.exec_on_start(os.getenv("HOME") .. "/.config/omarchy/plugins/bfcavaco.omaspaces/native/load.sh")
```

`load.sh` builds the plugin when its sources or Hyprland changed, runs the smoke test once per build, and
then loads it. It refuses (with a notification, leaving Alt+Up on the shell plugin) when Hyprland was
updated but not restarted, when the build failed the smoke test, or when the same build crashed the
previous session. Its log is `~/.local/state/omaspaces/load.log`.

### Bind Alt+Up to both

Replace the Alt+Up bind above with this one in `~/.config/hypr/bindings.lua`. It asks the native overview
first and hands the key to the shell plugin when the native one is not loaded or declines (while the
screen is locked, for example). Hyprland runs this bind again when the key is released; the first lines
send that release to the shell plugin, so a press that closed the shell overview does not open the
native one.

```lua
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

-- The shell overview, for removing workspaces (Delete).
o.bind("ALT + SHIFT + UP", "Workspace overview (shell)", function()
  hl.dispatch(hl.dsp.global("bfcavaco-omaspaces:toggle"))
end, { dont_inhibit = true })
```

### Turn it off

```bash
~/.config/omarchy/plugins/bfcavaco.omaspaces/native/unload.sh
```

That unloads it at once; Alt+Up goes back to the shell plugin. To keep it from loading at the next login
too, `touch ~/.local/state/omaspaces/native-disabled` (remove the file to turn it back on).

`hyprctl omaspaces state` shows whether it is loaded and which build. The design, the tests and the
measurements are in [`native/`](native/).

## IPC

```bash
omarchy-shell bfcavaco.omaspaces toggle|open|close|left|right|up|down|commit|shift|removeSelected|dump
```

## Notes

- It expects Omarchy's default monitor workspaces: each monitor owns a block of ten
  (`default/hypr/monitor-workspaces.lua`).
- Window pictures come from Hyprland's toplevel export (live while the overview is up).
- Tested on a Mac Studio M2 Max running Asahi Linux, with three 2560×1440 monitors.

MIT licence.
