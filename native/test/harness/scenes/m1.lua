-- The M1 test scene (scene-m1.sh gives it to start.sh as HARNESS_EXTRA; nested instance only).
-- Blur on (translucent windows sample the cached blur), no rounding or window shadows (Omarchy's
-- defaults), invisible cursor (headless outputs draw it into every capture).
hl.config({
  general = { gaps_in = 5, gaps_out = 10, border_size = 2 },
  decoration = {
    rounding = 0,
    shadow = { enabled = false },
    blur = { enabled = true, size = 8, passes = 2 },
  },
  cursor = { invisible = true },
})

hl.window_rule({ name = "scene-mpv", match = { class = "^harness-mpv$" }, workspace = "21" })
hl.window_rule({ name = "scene-foot", match = { class = "^harness-foot$" }, workspace = "11" })
hl.window_rule({ name = "scene-float", match = { class = "^harness-float$" }, workspace = "11", float = true, size = { 900, 500 }, move = { 1500, 860 } })
hl.window_rule({ name = "scene-popsub", match = { class = "^m1-popsub$" }, workspace = "11", float = true, move = { 160, 700 } })
hl.window_rule({ name = "scene-hidden", match = { class = "^harness-hidden$" }, workspace = "12" })
hl.window_rule({ name = "scene-full", match = { class = "^harness-full$" }, workspace = "32", fullscreen = true })

-- Omarchy's titlebars plugin, configured like workspace-modes.lua: a bar on floating windows
-- that carry the tag.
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
  hl.window_rule({ name = "scene-titlebar-tag", match = { class = ".*" }, tag = "+omarchy-titlebar" })
  hl.plugin.hyprbars.add_button({ bg_color = "rgba(00000000)", fg_color = "rgb(c0caf5)", size = 20, icon = "x", shape = "close", action = "true" })
end
