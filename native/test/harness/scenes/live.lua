-- The live-like test scene (scene-live.sh gives it to start.sh, with scenes/standins.lua after
-- it, as HARNESS_EXTRA; nested instance only). It mirrors the user's session where it matters to
-- the overview. The values come from read-only queries of the live session (hyprctl getoption,
-- animations, layers, monitors, workspaces; 2026-12-07) and Omarchy's defaults; nothing else of
-- the user's is copied:
--   * 3 outputs 2560x1440@59.951 side by side (conf/hyprland.lua), the workspaces per monitor of
--     the session: 11-13 on NESTED-1 (HDMI-A-1), 22-26 on NESTED-2 (DP-2), 32-36 on NESTED-3
--     (DP-3, focused), one window each, three of them fullscreen, one floating, one minimized;
--   * dwindle, gaps 5/10, 2 px borders, rounding 6 at power 3, no shadows, blur 12 x 4 (noise
--     0.01, brightness 0.75, vibrancy 0.35, popups), the 300 ms easeOutQuint workspace slide and
--     the other animation speeds, follow_mouse 1, repeat 40/250, focus_on_activate;
--   * the shell's layers as layerclient stand-ins with the session's namespaces and boxes, and
--     its layer rules (blur behind the bar, dock and Omasense cards; no layer animations);
--   * Omarchy's terminal transparency (0.985 active, 0.96 inactive) and titlebars.so.
-- The cursor is invisible (headless outputs draw it into every capture).

hl.config({
  general = {
    gaps_in = 5,
    gaps_out = 10,
    border_size = 2,
    layout = "dwindle",
    resize_on_border = true,
    col = { active_border = "rgba(5e5ce6ff)", inactive_border = "rgba(595959aa)" },
  },
  decoration = {
    rounding = 6,
    rounding_power = 3,
    shadow = { enabled = false },
    blur = {
      enabled = true,
      size = 12,
      passes = 4,
      noise = 0.01,
      contrast = 1.0,
      brightness = 0.75,
      vibrancy = 0.35,
      new_optimizations = true,
      xray = false,
      popups = true,
    },
    -- The session's wobbly windows (moves and resizes only).
    wobble = { enabled = true, intensity = 0.7, stiffness = 480, damping = 11, mass = 0.6 },
  },
  animations = { enabled = true },
  input = { follow_mouse = 1, repeat_rate = 40, repeat_delay = 250 },
  misc = { focus_on_activate = true },
  binds = { drag_center_window = false },
  dwindle = { preserve_split = true, force_split = 2 },
  cursor = { invisible = true, hide_on_key_press = true, warp_on_change_workspace = 1 },
})

-- Curves and animations (hyprctl -j animations on the live session).
hl.curve("easeOutQuint", { type = "bezier", points = { { 0.23, 1 }, { 0.32, 1 } } })
hl.curve("almostLinear", { type = "bezier", points = { { 0.5, 0.5 }, { 0.75, 1.0 } } })
hl.curve("quick", { type = "bezier", points = { { 0.15, 0 }, { 0.1, 1 } } })
hl.curve("linear", { type = "bezier", points = { { 0, 0 }, { 1, 1 } } })
hl.animation({ leaf = "global", enabled = true, speed = 8, bezier = "default" })
hl.animation({ leaf = "border", enabled = true, speed = 4.31, bezier = "easeOutQuint" })
hl.animation({ leaf = "windows", enabled = true, speed = 3.03, bezier = "easeOutQuint" })
hl.animation({ leaf = "windowsIn", enabled = true, speed = 3.28, bezier = "easeOutQuint", style = "popin 87%" })
hl.animation({ leaf = "windowsOut", enabled = true, speed = 1.19, bezier = "linear", style = "popin 87%" })
hl.animation({ leaf = "fadeIn", enabled = true, speed = 1.38, bezier = "almostLinear" })
hl.animation({ leaf = "fadeOut", enabled = true, speed = 1.17, bezier = "almostLinear" })
hl.animation({ leaf = "fade", enabled = true, speed = 2.42, bezier = "quick" })
hl.animation({ leaf = "layers", enabled = true, speed = 3.05, bezier = "easeOutQuint" })
hl.animation({ leaf = "layersIn", enabled = true, speed = 3.2, bezier = "easeOutQuint", style = "fade" })
hl.animation({ leaf = "layersOut", enabled = true, speed = 1.2, bezier = "linear", style = "fade" })
hl.animation({ leaf = "fadeLayersIn", enabled = true, speed = 1.43, bezier = "almostLinear" })
hl.animation({ leaf = "fadeLayersOut", enabled = true, speed = 1.11, bezier = "almostLinear" })
hl.animation({ leaf = "workspaces", enabled = true, speed = 3, bezier = "easeOutQuint", style = "slide" })
hl.animation({ leaf = "specialWorkspaceIn", enabled = true, speed = 3, bezier = "easeOutQuint", style = "slide top" })
hl.animation({ leaf = "specialWorkspaceOut", enabled = true, speed = 2, bezier = "easeOutQuint", style = "slide bottom" })
hl.animation({ leaf = "fadeSwitch", enabled = false })
hl.animation({ leaf = "borderangle", enabled = false })
hl.animation({ leaf = "monitorAdded", enabled = false })

-- Omarchy's per-monitor workspace blocks (11-20, 21-30, 31-40). conf/hyprland.lua makes 21 and
-- 31 persistent defaults; the session has neither, so they are only rules here.
for id = 11, 20 do
  hl.workspace_rule({ workspace = tostring(id), monitor = "NESTED-1" })
end
for id = 21, 30 do
  hl.workspace_rule({ workspace = tostring(id), monitor = "NESTED-2", persistent = false })
end
for id = 31, 40 do
  hl.workspace_rule({ workspace = tostring(id), monitor = "NESTED-3", persistent = false })
end

-- The shell's layers (Omarchy's omarchy-shell.lua, the bar-glassy and dock-glassy toggles, and
-- the user's Omasense and Omaspaces rules).
hl.layer_rule({ match = { namespace = "omarchy-bar" }, no_anim = true, animation = "none" })
hl.layer_rule({ match = { namespace = "^(omarchy-dock|omarchy-notifications)$" }, no_anim = true, animation = "none" })
hl.layer_rule({ match = { namespace = "^(omarchy-background)$" }, no_anim = true, animation = "none" })
hl.layer_rule({ match = { namespace = "^omarchy-bar$" }, blur = true, ignore_alpha = 0.3 })
hl.layer_rule({ match = { namespace = "^omarchy-dock$" }, blur = true, ignore_alpha = 0.3 })
hl.layer_rule({ match = { namespace = "^bfcavaco-omasense$" }, blur = true, ignore_alpha = 0.05, no_anim = true, animation = "none" })
hl.layer_rule({ match = { namespace = "^bfcavaco-omaspaces$" }, blur = true, ignore_alpha = 0.5, no_anim = true, animation = "none" })

-- Windows of the scene (scene-live.sh starts them; browser windows are moved by address).
-- Omarchy's terminal transparency: opacity "0.985 0.96" with blur behind.
hl.window_rule({ name = "live-term-opacity", match = { class = "^live-(term|float|min)" }, opacity = "0.985 0.96" })
hl.window_rule({ name = "live-term-11", match = { class = "^live-term-11$" }, workspace = "11" })
hl.window_rule({ name = "live-mpv-12", match = { class = "^live-mpv-12$" }, workspace = "12", fullscreen = true })
hl.window_rule({ name = "live-float-23", match = { class = "^live-float-23$" }, workspace = "23", float = true, size = { 1040, 733 }, center = true })
hl.window_rule({ name = "live-full-25", match = { class = "^live-full-25$" }, workspace = "25", fullscreen = true })
hl.window_rule({ name = "live-conflog-32", match = { class = "^live-conflog-32$" }, workspace = "32", fullscreen = true })
hl.window_rule({ name = "live-min", match = { class = "^live-min$" }, workspace = "special:minimized" })
-- Stand-ins for the browser windows when the scene runs without a browser (--no-browser).
for _, id in ipairs({ "13", "22", "24", "26", "33", "34", "35", "36" }) do
  hl.window_rule({ name = "live-web-" .. id, match = { class = "^live-web-" .. id .. "$" }, workspace = id })
end

-- Omarchy's titlebars plugin, configured like workspace-modes.lua: a bar on windows that carry
-- the tag (every window of the session carries it).
local TITLEBARS = "/usr/lib/omarchy-hyprland-titlebars/titlebars.so"
local fh = io.open(TITLEBARS, "r")
if fh then
  fh:close()
  hl.plugin.load(TITLEBARS)
end
if hl.plugin.hyprbars then
  hl.config({
    plugin = {
      hyprbars = {
        enabled = true,
        workspace_tag = "omarchy-titlebar",
        bar_height = 30,
        bar_color = "rgb(1a1b26)",
        col = { text = "rgb(c0caf5)" },
        bar_text_font = "monospace",
        bar_text_size = 12,
        bar_title_enabled = true,
        bar_buttons_alignment = "right",
        bar_part_of_window = true,
        bar_precedence_over_border = true,
        bar_padding = 10,
        bar_button_padding = 8,
      },
    },
  })
  hl.window_rule({ name = "live-titlebar-tag", match = { class = ".*" }, tag = "+omarchy-titlebar" })
  -- The close button only logs (to the stand-ins' log), so a test sees a click that reached it.
  hl.plugin.hyprbars.add_button({ bg_color = "rgba(00000000)", fg_color = "rgb(c0caf5)", size = 20, icon = "x", shape = "close",
    action = "echo titlebar-close >> " .. os.getenv("HARNESS_DIR") .. "/state/standins.log" })
end

-- CTRL + ALT + 2 (standins.lua) switches NESTED-3, the focused monitor, to its second workspace.
HARNESS_SWITCH_WS = "32"
