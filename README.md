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
- **Move to another monitor**: the tiles of all your monitors behave as one row, left to right. Drag a tile
  onto a tile of another monitor and it takes that place; the tiles in between step one place towards where
  it came from, and the one at a monitor's edge slides over to the monitor beside, so every monitor keeps its
  number of tiles. Or press <kbd>Shift</kbd>+<kbd>Alt</kbd>+<kbd>←</kbd>/<kbd>→</kbd> to send the selected
  one to the first place of the monitor to the right, or the last of the one to the left. The workspaces and
  their windows move with their tiles, and so do their wallpapers. An empty desktop moves too, as an empty place.
- **Remove**: <kbd>Delete</kbd> removes the selected workspace: its windows join the one before it and the
  later ones move back a place. It needs [a function in your Hyprland config](#removing-workspaces-with-delete).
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

### Removing workspaces with Delete

<kbd>Delete</kbd> calls the Lua function `omaspaces_remove(monitor_id, workspace_id)` of your config, so it can
share the rules of your own shortcuts; returning `false` refuses. Wallpapers do not follow in this one:

```lua
function omaspaces_remove(mon, id)
  local monitor
  for _, m in ipairs(hl.get_monitors()) do if m.id == mon then monitor = m end end
  if not monitor then return false end
  local block, map = (monitor.active_workspace.id - 1) // 10, {}
  if (id - 1) // 10 ~= block then
    map[id] = block * 10 + 5
  else
    map[id] = math.max(id - 1, block * 10 + 1)
    for k = id + 1, block * 10 + 10 do map[k] = k - 1 end
  end
  local moves = {}
  for _, w in ipairs(hl.get_windows()) do
    local to = w.workspace and map[w.workspace.id]
    if to and to ~= w.workspace.id then moves[#moves + 1] = { w.address, to } end
  end
  for _, m in ipairs(moves) do
    hl.dispatch(hl.dsp.window.move({ workspace = tostring(m[2]), follow = false, window = "address:" .. m[1] }))
  end
  local to = map[monitor.active_workspace.id]
  if to then hl.dispatch(hl.dsp.focus({ workspace = tostring(to) })) end
  return true
end
```

### Workspace keys while the mosaic is open

A workspace bind that switches desktops while the mosaic is open moves the selection to the desktop
shown. Switching to the desktop that is already shown changes nothing in Hyprland and sends no
event, so the plugin cannot see it: call `hl.plugin.omaspaces.follow()` after the switch in your
binds (it does nothing while the mosaic is closed):

```lua
local function go(id)
  return function()
    hl.dispatch(hl.dsp.focus({ workspace = tostring(id) }))
    local omaspaces = hl.plugin and hl.plugin.omaspaces
    if omaspaces and omaspaces.follow then pcall(omaspaces.follow) end
  end
end
hl.bind("SUPER + 2", go(2))
```

### Coming from the shell plugin

Omaspaces used to be a QML plugin for the Omarchy shell (up to version 1.x, in the git history). It is
gone; `omarchy plugin remove bfcavaco.omaspaces` uninstalls it. Delete its <kbd>Alt</kbd>+<kbd>↑</kbd>
bind and `bfcavaco-omaspaces` layer rule too.

## Turn it off

```bash
~/.local/share/omaspaces-src/native/unload.sh
```

That unloads it at once. To keep it from loading at the next login too,
`touch ~/.local/state/omaspaces/native-disabled` (remove the file to turn it back on).

`hyprctl omaspaces state` shows whether it is loaded and which build; `hyprctl omaspaces
toggle|open|close` drives it. The design, the tests and the measurements are in [`native/`](native/).

MIT licence.
