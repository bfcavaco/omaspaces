-- Minimal config for the NESTED test Hyprland (never used by the live session).
-- start.sh copies it into the harness instance dir and starts
-- Hyprland --config <instance>/conf/hyprland.lua; HARNESS_DIR is that
-- instance dir. Nothing from ~/.config or Omarchy is loaded here on purpose.

local H = os.getenv("HARNESS_DIR")
assert(H and H ~= "", "HARNESS_DIR is not set: start this config only through the harness start.sh")

---------------------------------------------------------------------------
-- Outputs. WAYLAND-1 is this Hyprland's window inside the headless sway host:
-- keep it disabled, it only exists so aquamarine gets a GPU render node.
-- start.sh creates headless outputs NESTED-1..N (hyprctl output create
-- headless NESTED-n) laid out like the real desk: 2560x1440 side by side.
---------------------------------------------------------------------------
hl.monitor({ output = "WAYLAND-1", disabled = true })
hl.monitor({ output = "NESTED-1", mode = "2560x1440@59.951", position = "0x0", scale = 1 })
hl.monitor({ output = "NESTED-2", mode = "2560x1440@59.951", position = "2560x0", scale = 1 })
hl.monitor({ output = "NESTED-3", mode = "2560x1440@59.951", position = "5120x0", scale = 1 })
hl.monitor({ output = "", mode = "preferred", position = "auto", scale = 1 })

-- Per-monitor workspaces, numbered like the real desk (11.., 21.., 31..).
for m = 1, 3 do
  for w = 1, 3 do
    hl.workspace_rule({
      workspace = tostring(m * 10 + w),
      monitor = "NESTED-" .. m,
      default = (w == 1),
      persistent = (w == 1),
    })
  end
end

---------------------------------------------------------------------------
-- Isolation and quiet startup.
---------------------------------------------------------------------------
hl.config({
  xwayland = { enabled = false },
  ecosystem = { no_update_news = true, no_donation_nag = true },
  misc = {
    disable_watchdog_warning = true,
    disable_hyprland_logo = true,
    disable_splash_rendering = true,
    force_default_wallpaper = 0,
    background_color = 0x203040,
    enable_anr_dialog = false,
  },
  debug = { disable_logs = false, enable_stdout_logs = true },
  animations = { enabled = true },
  input = { kb_layout = "us", follow_mouse = 1 },
})

---------------------------------------------------------------------------
-- Test binds. ALT + Up appends a line to state/binds.log, so input
-- injection (wtype) can be verified without anything else happening. When a
-- harness helper sets HARNESS_ALT_UP = "omaspaces" (load-plugin.sh does, with
-- hctl.sh eval, and in conf/extra.lua), the same press also calls the native
-- overview, the way the production bind does: looked up at every press,
-- protected by pcall.
---------------------------------------------------------------------------
local count = 0
local function mark(what)
  count = count + 1
  local f = io.open(H .. "/state/binds.log", "a")
  if f then
    f:write(string.format("%s #%d os.time=%d\n", what, count, os.time()))
    f:close()
  end
end

-- wtype uploads its own keymap with arbitrary keycodes (its first key gets
-- keycode 9, i.e. Escape in "us"). Hyprland matches binds through the GLOBAL
-- layout unless resolve_binds_by_sym is set, so without this rule
-- "wtype -M alt -k Up" arrives as ALT + Escape. Scoped to wtype's virtual
-- keyboard only; real keyboards are unaffected.
hl.device({ name = "hl-virtual-keyboard-wtype", resolve_binds_by_sym = true })

hl.bind("ALT + Up", function()
  mark("ALT+Up")
  if HARNESS_ALT_UP == "omaspaces" then
    local native = hl.plugin and hl.plugin.omaspaces
    local ok, handled = false, false
    if native and native.toggle then ok, handled = pcall(native.toggle) end
    mark(string.format("omaspaces.toggle ok=%s handled=%s", tostring(ok), tostring(handled)))
  end
end)
hl.bind("SUPER + 1", hl.dsp.focus({ workspace = 11 }))
hl.bind("SUPER + 2", hl.dsp.focus({ workspace = 12 }))
hl.bind("SUPER + 3", hl.dsp.focus({ workspace = 13 }))
hl.bind("SUPER + Q", hl.dsp.window.close())

-- Optional per-experiment additions (e.g. binds for a test plugin), without
-- touching this file: conf/extra.lua is loaded last if it exists.
local extra = H .. "/conf/extra.lua"
local fh = io.open(extra, "r")
if fh then
  fh:close()
  dofile(extra)
end
