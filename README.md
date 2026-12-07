# Omaspaces

A workspace overview for the [Omarchy](https://omarchy.org) shell, in the spirit of Mission Control.
Press <kbd>Alt</kbd>+<kbd>↑</kbd> and every monitor shows live previews of its own workspaces, with each window in place.

![Omaspaces on a 2560×1440 monitor](docs/screenshot.png)

![Opening and leaving: the workspace shrinks into its tile, and the chosen one grows back](docs/zoom.gif)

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
