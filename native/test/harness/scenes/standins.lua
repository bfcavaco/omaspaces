-- Stand-ins for the user's bind shapes (design §11.1 and T6; nested instance only). Each one
-- appends its name to <instance>/state/standins.log, so a test can see which ones fired. A scene
-- script appends this file to its own Lua (scene-live.sh) or a test gives it with HARNESS_EXTRA.
-- HARNESS_SWITCH_WS (a global set before this file, default "13") is the workspace that
-- CTRL + ALT + 2 really switches to, like the user's per-monitor workspace binds.
local SH = os.getenv("HARNESS_DIR")
local function standin(name)
  return function()
    local f = io.open(SH .. "/state/standins.log", "a")
    if f then
      f:write(name .. "\n")
      f:close()
    end
  end
end

hl.bind("CTRL + ALT + code:11", function()
  standin("ctrl-alt-code11")()
  hl.dispatch(hl.dsp.focus({ workspace = tonumber(HARNESS_SWITCH_WS or "13") }))
end, { dont_inhibit = true })
hl.bind("CTRL + ALT + code:87", standin("ctrl-alt-kp1"), { dont_inhibit = true })
hl.bind("CTRL + ALT + LEFT", standin("ctrl-alt-left"), { dont_inhibit = true })
hl.bind("CTRL + ALT + RIGHT", standin("ctrl-alt-right"), { dont_inhibit = true })
hl.bind("CTRL + ALT + SHIFT + LEFT", standin("ctrl-alt-shift-left"), { dont_inhibit = true })
hl.bind("CTRL + ALT + SHIFT + RIGHT", standin("ctrl-alt-shift-right"), { dont_inhibit = true })
hl.bind("CTRL + ALT + S", standin("ctrl-alt-s"))
hl.bind("ALT + SHIFT + S", standin("alt-shift-s"), { dont_inhibit = true })
hl.bind("CTRL + SPACE", standin("ctrl-space"))
hl.bind("ALT + TAB", standin("alt-tab"))
hl.bind("ALT + Home", standin("alt-home-locked"), { locked = true, dont_inhibit = true })
hl.bind("ALT + End", standin("alt-end-locked"), { locked = true, dont_inhibit = true })
hl.bind("CTRL + ALT + M", standin("ctrl-alt-m"))
hl.bind("CTRL + ALT + SPACE", standin("ctrl-alt-space"))
hl.bind("CTRL + ALT + TAB", standin("ctrl-alt-tab"))
hl.bind("SUPER + 5", standin("super-5"))
hl.bind("XF86AudioRaiseVolume", standin("volume-up"), { locked = true })
-- Superwhisper's Escape: non-consuming, so the key also goes on (to the overview while open).
hl.bind("Escape", standin("escape-nonconsuming"), { non_consuming = true })
-- The Alt-release bind of bfcavaco.alttab: release, transparent, ignore_mods, non_consuming.
for _, key in ipairs({ "Alt_L", "Alt_R" }) do
  hl.bind(key, standin("alt-release-" .. key), { release = true, transparent = true, ignore_mods = true, non_consuming = true })
end
