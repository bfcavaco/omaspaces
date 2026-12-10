# Omaspaces

A workspace overview for [Omarchy](https://omarchy.org), in the spirit of Mission Control: a Hyprland
plugin that draws inside the compositor. Press <kbd>Alt</kbd>+<kbd>↑</kbd> and every monitor shows its
own workspaces, with each window in place and live.

![Omaspaces on a 2560×1440 monitor](docs/screenshot.png)

![Opening and leaving: the workspace shrinks into its tile, and the chosen one grows back](docs/zoom.gif)

## What it does

- **Tiles on every monitor**, the same list the bar shows: slots 1–5 of that monitor's block, any other
  workspace of the block that exists, then guests from other blocks.
- **Opens with a zoom**: the workspace you are on starts at full screen and shrinks into its tile,
  uncovering the others. It starts moving in the first refresh after the key (about 17–20 ms at 60 Hz).
  Leaving, the chosen tile grows back to fill the screen. A quick double <kbd>Alt</kbd>+<kbd>↑</kbd> just
  reverses it.
- **Live windows**: the tiles draw the windows themselves, so videos keep playing, on hidden workspaces
  too, and blur, titlebars and borders are Hyprland's own.
- **Switch**: arrows move the selection across all monitors, <kbd>Alt</kbd>+<kbd>←</kbd>/<kbd>→</kbd> jump to
  the monitor beside, <kbd>Home</kbd>/<kbd>End</kbd> to the first or last tile, <kbd>Enter</kbd> or a click
  switches, <kbd>Esc</kbd> or <kbd>Alt</kbd>+<kbd>↑</kbd> closes.
- **Reorder**: drag a tile onto another tile of the same monitor, or press <kbd>Shift</kbd>+arrows. The two
  workspaces swap their windows, so the workspace moves to that place.
- **Per-workspace wallpapers**: if `~/.config/omarchy/workspace-backgrounds.json` gives a workspace its
  own wallpaper (`{ "workspaces": { "<id>": { "path": "…" } } }`), its tile shows it.
- Follows the Omarchy theme.

**Experimental.** A compositor plugin runs inside Hyprland: a bug there can take the whole session down.
It is written against **Hyprland 0.57.2**'s internals, so another Hyprland version may need an update
of the plugin before it builds; it never loads into a Hyprland other than the one it was built for. It
has been tested on one machine (a Mac Studio M2 Max on Asahi Linux, aarch64, three 2560×1440 monitors).
It expects Omarchy's default monitor workspaces, where each monitor owns a block of ten
(`default/hypr/monitor-workspaces.lua`).

## Install

```bash
sudo pacman -S --needed base-devel sway jq grim python
git clone https://github.com/bfcavaco/omaspaces.git ~/.local/share/omaspaces-src
```

`base-devel` builds the plugin against the headers that ship with the `hyprland` package. `sway`, `jq`,
`grim` and `python` run the smoke test: before a new build is loaded into your session, `load.sh` starts
it in a hidden nested Hyprland and checks it there.

Load it at login, in `~/.config/hypr/autostart.lua`:

```lua
o.exec_on_start(os.getenv("HOME") .. "/.local/share/omaspaces-src/native/load.sh")
```

`load.sh` builds the plugin when its sources or Hyprland changed, runs the smoke test once per build, and
then loads it. It refuses, with a notification, when Hyprland was updated but not restarted, when the
build failed the smoke test, or when the same build crashed the previous session. Its log is
`~/.local/state/omaspaces/load.log`.

Bind it in `~/.config/hypr/bindings.lua`:

```lua
o.bind("ALT + UP", "Workspace overview", function()
  local omaspaces = hl.plugin and hl.plugin.omaspaces
  if omaspaces and omaspaces.toggle then pcall(omaspaces.toggle) end
end, { dont_inhibit = true })
```

### Coming from the shell plugin

Omaspaces used to be a QML plugin for the Omarchy shell (up to version 1.x, in the git history). It is
gone; `omarchy plugin remove bfcavaco.omaspaces` uninstalls it. Delete its <kbd>Alt</kbd>+<kbd>↑</kbd>
bind and `bfcavaco-omaspaces` layer rule too. Removing a workspace with <kbd>Delete</kbd> went with it.

## Turn it off

```bash
~/.local/share/omaspaces-src/native/unload.sh
```

That unloads it at once. To keep it from loading at the next login too,
`touch ~/.local/state/omaspaces/native-disabled` (remove the file to turn it back on).

`hyprctl omaspaces state` shows whether it is loaded and which build; `hyprctl omaspaces
toggle|open|close` drives it. The design, the tests and the measurements are in [`native/`](native/).

MIT licence.
