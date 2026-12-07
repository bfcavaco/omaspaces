# Omaspaces

Workspace overview for the [Omarchy](https://omarchy.org) shell, like Mission Control:
<kbd>Alt</kbd>+<kbd>↑</kbd> shows, on every monitor, previews of that monitor's workspaces.
Arrows + <kbd>Enter</kbd> or a click switch; <kbd>Delete</kbd> removes the selected workspace (its windows join the one before it, later ones move back a place); <kbd>Esc</kbd> or <kbd>Alt</kbd>+<kbd>↑</kbd> again close.

## Install

```bash
git clone https://github.com/bfcavaco/omaspaces ~/.config/omarchy/plugins/bfcavaco.omaspaces
omarchy plugin enable bfcavaco.omaspaces
```

Hyprland binding (`~/.config/hypr/bindings.lua`):

```lua
o.bind("ALT + UP", "Workspace overview", function()
  hl.dispatch(hl.dsp.global("bfcavaco-omaspaces:toggle"))
end, { dont_inhibit = true })
```

Optional blur behind it (`looknfeel.lua`): a layer rule for namespace `^bfcavaco-omaspaces$`
with `ignore_alpha = 0.5`: the overview maps almost transparent while it prepares the
opening zoom, and the blur must not show until its scrim is drawn.

IPC: `omarchy-shell bfcavaco.omaspaces toggle|open|close|left|right|up|down|commit|shift|removeSelected|dump`.

Per-desktop wallpapers: tiles show the wallpaper chosen for each desktop in
`~/.config/omarchy/workspace-backgrounds.json` (written by the background plugin),
and a desktop's wallpaper moves with it when desktops are reordered or removed.

Desktop widgets: with Omasense (1.2.12 or later) the tiles also show its cards,
which sit on every desktop. On each opening the overview runs
`omarchy-shell bfcavaco.omasense snapshot` and draws the pictures listed in
`$XDG_RUNTIME_DIR/omasense/snapshot.json`.
