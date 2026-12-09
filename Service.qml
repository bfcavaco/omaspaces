import QtQuick
import QtQuick.Effects
import Quickshell
import Quickshell.Io
import Quickshell.Hyprland
import Quickshell.Wayland
import qs.Commons
import qs.Commons as Commons

// Workspace overview, like Mission Control. ALT + UP calls the global shortcut
// bfcavaco-omaspaces:toggle (see ~/.config/hypr/bindings.lua). Every monitor
// shows tiles for its own workspaces (the same list as the bar: slots 1-5 of
// its block, any others that exist, then guests), each a scaled-down picture
// of the workspace with its windows in place. Arrows move a selection across
// all monitors, Home/End jump to the selection's monitor's first/last tile,
// Enter or a click switches, Escape or ALT + UP again closes.
// Dragging a tile onto another tile of the same monitor (or Shift + arrows on
// the selection) swaps the two workspaces' windows, so the workspace moves to
// that position; the screen showing either of them follows its windows.
// Delete removes the selected workspace: its windows join the one before it
// and the later ones move back a place.
Item {
  id: root

  // Injected by omarchy-shell.
  property var shell: null
  property var manifest: null

  Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  readonly property int slots: 10
  // Tiles keep rounded corners and a soft shadow whatever Hyprland's own
  // rounding is (Style.cornerRadius follows it and may be 0).
  readonly property real tileRadius: Math.max(Style.cornerRadius, Style.space(10))
  readonly property int enterMs: 180
  readonly property int exitMs: 120
  // Leaving: the chosen workspace's tile grows to fill its monitor, as if
  // entering it, and so does each other monitor's active one.
  readonly property int enterTileMs: 220
  // Then the overlay goes in one step: by then the grown picture covers the
  // whole screen and matches it. No fade: the blur layer rule blurs whatever
  // shows through a half-transparent overlay and switches off abruptly as it
  // fades, which flashed. For the same reason the scrim stays until then.
  // Hyprland's own workspace animation (slide), read at load: when we switch,
  // the overlay stays until it is over, so it never vanishes mid-slide.
  property int workspaceAnimMs: 300
  // Hyprland's own setting for that animation ({ enabled, speed, bezier,
  // style }), put back after a move switches workspaces without it.
  property var workspacesAnim: null

  Process {
    running: true
    command: ["hyprctl", "-j", "animations"]
    stdout: StdioCollector {
      onStreamFinished: {
        try {
          var data = JSON.parse(text)
          var list = Array.isArray(data) && Array.isArray(data[0]) ? data[0] : []
          for (var i = 0; i < list.length; i++) {
            if (list[i].name !== "workspaces") continue
            root.workspacesAnim = list[i]
            var ms = list[i].enabled ? Number(list[i].speed) * 100 : 0
            if (ms >= 0 && ms <= 2000) root.workspaceAnimMs = Math.round(ms)
          }
        } catch (e) {}
      }
    }
  }

  // Hyprland's cursor:no_warps, read at load: switching another monitor's
  // workspace focuses that monitor, which would drag the pointer along (and
  // the pointer then picks a tile). Warps are off for the switch, then put back.
  property bool noWarps: false

  Process {
    running: true
    command: ["hyprctl", "-j", "getoption", "cursor:no_warps"]
    stdout: StdioCollector {
      onStreamFinished: {
        try { var o = JSON.parse(text); root.noWarps = !!(o.int !== undefined ? o.int : o.bool) } catch (e) {}
      }
    }
  }

  // Whether the overview is up (drives the fade) and whether its surfaces are
  // mapped (stays true while the fade out runs).
  property bool open: false
  property bool mapped: false
  // Opening: first the surfaces map fully transparent (so Hyprland blurs
  // nothing yet: ignore_alpha in the layer rule) while each monitor's active
  // workspace gets its window pictures (preparing, at most prepareMs, and
  // Omasense's snapshot, at most widgetsWaitMs: see below); then
  // that tile, drawn at full screen size so it matches the real desktop,
  // shrinks into its place while the rest comes in (revealing, revealMs).
  property bool preparing: false
  property bool revealing: false
  property bool revealGo: false
  // Window pictures still on their way (opening).
  property int waitingCaptures: 0
  // Off while an opening prepares: switched before the state it guards, so a
  // kept tile jumps to where the opening starts instead of animating there.
  property bool tileAnim: true
  readonly property int prepareMs: 150
  readonly property int revealMs: 300
  // The zoom waits for Omasense's snapshot, asked for on opening (at most
  // widgetsWaitMs), and for the new picture, so the full-screen tile shows the
  // cards as they are. Kept in memory it is there in a frame or two; an older
  // Omasense's PNG snapshot holds up the whole shell for ~150 ms (the encoding
  // runs on the thread every plugin shares), which froze the zoom when it
  // landed in it.
  readonly property int widgetsWaitMs: 400
  property bool waitingWidgets: false
  property int loadingWidgets: 0
  property bool widgetsTimedOut: false
  property bool prepareTimedOut: false
  onWaitingCapturesChanged: Qt.callLater(maybeReveal)
  onWaitingWidgetsChanged: Qt.callLater(maybeReveal)
  onLoadingWidgetsChanged: Qt.callLater(maybeReveal)
  // At least two frames drawn unseen first: textures, layers and mipmaps are
  // made then, not in the first frames of the zoom, which dropped frames.
  property int prepareFrames: 0
  FrameAnimation {
    running: root.preparing && root.open
    onTriggered: { root.prepareFrames++; root.maybeReveal() }
  }
  function maybeReveal() {
    if (!root.preparing || !root.open || root.prepareFrames < 2) return
    if ((root.waitingWidgets || root.loadingWidgets > 0) && !root.widgetsTimedOut) return
    if (root.waitingCaptures > 0 && !root.prepareTimedOut) return
    root.startReveal()
  }
  Timer {
    id: widgetsWaitTimer
    interval: root.widgetsWaitMs
    onTriggered: { root.widgetsTimedOut = true; root.maybeReveal() }
  }
  // What the scrim and the grid follow.
  readonly property bool visibleUp: (open && !preparing) || entering
  // While leaving: which workspace each monitor ends up on, whose tile grows.
  property bool entering: false
  property var targets: ({})

  // { monitorName: [{ id, label, active, windows: [...] }] }
  property var boards: ({})
  // Monitor names, left to right.
  property var monitorOrder: []
  property string focusedMonitorName: ""
  property string selMonitor: ""
  property int selIndex: -1
  // One highlight (the zoom), moved by the arrows and by real pointer
  // movement. It starts on the focused monitor's active workspace.
  property bool selShown: true
  // Bumped on every open, so each window forgets where the pointer was.
  property int openSerial: 0

  // The theme's green marks each monitor's active workspace. Commons.Color does
  // not expose it, so read it from the theme's colors.toml (green, or color2),
  // following theme switches; a plain green if the theme has none.
  property color activeColor: "#5fb85f"

  function parseGreen(raw) {
    var found = ""
    var lines = String(raw || "").split("\n")
    for (var i = 0; i < lines.length && i < 400; i++) {
      var m = lines[i].match(/^\s*(green|color2)\s*=\s*"(#[0-9a-fA-F]{6})"/)
      if (m && (m[1] === "green" || found === "")) found = m[2]
    }
    root.activeColor = found !== "" ? found : "#5fb85f"
  }

  FileView {
    path: Commons.Color.currentThemePath + "/colors.toml"
    watchChanges: true
    onFileChanged: reload()
    onLoaded: root.parseGreen(text())
    onLoadFailed: root.parseGreen("")
  }

  readonly property string wallpaper: Commons.Color.stateHome + "/omarchy/current/background"
  // The file the wallpaper link points to, looked up at load and on every
  // opening. The pictures stay decoded between openings (a 5K wallpaper takes
  // half a second to decode, every time); a new file name is what tells them
  // the wallpaper changed.
  property string wallpaperFile: ""
  readonly property string wallpaperUrl: wallpaperFile !== "" ? "file://" + wallpaperFile : ""

  // Each desktop's own wallpaper, as bfcavaco.background keeps it
  // ({ workspaces: { "<id>": { path, monitor, desktop } } }); a desktop
  // without one shows the general wallpaper.
  readonly property string wsBackgroundsFile: Quickshell.env("HOME") + "/.config/omarchy/workspace-backgrounds.json"
  property var wsBackgrounds: ({})

  FileView {
    id: wsBackgroundsView
    path: root.wsBackgroundsFile
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: {
      try { root.wsBackgrounds = (JSON.parse(String(text() || "{}")) || {}).workspaces || {} }
      catch (e) { root.wsBackgrounds = ({}) }
    }
    onLoadFailed: root.wsBackgrounds = ({})
  }

  // The desktop widgets (Omasense) are on every desktop, so every tile shows
  // them, under the windows. A plugin cannot capture another's layer, so on
  // each opening Omasense is asked for a picture of its cards; it writes
  // snapshot.json once they are ready, and until then the last ones stand in.
  // It keeps them in memory, under image URLs an Image here loads at once
  // (an older Omasense saves PNG files instead). Without Omasense nothing is
  // drawn.
  readonly property string widgetsSnapshotFile: (Quickshell.env("XDG_RUNTIME_DIR") || "/tmp") + "/omasense/snapshot.json"
  // { "<screen>": { url, x, y, w, h } }
  property var widgetShots: ({})
  // Omasense's frosted glass: on unless its settings turn blur off. The
  // look of Hyprland's decoration:blur, read at load.
  property bool widgetsBlur: true
  // decoration:blur:enabled: Hyprland blurs behind see-through windows too.
  property bool hyprBlur: true
  property real glassRadius: 192
  property real glassBrightness: 0.75
  property real glassSaturation: 0.0
  // Hyprland draws each window's border (and rounds it) outside the window;
  // the window pictures don't have it, so the tiles draw it, read at load.
  property int borderSize: 2
  // Omarchy's titlebars (hyprbars, on floating windows): Hyprland draws them
  // above the window, inside its border, read at load.
  property bool barsEnabled: false
  property int barHeight: 30
  property color barColor: "#24283b"
  property color barText: "#a9b1d6"
  function argb(n) { return "#" + ("00000000" + (Number(n) >>> 0).toString(16)).slice(-8) }
  // Floating windows get a titlebar unless Omarchy's rules take it away
  // (default/hypr/workspace-modes.lua): browsers that draw their own header
  // (o.self_framed_apps), picture in picture and two overlays.
  function hasTitlebar(ipc, appId) {
    if (!root.barsEnabled || !ipc.floating || ipc.fullscreen) return false
    var tags = (ipc.tags || []).map(String)
    if (!tags.some(function(t) { return t.indexOf("omarchy-titlebar") === 0 })) return false
    if (tags.some(function(t) { return t.indexOf("pip") === 0 })) return false
    if (/^((google-)?[cC]hrom(e|ium)|[bB]rave-(browser|origin)|[mM]icrosoft-edge|Vivaldi-stable|helium)$/.test(appId)) return false
    if (/^WebcamOverlay-(small|medium|large)$/.test(appId)) return false
    if (appId === "Hermes" && String(ipc.title) === "Hermes HUD") return false
    return true
  }
  property real windowRounding: 6
  property color activeBorder: "#ff5e5ce6"
  property color inactiveBorder: "#aa595959"
  Process {
    running: true
    command: ["sh", "-c", "for o in general:border_size decoration:rounding general:col.active_border general:col.inactive_border plugin:hyprbars:enabled plugin:hyprbars:bar_height plugin:hyprbars:bar_color plugin:hyprbars:col.text; do hyprctl -j getoption $o; echo; done"]
    stdout: StdioCollector {
      onStreamFinished: {
        var objs = String(text).match(/\{[^}]*\}/g) || []
        for (var i = 0; i < objs.length; i++) {
          try {
            var o = JSON.parse(objs[i])
            var first = o.gradient ? String(o.gradient).split(" ")[0] : ""
            if (o.option === "general:border_size") root.borderSize = o.int
            else if (o.option === "decoration:rounding") root.windowRounding = o.int
            else if (o.option === "general:col.active_border" && first.length === 8) root.activeBorder = "#" + first
            else if (o.option === "general:col.inactive_border" && first.length === 8) root.inactiveBorder = "#" + first
            else if (o.option === "plugin:hyprbars:enabled") root.barsEnabled = !!o.bool || o.int === 1
            else if (o.option === "plugin:hyprbars:bar_height") root.barHeight = o.int
            else if (o.option === "plugin:hyprbars:bar_color") root.barColor = root.argb(o.int)
            else if (o.option === "plugin:hyprbars:col.text") root.barText = root.argb(o.int)
          } catch (e) {}
        }
      }
    }
  }
  // The window with the active border: the one Hyprland focuses now, or,
  // while leaving, the one it will focus on the workspace chosen.
  function activeWindowAddress() {
    var list = root.boards[root.selMonitor] || []
    var id = root.entering ? root.targets[root.selMonitor] : 0
    var best = null
    for (var name in root.boards) {
      var b = root.boards[name]
      for (var k = 0; k < b.length; k++) {
        if (id > 0 && b[k].id !== id) continue
        for (var i = 0; i < b[k].windows.length; i++) {
          var w = b[k].windows[i]
          if (!best || w.focus < best.focus) best = w
        }
      }
    }
    return best ? best.address : ""
  }
  readonly property string activeAddress: activeWindowAddress()
  FileView {
    path: Quickshell.env("HOME") + "/.config/omasense/settings.json"
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: {
      try { root.widgetsBlur = (JSON.parse(String(text() || "{}")) || {}).blur !== false }
      catch (e) { root.widgetsBlur = true }
    }
  }
  Process {
    running: true
    command: ["sh", "-c", "for o in size passes brightness vibrancy enabled; do hyprctl -j getoption decoration:blur:$o; echo; done"]
    stdout: StdioCollector {
      onStreamFinished: {
        var parts = String(text).split(/\n\s*\n|\n(?=\{)/)
        var v = {}
        var names = ["size", "passes", "brightness", "vibrancy", "enabled"]
        var objs = String(text).match(/\{[^}]*\}/g) || []
        for (var i = 0; i < objs.length && i < names.length; i++) {
          try { var o = JSON.parse(objs[i]); v[names[i]] = o.int !== undefined ? o.int : o.float } catch (e) {}
        }
        if (v.size > 0 && v.passes > 0) root.glassRadius = v.size * Math.pow(2, v.passes)
        if (v.brightness > 0) root.glassBrightness = v.brightness
        if (v.vibrancy !== undefined) root.glassSaturation = v.vibrancy
        if (v.enabled === 0) { root.widgetsBlur = false; root.hyprBlur = false }
      }
    }
  }

  property real widgetsStamp: 0
  // The file is replaced, not rewritten (a watch would stay on the old one),
  // so it is read again a few times after asking, until a new one is there.
  FileView {
    id: widgetsView
    path: root.widgetsSnapshotFile
    printErrors: false
    property bool once: false
    onLoaded: {
      var shots = ({})
      try {
        var data = JSON.parse(String(text() || "{}")) || {}
        var stamp = Number(data.stamp) || 0
        // Read again and again while waiting: only a new one changes anything.
        if (once && stamp === root.widgetsStamp) return
        once = true
        root.widgetsStamp = stamp
        var panels = data.shown ? (data.panels || {}) : {}
        for (var name in panels) {
          var p = panels[name]
          if (!p || !(p.w > 0) || !(p.h > 0)) continue
          // A picture in memory lives only as long as the Omasense that made
          // it: one from before this plugin loaded may be gone (or, after a
          // shell restart, another picture by the same name).
          var url = p.url && stamp >= root.loadedAt ? String(p.url)
            : p.file ? "file://" + p.file + "?" + data.stamp : ""
          if (url !== "") shots[name] = { url: url, x: p.x, y: p.y, w: p.w, h: p.h }
        }
      } catch (e) {}
      root.widgetShots = shots
      if (root.widgetsStamp !== widgetsPoll.asked) root.waitingWidgets = false
    }
    onLoadFailed: root.widgetShots = ({})
  }

  // Pictures kept in memory: no wait and nothing saved. An older Omasense
  // has only the PNG snapshot, which holds up the whole shell for a moment.
  property bool widgetsInMemory: true
  readonly property real loadedAt: Date.now()
  Process {
    id: widgetsSnapshot
    command: ["omarchy-shell", "bfcavaco.omasense", root.widgetsInMemory ? "snapshotInMemory" : "snapshot"]
    onStarted: { widgetsPoll.asked = root.widgetsStamp; widgetsPoll.tries = 0; widgetsPoll.restart() }
    onExited: (code) => {
      if (code === 0) return
      if (root.widgetsInMemory) {
        root.widgetsInMemory = false
        running = true
        return
      }
      // No Omasense: nothing to wait for.
      root.waitingWidgets = false
    }
  }
  Timer {
    id: widgetsPoll
    property real asked: 0
    property int tries: 0
    interval: 20
    repeat: true
    onTriggered: {
      if (root.widgetsStamp !== asked || ++tries >= 30) { stop(); root.waitingWidgets = false; return }
      widgetsView.reload()
    }
  }

  function wallpaperUrlFor(id) {
    var entry = id > 0 ? root.wsBackgrounds[String(id)] : null
    var path = entry && entry.path ? String(entry.path) : ""
    return path !== "" ? "file://" + path : root.wallpaperUrl
  }

  // The distinct per-desktop wallpapers, kept decoded like the general one.
  readonly property var wsWallpaperUrls: {
    var seen = []
    for (var id in root.wsBackgrounds) {
      var u = root.wallpaperUrlFor(Number(id))
      if (seen.indexOf(u) === -1 && u !== root.wallpaperUrl) seen.push(u)
    }
    return seen
  }

  // A desktop's wallpaper goes with it when desktops move: `pairs` maps a
  // desktop's old id to its new one; `dropped` (0: none) is a desktop that
  // goes away, its wallpaper with it.
  function remapBackgrounds(pairs, dropped) {
    var old = root.wsBackgrounds || {}
    var next = Object.assign({}, old)
    var changed = false
    if (dropped > 0 && next[String(dropped)] !== undefined) { delete next[String(dropped)]; changed = true }
    for (var k in pairs) if (next[k] !== undefined) { delete next[k]; changed = true }
    for (var j in pairs) {
      var entry = old[j]
      if (entry === undefined || Number(j) === Number(dropped)) continue
      var copy = Object.assign({}, entry)
      copy.desktop = root.slotOf(Number(pairs[j]))
      next[String(pairs[j])] = copy
      changed = true
    }
    if (!changed) return
    root.wsBackgrounds = next
    wsBackgroundsView.setText(JSON.stringify({ workspaces: next }, null, 2) + "\n")
  }

  Process {
    id: wallpaperProbe
    running: true
    command: ["readlink", "-f", root.wallpaper]
    stdout: StdioCollector {
      onStreamFinished: {
        var f = String(text || "").trim()
        if (f !== "") root.wallpaperFile = f
      }
    }
  }

  // ------------------------------------------------------------- workspaces

  function slotOf(id) { return (id - 1) % root.slots + 1 }
  function blockOf(id) { return Math.floor((id - 1) / root.slots) }

  function labelFor(id, name) {
    name = String(name || "")
    if (id > 0 && (name === "" || name === String(id))) {
      var slot = root.slotOf(id)
      return slot === root.slots ? "0" : String(slot)
    }
    return name.length > 24 ? name.slice(0, 23) + "…" : name
  }

  // Connector -> block, from the file Omarchy keeps them in, read as the bar
  // reads it (Workspaces.qml).
  property var monitorBlocks: ({})

  function readBlocks(text) {
    var next = {}
    var lines = String(text || "").split("\n")
    for (var i = 0; i < lines.length; i++) {
      var fields = lines[i].split("\t")
      if (fields.length >= 3 && fields[1] !== "") next[fields[1]] = parseInt(fields[0], 10)
    }
    root.monitorBlocks = next
  }

  FileView {
    path: Commons.Color.stateHome + "/omarchy/monitors/workspaces"
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: root.readBlocks(text())
    onLoadFailed: root.readBlocks("")
  }

  // The bar's block for a monitor: Omarchy's record for its connector, else
  // the block of the workspace it shows.
  function blockFor(monitor) {
    var block = monitor ? root.monitorBlocks[monitor.name] : undefined
    if (block !== undefined && !isNaN(block)) return block
    var activeId = monitor && monitor.activeWorkspace ? monitor.activeWorkspace.id : 0
    return activeId > 0 ? root.blockOf(activeId) : 0
  }

  // The monitor's own block (the first five, then any others that exist) and
  // any guests from other blocks, as the bar lists them.
  function workspaceIdsFor(monitor) {
    var name = monitor.name
    var block = root.blockFor(monitor)
    var base = block * root.slots
    var ids = [base + 1, base + 2, base + 3, base + 4, base + 5]
    var guests = []
    var values = Hyprland.workspaces.values
    for (var i = 0; i < values.length; i++) {
      var id = values[i].id
      if (id <= 0) continue
      if (root.blockOf(id) === block) {
        if (ids.indexOf(id) === -1) ids.push(id)
      } else if (values[i].monitor && values[i].monitor.name === name) {
        if (guests.indexOf(id) === -1) guests.push(id)
      }
    }
    ids.sort(function(a, b) { return a - b })
    guests.sort(function(a, b) { return a - b })
    return ids.concat(guests)
  }

  function workspaceName(id) {
    var values = Hyprland.workspaces.values
    for (var i = 0; i < values.length; i++)
      if (values[i].id === id) return values[i].name
    return ""
  }

  function screenFor(name) {
    var screens = Quickshell.screens
    for (var i = 0; i < screens.length; i++)
      if (screens[i].name === name) return screens[i]
    return null
  }

  function normalAddress(address) {
    var a = String(address || "").trim()
    if (a && a.indexOf("0x") !== 0) a = "0x" + a
    return a
  }

  function iconFor(appId) {
    if (!appId) return Quickshell.iconPath("application-x-executable", true)
    var entry = DesktopEntries.heuristicLookup(appId)
    var candidates = []
    if (entry && entry.icon) candidates.push(entry.icon)
    candidates.push(appId, appId.toLowerCase())
    for (var i = 0; i < candidates.length; i++) {
      var p = Quickshell.iconPath(candidates[i], true)
      if (p && p.length > 0) return p
    }
    return Quickshell.iconPath("application-x-executable", true)
  }

  function build() {
    root.focusedMonitorName = Hyprland.focusedMonitor ? Hyprland.focusedMonitor.name : ""

    var boards = {}
    var where = {}  // workspace id -> [monitorName, index]
    var order = []
    var monitors = Hyprland.monitors.values
    for (var m = 0; m < monitors.length; m++) {
      var mon = monitors[m]
      if (!root.screenFor(mon.name)) continue
      var activeId = mon.activeWorkspace ? mon.activeWorkspace.id : 0
      var ids = workspaceIdsFor(mon)
      var list = []
      for (var k = 0; k < ids.length; k++) {
        list.push({ id: ids[k], label: labelFor(ids[k], workspaceName(ids[k])), active: ids[k] === activeId, windows: [] })
        where[ids[k]] = [mon.name, k]
      }
      boards[mon.name] = list
      order.push(mon.name)
    }
    order.sort(function(a, b) {
      var sa = root.screenFor(a), sb = root.screenFor(b)
      return (sa.x - sb.x) || (sa.y - sb.y)
    })

    var toplevels = Hyprland.toplevels.values
    for (var i = 0; i < toplevels.length; i++) {
      var t = toplevels[i]
      var ipc = t.lastIpcObject || {}
      var wsId = t.workspace ? t.workspace.id : (ipc.workspace ? Number(ipc.workspace.id) : 0)
      var spot = where[wsId]
      if (!spot || !ipc.at || !ipc.size) continue
      if (ipc.hidden) continue
      var screen = root.screenFor(spot[0])
      var appId = String((t.wayland && t.wayland.appId) || ipc.class || "")
      boards[spot[0]][spot[1]].windows.push({
        toplevel: t,
        address: normalAddress(t.address),
        x: Number(ipc.at[0]) - screen.x,
        y: Number(ipc.at[1]) - screen.y,
        w: Math.max(1, Number(ipc.size[0])),
        h: Math.max(1, Number(ipc.size[1])),
        // Lower focusHistoryID = more recently focused: draw those last (on top),
        // floating windows above tiled ones.
        z: (ipc.floating ? 1000 : 0) + (ipc.fullscreen ? 2000 : 0) + (500 - Math.min(500, Number(ipc.focusHistoryID) || 0)),
        focus: Number(ipc.focusHistoryID) || 0,
        fullscreen: !!ipc.fullscreen,
        // Omarchy's o.transparent_window(): 0.985 focused, 0.96 not.
        transparent: (ipc.tags || []).some(function(tag) { return String(tag).indexOf("transparent-window") === 0 }),
        bar: hasTitlebar(ipc, String(ipc.class || appId)),
        icon: iconFor(appId)
      })
    }
    for (var name in boards)
      for (var w = 0; w < boards[name].length; w++)
        boards[name][w].windows.sort(function(a, b) { return a.z - b.z })

    // A workspace that did not change keeps its object, and a board that did
    // not change its list: the tiles and their window pictures stay as they
    // are instead of being made again (each new picture starts empty).
    var old = root.boards || {}
    for (var bn in boards) {
      var prev = old[bn]
      if (!prev) continue
      var same = prev.length === boards[bn].length
      for (var q = 0; q < boards[bn].length; q++) {
        if (q < prev.length && boardKey(prev[q]) === boardKey(boards[bn][q])) boards[bn][q] = prev[q]
        else same = false
      }
      if (same) boards[bn] = prev
    }
    root.boards = boards
    root.monitorOrder = order
  }

  function boardKey(ws) {
    var parts = [ws.id, ws.label, ws.active]
    for (var i = 0; i < ws.windows.length; i++) {
      var w = ws.windows[i]
      parts.push([w.address, w.x, w.y, w.w, w.h, w.z].join(","))
    }
    return parts.join("|")
  }

  // ---------------------------------------------------------------- layout

  // Columns, tile size for n workspace tiles on a screen.
  function layoutFor(n, screenWidth, screenHeight) {
    var gap = Style.space(28)
    // No caption under the tiles: the picture says it all.
    var labelH = 0
    var maxW = screenWidth * 0.88
    var maxH = screenHeight * 0.78
    var aspect = screenHeight > 0 ? screenWidth / screenHeight : 16 / 9
    var cols = Math.max(1, Math.min(n, 5))
    var rows = Math.max(1, Math.ceil(n / cols))
    var tileW = Math.min(Style.space(460), (maxW - gap * (cols - 1)) / cols)
    var fitByHeight = ((maxH - gap * (rows - 1)) / rows - labelH) * aspect
    tileW = Math.floor(Math.max(Style.space(140), Math.min(tileW, fitByHeight)))
    return { cols: cols, rows: rows, tileW: tileW, tileH: Math.round(tileW / aspect), label: labelH, gap: gap }
  }

  function colsOn(name) {
    var screen = screenFor(name)
    var n = (root.boards[name] || []).length
    return layoutFor(Math.max(1, n), screen ? screen.width : 2560, screen ? screen.height : 1440).cols
  }

  // ------------------------------------------------------------- behaviour

  function show() {
    Hyprland.refreshToplevels()
    Hyprland.refreshWorkspaces()
    wallpaperProbe.running = true
    // Already asked and not answered yet: that one is not waited for.
    var askWidgets = !widgetsSnapshot.running
    widgetsSnapshot.running = true
    resetTimer.stop()
    root.entering = false
    root.waitingCaptures = 0
    root.tileAnim = false
    root.prepareFrames = 0
    root.prepareTimedOut = false
    root.revealGo = false
    root.revealing = false
    root.preparing = Style.duration(root.revealMs) > 0
    // build() keeps the tiles of the last opening that did not change.
    build()
    var list = root.boards[root.focusedMonitorName] || []
    root.selMonitor = root.focusedMonitorName
    root.selIndex = 0
    for (var i = 0; i < list.length; i++) if (list[i].active) root.selIndex = i
    root.selShown = true
    root.openSerial++
    closeTimer.stop()
    switchTimer.stop()
    root.pendingWorkspace = 0
    root.entering = false
    revealTimer.stop()
    root.targets = ({})
    root.mapped = true
    root.open = true
    // refreshToplevels() answers asynchronously: rebuild once it has.
    rebuildTimer.restart()
    if (root.preparing) {
      root.waitingWidgets = askWidgets
      root.widgetsTimedOut = false
      widgetsWaitTimer.restart()
      prepareTimer.restart()
    }
  }

  function startReveal() {
    if (!root.preparing || !root.open) return
    prepareTimer.stop()
    widgetsWaitTimer.stop()
    root.waitingWidgets = false
    root.tileAnim = true
    // revealing first: the tile at full screen stays the origin throughout.
    root.revealFrames = 0
    root.revealT = 0
    root.revealing = true
    root.preparing = false
  }

  // The shrink advances by frames, not by the clock: the first frames after
  // the surfaces map can take 50-150 ms, and a timed animation jumped ahead
  // over them. A slow frame now holds it for a moment instead. Two frames
  // at full screen first, then shrink.
  property int revealFrames: 0
  property real revealT: 0
  readonly property real revealP: 1 - revealEase(revealT)
  FrameAnimation {
    running: root.revealing
    onTriggered: {
      if (!root.revealGo) {
        if (++root.revealFrames >= 2) root.revealGo = true
        return
      }
      root.revealT = Math.min(1, root.revealT + Math.min(frameTime, 1 / 50) / Math.max(0.001, Style.duration(root.revealMs) / 1000))
      if (root.revealT >= 1) root.endReveal()
    }
  }
  // cubic-bezier(0.3, 0, 0.15, 1): a gentle start, so the first frames show
  // the workspace leaving the full screen instead of jumping from it.
  function revealEase(t) {
    if (t <= 0) return 0
    if (t >= 1) return 1
    var lo = 0, hi = 1, u = t
    for (var i = 0; i < 24; i++) {
      u = (lo + hi) / 2
      var x = 3 * (1 - u) * (1 - u) * u * 0.3 + 3 * (1 - u) * u * u * 0.15 + u * u * u
      if (x < t) lo = u; else hi = u
    }
    return 3 * (1 - u) * u * u + u * u * u
  }

  function endReveal() {
    prepareTimer.stop()
    root.preparing = false
    root.revealing = false
    root.revealGo = false
    root.tileAnim = true
  }

  // Pictures that never come (a window that does not draw) do not hold the
  // opening up for long.
  Timer {
    id: prepareTimer
    interval: root.prepareMs
    onTriggered: { root.prepareTimedOut = true; root.maybeReveal() }
  }


  function rebuild() {
    if (!root.open) return
    // A move under way rebuilds by itself once it has settled.
    if (root.orderDragging || root.orderSettling) { rebuildTimer.restart(); return }
    var sel = selectedWorkspace()
    build()
    var list = root.boards[root.selMonitor] || []
    for (var i = 0; i < list.length; i++)
      if (sel && list[i].id === sel.id) { root.selIndex = i; return }
    root.selIndex = Math.min(root.selIndex, list.length - 1)
  }

  Timer {
    id: rebuildTimer
    interval: 60
    onTriggered: root.rebuild()
  }

  // Hyprland's answer to refreshToplevels(), for each window whose details
  // changed. A resize sends no event, so until then the tiles use the size and
  // place last read, and the pictures came out squashed or stretched. Rebuilt
  // as soon as it lands rather than when the timer above comes round, which
  // during the opening was often mid-zoom; and while it prepares, a window
  // made again gets its own prepareMs to bring its picture.
  Instantiator {
    model: Hyprland.toplevels
    delegate: Connections {
      required property var modelData
      target: modelData
      function onLastIpcObjectChanged() {
        if (!root.open) return
        if (root.preparing) {
          root.prepareTimedOut = false
          prepareTimer.restart()
        }
        Qt.callLater(root.rebuild)
      }
    }
  }

  // Keep the pictures right if windows come, go or move while it is up.
  Connections {
    target: Hyprland
    enabled: root.open
    function onRawEvent(event) {
      var n = event.name
      if (n === "openwindow" || n === "closewindow" || n === "movewindow" || n === "movewindowv2"
          || n === "changefloatingmode" || n === "createworkspace" || n === "destroyworkspace"
          || n === "workspacev2") {
        Hyprland.refreshToplevels()
        rebuildTimer.restart()
      }
    }
  }

  function selectedWorkspace() {
    var list = root.boards[root.selMonitor] || []
    return root.selIndex >= 0 && root.selIndex < list.length ? list[root.selIndex] : null
  }

  // Close, entering workspace `chosenId` on the selection's monitor (0: stay
  // where we are). Every monitor's tile for the workspace it will show grows
  // to fill the screen while the rest fades; the switch happens underneath.
  function hide(chosenId) {
    if (!root.open) return
    // Still preparing: nothing is on screen yet (all of it at opacity 0.003),
    // so closing just lets go, with nothing drawn. Through the grow below, a
    // quick second Alt+Up showed the mosaic, or the tile halfway, for a few
    // frames first. (commit() sets pendingWorkspace after this returns, and
    // closeTimer switches to it.)
    if (root.preparing) {
      prepareTimer.stop()
      widgetsWaitTimer.stop()
      root.waitingWidgets = false
      root.targets = ({})
      root.entering = false
      // open first: with preparing still true nothing turns visible between.
      root.open = false
      root.preparing = false
      closeTimer.interval = 1
      closeTimer.restart()
      return
    }
    endReveal()
    var targets = {}
    for (var name in root.boards) {
      var list = root.boards[name]
      for (var i = 0; i < list.length; i++) if (list[i].active) targets[name] = list[i].id
    }
    if (chosenId > 0) targets[root.selMonitor] = chosenId
    root.targets = targets
    root.switchRetries = 0
    root.entering = Style.duration(root.enterTileMs) > 0
    root.open = false
    if (!root.entering) {
      closeTimer.interval = Math.max(1, Style.duration(root.exitMs) + 20)
      closeTimer.restart()
      return
    }
    // Grow; if the workspace changes, also wait out Hyprland's slide behind
    // the full-screen picture (switch goes out 30 ms in); then unmap.
    var switching = chosenId > 0 && !root.isShown(chosenId)
    revealTimer.interval = Math.max(Style.duration(root.enterTileMs), switching ? 30 + root.workspaceAnimMs + 20 : 0)
    revealTimer.restart()
  }

  // Unmap only once the screen behind is settled: the chosen workspace is
  // really shown (the first switch can be undone when the overlay lets go of
  // the keyboard; then switch again, still hidden) and Hyprland's slide from
  // the last workspace change is over. Otherwise the slide played after.
  property real lastWorkspaceEvent: 0
  property int switchRetries: 0

  Connections {
    target: Hyprland
    enabled: root.mapped
    function onRawEvent(event) {
      var n = event.name
      if (n === "workspace" || n === "workspacev2" || n === "focusedmon" || n === "focusedmonv2")
        root.lastWorkspaceEvent = Date.now()
    }
  }

  Timer {
    id: revealTimer
    onTriggered: {
      if (root.open) return
      var id = root.pendingWorkspace
      if (id > 0 && !root.isShown(id) && root.switchRetries < 3) {
        root.switchRetries++
        root.switchTo(id)
        revealTimer.interval = root.workspaceAnimMs + 60
        revealTimer.restart()
        return
      }
      var since = Date.now() - root.lastWorkspaceEvent
      var settle = root.workspaceAnimMs + 30
      if (since < settle) {
        revealTimer.interval = settle - since
        revealTimer.restart()
        return
      }
      // Tests can hold the grown picture to compare it with the real screen.
      closeTimer.interval = root.testHoldMs > 0 ? root.testHoldMs : 1
      root.testHoldMs = 0
      closeTimer.restart()
    }
  }

  property int testHoldMs: 0

  function toggle() {
    if (root.open) hide(); else show()
  }

  function select(monitorName, index) {
    var list = root.boards[monitorName] || []
    if (index < 0 || index >= list.length) return
    root.selShown = true
    root.selMonitor = monitorName
    root.selIndex = index
  }

  function commit() {
    if (!root.open) return
    var ws = selectedWorkspace()
    var monitorName = root.selMonitor
    hide(ws ? ws.id : 0)
    if (!ws) return
    // The pointer goes along to the monitor chosen, to its centre.
    if (monitorName !== root.focusedMonitorName) {
      var screen = root.screenFor(monitorName)
      if (screen) Hyprland.dispatch("hl.dsp.cursor.move({ x = " + Math.round(screen.x + screen.width / 2)
        + ", y = " + Math.round(screen.y + screen.height / 2) + " })")
    }
    // Switching while the layer still holds the keyboard loses: when it lets
    // go, Hyprland gives focus back to the previous window and with it that
    // window's workspace. So switch once the keyboard is released, and again
    // after the surfaces are unmapped if it did not stick.
    root.pendingWorkspace = ws.id
    switchTimer.restart()
  }

  property int pendingWorkspace: 0

  // ------------------------------------------------------------ reordering

  // A workspace on its way to another position on its monitor: dragged (the
  // tile follows the pointer) or settling (the move is done in Hyprland and
  // the tiles glide to their new places). Meanwhile the others on that
  // monitor step aside: each one between the two positions shifts one place
  // towards the free one. orderTo is where the moving one will land.
  property string orderMonitor: ""
  property int orderFrom: -1
  property int orderTo: -1
  property bool orderDragging: false
  property bool orderSettling: false
  // Set for the one frame in which the pictures are rebuilt in their new
  // order and every tile drops its offset: no animation then.
  property bool snapping: false
  readonly property int shiftMs: 200

  // The place tile `k` of `monitorName` shows up at while a move is under way.
  function slotFor(monitorName, k) {
    if (root.orderFrom < 0 || monitorName !== root.orderMonitor) return k
    var f = root.orderFrom, t = root.orderTo
    if (k === f) return t
    if (f < t && k > f && k <= t) return k - 1
    if (t < f && k >= t && k < f) return k + 1
    return k
  }

  function beginDrag(monitorName, index) {
    settleTimer.stop()
    root.orderMonitor = monitorName
    root.orderFrom = index
    root.orderTo = index
    root.orderDragging = true
    root.orderSettling = false
    root.select(monitorName, index)
  }

  function dragOver(index) {
    if (root.orderDragging && index >= 0) root.orderTo = index
  }

  // Released: move it there, or glide home if it was put back.
  function endDrag() {
    if (!root.orderDragging) return
    root.orderDragging = false
    settle()
  }

  // Move the workspace at `from` on `monitorName` to position `to`: every
  // workspace in between moves one place over. Hyprland can't renumber
  // workspaces, so the windows move instead, silently, each workspace's to
  // the number of its new place. A monitor showing one of them switches with
  // its windows, so the screen still shows the same thing; the focused
  // monitor stays focused.
  function applyOrder(monitorName, from, to) {
    var list = root.boards[monitorName] || []
    if (from < 0 || to < 0 || from >= list.length || to >= list.length || from === to) return
    var mapping = {}
    for (var k = 0; k < list.length; k++) {
      var slot = slotFor(monitorName, k)
      if (slot !== k) mapping[list[k].id] = list[slot].id
    }
    moveWorkspaces(mapping, monitorName)
    remapBackgrounds(mapping, 0)
  }

  // Move every window of each workspace in `mapping` (id -> id) to the
  // workspace it maps to, silently and in one go. A monitor showing one of
  // them switches with its windows; the focused monitor stays focused.
  // Every workspace receiving windows is pinned to `monitorName`: one that
  // does not exist yet would otherwise be created on the focused monitor.
  function moveWorkspaces(mapping, monitorName) {
    var moves = []
    var toplevels = Hyprland.toplevels.values
    for (var i = 0; i < toplevels.length; i++) {
      var t = toplevels[i]
      var ipc = t.lastIpcObject || {}
      var id = t.workspace ? t.workspace.id : (ipc.workspace ? Number(ipc.workspace.id) : 0)
      var address = normalAddress(t.address)
      if (address && mapping[id] !== undefined) moves.push([address, mapping[id]])
    }
    // All of it in one go, with Hyprland's workspace slide off: the screen
    // behind the overview switches to the workspace its windows went to, so
    // it shows exactly what it showed before and nothing visibly moves.
    var lua = ["hl.animation({ leaf = \"workspaces\", enabled = false })"]
    for (var j = 0; j < moves.length; j++)
      lua.push("hl.dispatch(hl.dsp.window.move({ workspace = \"" + moves[j][1] + "\", follow = false, window = \"address:" + moves[j][0] + "\" }))")
    var pinned = {}
    for (var q = 0; q < moves.length; q++) {
      var target = moves[q][1]
      if (pinned[target] || !monitorName) continue
      pinned[target] = true
      lua.push("hl.dispatch(hl.dsp.workspace.move({ workspace = \"" + target + "\", monitor = \"" + monitorName + "\" }))")
    }

    var focused = Hyprland.focusedMonitor
    var focusedActive = focused && focused.activeWorkspace ? focused.activeWorkspace.id : 0
    var monitors = Hyprland.monitors.values
    var refocus = false
    function focusLua(id) { return "hl.dispatch(hl.dsp.focus({ workspace = \"" + id + "\" }))" }
    function monitorLua(name) { return "hl.dispatch(hl.dsp.focus({ monitor = \"" + name + "\" }))" }
    // Switch each monitor showing a moved workspace on that monitor itself:
    // focusing a workspace that does not exist (an empty one) creates it on
    // the focused monitor, and the other monitor would stay where it was.
    lua.push("hl.config({ cursor = { no_warps = true } })")
    for (var m = 0; m < monitors.length; m++) {
      var shown = monitors[m].activeWorkspace ? monitors[m].activeWorkspace.id : 0
      if (mapping[shown] === undefined) continue
      lua.push(monitorLua(monitors[m].name))
      lua.push(focusLua(mapping[shown]))
      if (focused && monitors[m].name !== focused.name) refocus = true
      else focusedActive = mapping[shown]
    }
    if (refocus && focused) {
      lua.push(monitorLua(focused.name))
      if (focusedActive > 0) lua.push(focusLua(focusedActive))
    }
    lua.push("hl.config({ cursor = { no_warps = " + (root.noWarps ? "true" : "false") + " } })")
    silentMove.command = ["hyprctl", "eval", lua.join("; ")]
    silentMove.running = true
  }

  Process {
    id: silentMove
    onExited: {
      Hyprland.refreshToplevels()
      Hyprland.refreshWorkspaces()
      restoreAnim.restart()
    }
  }

  // The slide comes back once the switch has gone through.
  Timer {
    id: restoreAnim
    interval: 120
    onTriggered: {
      var a = root.workspacesAnim
      var lua = a
        ? "hl.animation({ leaf = \"workspaces\", enabled = " + (a.enabled ? "true" : "false") + ", speed = " + Number(a.speed)
          + ", bezier = \"" + String(a.bezier || "default") + "\"" + (a.style ? ", style = \"" + String(a.style) + "\"" : "") + " })"
        : "hl.animation({ leaf = \"workspaces\", enabled = true })"
      restoreProc.command = ["hyprctl", "eval", lua]
      restoreProc.running = true
    }
  }

  Process { id: restoreProc }

  // The tiles glide to their places while Hyprland moves the windows; then,
  // in one frame, the pictures are rebuilt in the new order and the offsets
  // dropped.
  function settle() {
    root.orderSettling = true
    // The selection stays on the moving tile; it moves with it at the end.
    if (root.orderTo !== root.orderFrom) applyOrder(root.orderMonitor, root.orderFrom, root.orderTo)
    settleTimer.interval = Math.max(Style.duration(root.shiftMs), 160) + 60
    settleTimer.restart()
  }

  Timer {
    id: settleTimer
    onTriggered: root.finishOrder()
  }

  // After a move the tiles are rebuilt with their new windows, and each
  // window's picture has to be captured again, which takes a moment. So
  // first every tile of that monitor is photographed where it shows up, and
  // the photo covers the rebuilt tile until the captures are in.
  property var frozen: ({})
  property var freezing: ({})
  property int freezeSerial: 0
  property int freezePending: 0

  function finishOrder() {
    if (root.orderTo === root.orderFrom || !root.open) { applyOrderFinish(); return }
    root.freezing = ({})
    root.freezePending = (root.boards[root.orderMonitor] || []).length
    root.freezeSerial++
    freezeTimeout.restart()
  }

  function frozenReady(monitorName, slot, result) {
    if (monitorName !== root.orderMonitor || root.orderFrom < 0) return
    root.freezing[slot] = result
    if (--root.freezePending <= 0) { freezeTimeout.stop(); applyOrderFinish() }
  }

  Timer {
    id: freezeTimeout
    interval: 150
    onTriggered: root.applyOrderFinish()
  }

  Timer {
    id: thawTimer
    interval: 700
    onTriggered: root.frozen = ({})
  }

  function applyOrderFinish() {
    if (root.orderFrom < 0) return
    freezeTimeout.stop()
    var moved = root.orderTo !== root.orderFrom
    if (moved) {
      var f = {}
      f[root.orderMonitor] = root.freezing
      root.frozen = f
      root.freezing = ({})
      thawTimer.restart()
    }
    root.snapping = true
    var monitorName = root.orderMonitor, to = root.orderTo
    root.orderSettling = false
    if (moved && root.open) build()
    root.orderMonitor = ""
    root.orderFrom = -1
    root.orderTo = -1
    if (moved) root.select(monitorName, to)
    Qt.callLater(function() { root.snapping = false })
  }

  // Delete: remove the selected workspace, as Mission Control removes a
  // desktop. Its windows join the one before it (the one after, for the first
  // tile) and every later workspace of the monitor's block moves back one
  // place to close the gap. A guest (another block's workspace shown here)
  // only hands its windows to the tile before it.
  function remove() {
    if (!root.open || root.orderDragging || root.orderSettling) return
    if (!root.selShown) { root.selShown = true; return }
    var list = root.boards[root.selMonitor] || []
    var idx = root.selIndex
    if (idx < 0 || idx >= list.length || list.length < 2) return
    var removed = list[idx].id
    var mon = Hyprland.monitors.values.filter(function(m) { return m.name === root.selMonitor })[0]
    var block = mon ? root.blockFor(mon) : root.blockOf(removed)
    var mapping = {}
    if (root.blockOf(removed) !== block) {
      mapping[removed] = list[idx - 1].id
    } else {
      mapping[removed] = list[Math.max(idx - 1, 0)].id
      for (var k = idx + 1; k < list.length; k++) {
        if (root.blockOf(list[k].id) !== block) break
        mapping[list[k].id] = list[k - 1].id
      }
    }
    // Nothing to do: the last tile, empty, of a fixed slot.
    var busy = false
    for (var id in mapping) {
      if (Number(id) === mapping[id]) { delete mapping[id]; continue }
      busy = true
    }
    root.selIndex = Math.max(idx - 1, 0)
    if (busy) moveWorkspaces(mapping, root.selMonitor)
    var shifted = {}
    for (var from in mapping) if (Number(from) !== removed) shifted[from] = mapping[from]
    remapBackgrounds(shifted, removed)
    rebuildTimer.restart()
  }

  // Shift + arrows: move the selected workspace one place, within its monitor.
  function shift(dx, dy) {
    if (!root.open || root.orderDragging || root.orderSettling) return
    var list = root.boards[root.selMonitor] || []
    var cols = colsOn(root.selMonitor)
    var to = root.selIndex + (dy !== 0 ? dy * cols : dx)
    if (to < 0 || to >= list.length) return
    root.orderMonitor = root.selMonitor
    root.orderFrom = root.selIndex
    root.orderTo = to
    settle()
  }

  function switchTo(id) {
    if (id > 0) Hyprland.dispatch("hl.dsp.focus({ workspace = \"" + id + "\" })")
  }

  function isShown(id) {
    var monitors = Hyprland.monitors.values
    for (var i = 0; i < monitors.length; i++)
      if (monitors[i].focused && monitors[i].activeWorkspace && monitors[i].activeWorkspace.id === id) return true
    return false
  }

  Timer {
    id: switchTimer
    interval: 30
    onTriggered: root.switchTo(root.pendingWorkspace)
  }

  function activate(monitorName, index) {
    select(monitorName, index)
    commit()
  }

  // Left/Right step through a monitor's tiles and carry on into the next
  // monitor at its edge; Up/Down move a row within the monitor.
  function move(dx, dy) {
    if (!root.open) return
    // The pointer left the tiles: the first arrow brings the highlight back
    // where it was, the next ones move it.
    if (!root.selShown) { root.selShown = true; return }
    var name = root.selMonitor
    var list = root.boards[name] || []
    var cols = colsOn(name)
    var i = root.selIndex
    if (dy !== 0) {
      var j = i + dy * cols
      if (j >= 0 && j < list.length) root.selIndex = j
      else if (dy > 0 && Math.floor(i / cols) < Math.floor((list.length - 1) / cols)) root.selIndex = list.length - 1
      return
    }
    var col = i % cols
    var row = Math.floor(i / cols)
    if (dx > 0 && col < cols - 1 && i + 1 < list.length) { root.selIndex = i + 1; return }
    if (dx < 0 && col > 0) { root.selIndex = i - 1; return }
    // Off the edge: the neighbouring monitor, same row where it has one.
    var at = root.monitorOrder.indexOf(name)
    var next = root.monitorOrder[at + (dx > 0 ? 1 : -1)]
    if (next === undefined) return
    var other = root.boards[next] || []
    if (other.length === 0) return
    var otherCols = colsOn(next)
    var otherRow = Math.min(row, Math.floor((other.length - 1) / otherCols))
    var target = dx > 0 ? otherRow * otherCols : Math.min(other.length - 1, otherRow * otherCols + otherCols - 1)
    root.selMonitor = next
    root.selIndex = target
  }

  // Home/End: the first or last workspace of the monitor the selection is on.
  // The selection goes to the physical monitor on the left (-1) or right (1),
  // onto the workspace that monitor shows; no wrapping.
  function monitorStep(d) {
    if (!root.open) return
    var at = root.monitorOrder.indexOf(root.selMonitor)
    var next = root.monitorOrder[at + d]
    var list = next !== undefined ? (root.boards[next] || []) : []
    if (list.length === 0) return
    var index = 0
    for (var i = 0; i < list.length; i++) if (list[i].active) index = i
    root.selMonitor = next
    root.selIndex = index
    root.selShown = true
  }

  // Pressed again when already there, they go on to the neighbouring monitor,
  // left to right, without wrapping: End to the next one's first workspace,
  // Home to the previous one's last.
  function edge(last) {
    if (!root.open) return
    if (!root.selShown) root.selShown = true
    var list = root.boards[root.selMonitor] || []
    if (list.length === 0) return
    var target = last ? list.length - 1 : 0
    if (root.selIndex !== target) { root.selIndex = target; return }
    var at = root.monitorOrder.indexOf(root.selMonitor)
    var next = root.monitorOrder[at + (last ? 1 : -1)]
    if (next === undefined || (root.boards[next] || []).length === 0) return
    root.selMonitor = next
    root.selIndex = last ? 0 : root.boards[next].length - 1
  }

  Timer {
    id: resetTimer
    interval: 100
    onTriggered: {
      if (root.mapped) return
      root.entering = false
      root.endReveal()
      root.targets = ({})
    }
  }

  Timer {
    id: closeTimer
    onTriggered: {
      if (root.open) return
      // Hide first; the grown picture keeps its state until the surfaces
      // are gone (reset in the same frame, it was drawn shrinking once).
      root.mapped = false
      resetTimer.restart()
      var id = root.pendingWorkspace
      root.pendingWorkspace = 0
      if (id > 0) Qt.callLater(function() { if (!root.isShown(id)) root.switchTo(id) })
    }
  }

  GlobalShortcut {
    appid: "bfcavaco-omaspaces"
    name: "toggle"
    description: "Workspace overview: open or close"
    onPressed: root.toggle()
  }

  // For scripts and tests: omarchy-shell bfcavaco.omaspaces toggle
  IpcHandler {
    target: "bfcavaco.omaspaces"
    function toggle(): void { root.toggle() }
    function open(): void { if (!root.open) root.show() }
    function close(): void { root.hide() }
    function left(): void { root.move(-1, 0) }
    function right(): void { root.move(1, 0) }
    function up(): void { root.move(0, -1) }
    function down(): void { root.move(0, 1) }
    function home(): void { root.edge(false) }
    function end(): void { root.edge(true) }
    function commit(): void { root.commit() }
    // Move the selected workspace one place (dx, dy in tiles), as Shift + arrows.
    function shift(dx: int, dy: int): void { root.shift(dx, dy) }
    // Remove the selected workspace, as Delete.
    function removeSelected(): void { root.remove() }
    // Tests: keep the next leave's grown picture up for ms (max 5000).
    function testHold(ms: int): void { root.testHoldMs = Math.max(0, Math.min(5000, ms)) }
    function dump(): string {
      var out = { open: root.open, workspaceAnimMs: root.workspaceAnimMs, focused: root.focusedMonitorName, order: root.monitorOrder,
        selected: [root.selMonitor, root.selIndex, root.selShown, root.selectedWorkspace() ? root.selectedWorkspace().id : 0], boards: {} }
      for (var name in root.boards)
        out.boards[name] = root.boards[name].map(function(w) { return [w.id, w.active, w.windows.length] })
      return JSON.stringify(out)
    }
  }

  // ----------------------------------------------------------------- views

  Variants {
    model: Quickshell.screens

    PanelWindow {
      id: win
      required property var modelData
      screen: modelData

      // Read once here: nested delegates shadow modelData.
      readonly property string screenName: modelData ? modelData.name : ""
      readonly property real screenWidth: modelData ? modelData.width : 0
      readonly property real screenHeight: modelData ? modelData.height : 0
      readonly property bool hasKeyboard: root.open && screenName === root.focusedMonitorName

      // Kept while hidden: opening reuses the tiles instead of making them again.
      readonly property var board: root.boards[screenName] || []
      readonly property var grid: root.layoutFor(Math.max(1, board.length), screenWidth, screenHeight)
      // Where the pointer last was in this window (window coordinates; they
      // don't move when a tile zooms), for this opening.
      property int ptrSerial: -1
      property real ptrX: 0
      property real ptrY: 0

      readonly property real thumbScale: screenWidth > 0 ? grid.tileW / screenWidth : 0.1
      // The tile height is rounded, so vertical positions get their own scale;
      // grown to full screen, windows then land exactly where the real ones are.
      readonly property real thumbScaleY: screenHeight > 0 ? grid.tileH / screenHeight : 0.1

      visible: root.mapped
      color: "transparent"
      anchors { top: true; left: true; bottom: true; right: true }
      exclusionMode: ExclusionMode.Ignore
      WlrLayershell.layer: WlrLayer.Overlay
      WlrLayershell.namespace: "bfcavaco-omaspaces"
      WlrLayershell.keyboardFocus: hasKeyboard ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None

      // Dark enough for the labels to read over any app; Hyprland blurs what
      // is behind it (layer rule in ~/.config/hypr/looknfeel.lua).
      Rectangle {
        anchors.fill: parent
        color: Util.alpha(Commons.Color.background, 0.72)
        // Opening it is there at once: the tile at full screen covers it and
        // uncovers it as it shrinks (and the blur's ignore_alpha needs it
        // opaque enough from the first frame, or the blur would pop in).
        opacity: root.visibleUp ? 1 : 0
        Behavior on opacity { enabled: !root.open; NumberAnimation { duration: Style.duration(root.exitMs); easing.type: Easing.OutCubic } }
      }

      // Swallow clicks on the background; the overview stays up.
      MouseArea { anchors.fill: parent }

      // The wallpaper at full screen size, decoded in the background once,
      // at load, and kept. Not drawn itself: the tile that grows to fill the
      // screen shows it (through a ShaderEffectSource), so it ends up as sharp
      // as the real desktop instead of a stretched thumbnail.
      Image {
        id: fullWallpaper
        width: win.screenWidth
        height: win.screenHeight
        // The wallpaper of the desktop this monitor will most likely enter:
        // the target while leaving, else the selection here, else the one
        // it shows.
        readonly property int likelyId: {
          if (root.entering && root.targets[win.screenName] > 0) return root.targets[win.screenName]
          var list = root.boards[win.screenName] || []
          if (root.selMonitor === win.screenName && list[root.selIndex]) return list[root.selIndex].id
          for (var i = 0; i < list.length; i++) if (list[i].active) return list[i].id
          return 0
        }
        source: root.wallpaperUrlFor(likelyId)
        sourceSize: Qt.size(win.screenWidth, win.screenHeight)
        fillMode: Image.PreserveAspectCrop
        asynchronous: true
        smooth: true
        visible: false
      }

      // The tiles' wallpaper, at one fixed size, also decoded once and kept:
      // holding it here keeps it in Qt's image cache, so every tile's picture
      // (same file, same size) is there the moment the tile is made.
      readonly property size thumbWallpaperSize: Qt.size(Math.round(screenWidth / 2), Math.round(screenHeight / 2))
      Image {
        source: root.wallpaperUrl
        sourceSize: win.thumbWallpaperSize
        asynchronous: true
        visible: false
      }
      Repeater {
        model: root.wsWallpaperUrls
        Image {
          required property var modelData
          source: modelData
          sourceSize: win.thumbWallpaperSize
          asynchronous: true
          visible: false
        }
      }

      Item {
        anchors.fill: parent
        focus: win.hasKeyboard

        Keys.priority: Keys.BeforeItem
        Keys.onPressed: function(event) {
          var key = Util.readingKey(event)
          if (event.key === Qt.Key_Escape) { root.hide(); event.accepted = true }
          else if (event.key === Qt.Key_Up && (event.modifiers & Qt.AltModifier)) { root.hide(); event.accepted = true }
          // Alt + left/right: to the monitor beside, on the workspace it shows.
          else if ((event.modifiers & Qt.AltModifier) && (key === Qt.Key_Left || key === Qt.Key_Right)) {
            root.monitorStep(key === Qt.Key_Left ? -1 : 1)
            event.accepted = true
          }
          else if (event.modifiers & Qt.ShiftModifier && (key === Qt.Key_Left || key === Qt.Key_Right
                   || event.key === Qt.Key_Up || event.key === Qt.Key_Down)) {
            if (key === Qt.Key_Left) root.shift(-1, 0)
            else if (key === Qt.Key_Right) root.shift(1, 0)
            else root.shift(0, event.key === Qt.Key_Up ? -1 : 1)
            event.accepted = true
          }
          else if (key === Qt.Key_Left) { root.move(-1, 0); event.accepted = true }
          else if (key === Qt.Key_Right) { root.move(1, 0); event.accepted = true }
          else if (event.key === Qt.Key_Up) { root.move(0, -1); event.accepted = true }
          else if (event.key === Qt.Key_Down) { root.move(0, 1); event.accepted = true }
          else if (event.key === Qt.Key_Delete) { root.remove(); event.accepted = true }
          else if (event.key === Qt.Key_Home) { root.edge(false); event.accepted = true }
          else if (event.key === Qt.Key_End) { root.edge(true); event.accepted = true }
          else if (event.key === Qt.Key_Tab) { root.move(1, 0); event.accepted = true }
          else if (event.key === Qt.Key_Backtab) { root.move(-1, 0); event.accepted = true }
          else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter || event.key === Qt.Key_Space) { root.commit(); event.accepted = true }
        }
      }

      Grid {
        id: tiles
        anchors.centerIn: parent
        columns: win.grid.cols
        columnSpacing: win.grid.gap
        rowSpacing: win.grid.gap
        layoutDirection: Commons.I18n.rightToLeft ? Qt.RightToLeft : Qt.LeftToRight

        // Opening, the grid is there at once (the growing tile must be whole
        // from the first frame); the tiles come in one by one (see below).
        // While preparing everything is drawn, just not seen (and below the
        // blur's ignore_alpha): the first visible frame then has its layers,
        // shadows and pictures ready instead of building them all at once.
        opacity: root.preparing ? 0.003 : (root.visibleUp ? 1 : 0)
        scale: root.open || root.entering ? 1 : 0.96
        Behavior on opacity { enabled: !root.open; NumberAnimation { duration: Style.duration(root.open ? root.enterMs : root.exitMs); easing.type: Easing.OutCubic } }
        Behavior on scale {
          enabled: !root.open
          NumberAnimation { duration: Style.duration(root.exitMs); easing.type: Easing.Bezier; easing.bezierCurve: Style.easeOut }
        }

        Repeater {
          model: win.board.length

          Item {
            id: tile
            required property int index
            readonly property var ws: win.board[index] || null
            readonly property bool isSelected: root.selMonitor === win.screenName && root.selIndex === index
            readonly property bool isActive: !!ws && ws.active
            // The one highlight: the selection, once shown.
            readonly property bool highlighted: isSelected && root.selShown

            width: win.grid.tileW
            height: win.grid.tileH + win.grid.label

            // The selected tile zooms in a little, from its centre: that alone
            // marks it. A short ease-out that just passes the target and comes
            // back (OutBack) gives the spring; measured, it reaches the zoom in
            // ~50 ms and settles at 130 ms. A SpringAnimation kept wobbling for
            // ~450 ms, which read as a slow system. Off when animations are off.
            // Not the active workspace: its green frame marks it, and opening it
            // jumped up just after shrinking into place.
            readonly property bool zoomed: highlighted && !isActive && !root.entering && !isOrigin
            // Leaving: this monitor's target grows to fill the screen (enterP
            // 0 -> 1), everything else on it fades out.
            readonly property bool isTarget: root.entering && !!ws && root.targets[win.screenName] === ws.id
            // Opening: the workspace this monitor shows starts at full screen
            // (enterP 1) and shrinks into its place, the others come in.
            readonly property bool isOrigin: (root.preparing || root.revealing) && isActive
            // The monitor with the selection is in colour, the others in grey;
            // a tile growing to full screen (or shrinking from it) keeps its colour
            // until it is in place.
            property real saturation: root.selMonitor === win.screenName || root.entering || isOrigin ? 0 : -1
            Behavior on saturation { enabled: root.tileAnim; NumberAnimation { duration: Style.duration(220); easing.type: Easing.OutCubic } }
            // Drawn at full size, for a sharp picture.
            readonly property bool big: isTarget || isOrigin
            // Opening, the origin follows root.revealP frame by frame.
            property real enterP: isTarget ? 1 : (isOrigin ? root.revealP : 0)
            Behavior on enterP {
              // Tiles are kept from the last opening: preparing, the one at full
              // screen must start there, not grow to it.
              enabled: root.tileAnim && !tile.isOrigin
              NumberAnimation { duration: Style.duration(root.enterTileMs); easing.type: Easing.Bezier; easing.bezierCurve: Style.easeOut }
            }
            // Opening, the others are already in place behind it: the shrinking
            // tile uncovers them.
            opacity: root.entering && !isTarget ? 0 : 1
            Behavior on opacity { NumberAnimation { duration: Style.duration(root.exitMs); easing.type: Easing.OutCubic } }
            // Moving: the dragged tile follows the pointer, above the others,
            // and the others step aside to free the place it would land in;
            // released, it glides into that place.
            readonly property bool moving: root.orderMonitor === win.screenName && root.orderFrom === index
            readonly property bool dragging: moving && root.orderDragging
            property real dragDX: 0
            property real dragDY: 0
            // Where this tile shows up while a move is under way, relative to
            // its own place in the grid.
            readonly property int slot: root.slotFor(win.screenName, index)
            readonly property real slotDX: ((slot % win.grid.cols) - (index % win.grid.cols)) * (win.grid.tileW + win.grid.gap)
              * (Commons.I18n.rightToLeft ? -1 : 1)
            readonly property real slotDY: (Math.floor(slot / win.grid.cols) - Math.floor(index / win.grid.cols))
              * (win.grid.tileH + win.grid.label + win.grid.gap)
            // Switched off for the frame the pointer takes over the dragged
            // tile, and for the frame every tile drops its offset at once.
            property bool glide: true
            readonly property real offsetX: dragging ? dragDX : slotDX
            readonly property real offsetY: dragging ? dragDY : slotDY
            transform: Translate {
              x: tile.offsetX
              y: tile.offsetY
              Behavior on x { enabled: tile.glide && !root.snapping; NumberAnimation { duration: Style.duration(root.shiftMs); easing.type: Easing.Bezier; easing.bezierCurve: Style.easeOut } }
              Behavior on y { enabled: tile.glide && !root.snapping; NumberAnimation { duration: Style.duration(root.shiftMs); easing.type: Easing.Bezier; easing.bezierCurve: Style.easeOut } }
            }
            z: big ? 10 : (moving ? 20 : (zoomed ? 1 : 0))
            transformOrigin: Item.Center
            scale: dragging ? 0.92 : (zoomed ? 1.09 : 1)
            Behavior on scale {
              // Not when the tiles are rebuilt after a move: the zoom passes
              // from the moved tile to the one now in its place, at the
              // same spot, and must not shrink and grow again.
              enabled: Style.duration(100) > 0 && !root.snapping
              NumberAnimation { duration: Style.duration(130); easing.type: Easing.OutBack; easing.overshoot: 1.4 }
            }

            // A soft shadow under the picture: a rounded shape of the same
            // size, blurred. Gone while leaving, as the picture grows.
            Rectangle {
              width: picture.width
              height: picture.height
              radius: root.tileRadius
              color: "black"
              opacity: root.entering || tile.isOrigin ? 0 : 1
              Behavior on opacity { NumberAnimation { duration: Style.duration(root.open ? 160 : root.exitMs); easing.type: Easing.OutCubic } }
              layer.enabled: true
              layer.effect: MultiEffect {
                shadowEnabled: true
                shadowColor: "black"
                shadowBlur: 1.0
                blurMax: 48
                shadowOpacity: 0.45
                shadowVerticalOffset: Style.space(8)
                autoPaddingEnabled: true
              }
            }

            // The shape the picture is cut to.
            Item {
              id: pictureMask
              width: picture.width
              height: picture.height
              visible: false
              layer.enabled: true
              Rectangle {
                anchors.fill: parent
                radius: root.tileRadius
                color: "black"
              }
            }

            // The workspace, scaled down: wallpaper and its windows in place.
            Rectangle {
              id: picture
              width: win.grid.tileW
              height: win.grid.tileH
              radius: root.tileRadius * (1 - tile.enterP)
              color: Commons.Color.background
              clip: true
              // The layer cuts the corners round (clip alone cuts square);
              // while growing it would render at tile size and blur, so draw
              // directly then.
              layer.enabled: !tile.big
              layer.smooth: true
              layer.effect: MultiEffect {
                // Only the monitor with the selection is in colour.
                saturation: tile.saturation
                maskEnabled: true
                maskSource: pictureMask
                maskThresholdMin: 0.5
                maskSpreadAtMin: 1.0
              }
              // From the tile's place in the window to the whole window (the
              // grid is unscaled while leaving).
              transform: [
                Scale {
                  xScale: 1 + (win.screenWidth / Math.max(1, picture.width) - 1) * tile.enterP
                  yScale: 1 + (win.screenHeight / Math.max(1, picture.height) - 1) * tile.enterP
                },
                Translate {
                  x: -(tiles.x + tile.x) * tile.enterP
                  y: -(tiles.y + tile.y) * tile.enterP
                }
              ]

              Image {
                id: thumbWallpaper
                anchors.fill: parent
                source: root.wallpaperUrlFor(tile.ws ? tile.ws.id : 0)
                sourceSize: win.thumbWallpaperSize
                fillMode: Image.PreserveAspectCrop
                asynchronous: true
                smooth: true
                mipmap: true
                // Decoding the wallpaper takes a moment: fade it in when ready.
                opacity: status === Image.Ready ? (tile.big ? 1 : 0.9) : 0
                Behavior on opacity { NumberAnimation { duration: Style.duration(160); easing.type: Easing.OutCubic } }
              }

              // Just moved: the photo of what this place showed, until the
              // rebuilt tile's windows are captured again.
              Image {
                anchors.fill: parent
                z: 5
                readonly property var shot: { var f = root.frozen[win.screenName]; return f ? f[tile.index] || null : null }
                source: shot ? shot.url : ""
                visible: !!shot
                cache: false
              }

              Connections {
                target: root
                function onFreezeSerialChanged() {
                  if (root.orderMonitor !== win.screenName) return
                  var slot = tile.slot
                  if (!picture.grabToImage(function(result) { root.frozenReady(win.screenName, slot, result) }))
                    root.frozenReady(win.screenName, slot, null)
                }
              }

              // Growing: the full-size wallpaper over the thumbnail one.
              // Live: a frozen copy is taken once, so a tile that grew before
              // (the one that shrank on opening grows again on closing) drew
              // nothing, and the blurred thumbnail showed through. A still
              // wallpaper is not drawn again, so it costs nothing.
              ShaderEffectSource {
                anchors.fill: parent
                visible: tile.big && fullWallpaper.status === Image.Ready
                sourceItem: visible ? fullWallpaper : null
                live: true
                smooth: true
              }

              // The frosted glass Hyprland draws behind the widgets' cards (their
              // layer is blurred, ignore_alpha 0.05): the wallpaper blurred,
              // dimmed and saturated as decoration:blur does, cut to the cards.
              // Without it the picture changed as the real desktop took over.
              Item {
                id: widgetsGlass
                anchors.fill: parent
                visible: widgetsPicture.visible && root.widgetsBlur
                layer.enabled: visible
                layer.smooth: true
                layer.effect: MultiEffect {
                  maskEnabled: true
                  maskSource: widgetsMask
                  maskThresholdMin: 0.05
                  maskSpreadAtMin: 0.0
                }
                MultiEffect {
                  anchors.fill: parent
                  source: thumbWallpaper
                  autoPaddingEnabled: false
                  blurEnabled: true
                  blur: 1.0
                  blurMax: 64
                  // Hyprland's radius (size x 2^passes, in screen pixels) at
                  // this tile's scale.
                  blurMultiplier: Math.max(0, root.glassRadius * win.thumbScale / 64 - 1)
                  saturation: root.glassSaturation
                }
                Rectangle {
                  anchors.fill: parent
                  color: "black"
                  opacity: 1 - root.glassBrightness
                }
              }
              Item {
                id: widgetsMask
                anchors.fill: parent
                visible: false
                layer.enabled: widgetsGlass.visible
                Image {
                  readonly property var shot: widgetsPicture.shot
                  x: widgetsPicture.x
                  y: widgetsPicture.y
                  width: widgetsPicture.width
                  height: widgetsPicture.height
                  source: widgetsPicture.source
                  retainWhileLoading: true
                  asynchronous: true
                  smooth: true
                }
              }

              // The desktop widgets, where they sit on this screen: over the
              // wallpaper (the full-size one too), under the windows.
              Image {
                id: widgetsPicture
                readonly property var shot: root.widgetShots[win.screenName] || null
                // Loading a newer picture it still paints the last one.
                visible: !!shot && (status === Image.Ready || (status === Image.Loading && implicitWidth > 0))
                x: shot ? shot.x * win.thumbScale : 0
                y: shot ? shot.y * win.thumbScaleY : 0
                width: shot ? shot.w * win.thumbScale : 0
                height: shot ? shot.h * win.thumbScaleY : 0
                source: shot ? shot.url : ""
                // A newer picture replaces it without a gap.
                retainWhileLoading: true
                asynchronous: true
                smooth: true
                mipmap: true
                // Opening, the tile at full screen waits for the new one.
                // (counted: what it added, as waiting may read false once the
                // tile is being destroyed)
                readonly property bool waiting: root.preparing && tile.isOrigin && status === Image.Loading
                property bool counted: false
                function count() { if (waiting !== counted) { counted = waiting; root.loadingWidgets += waiting ? 1 : -1 } }
                onWaitingChanged: count()
                Component.onCompleted: count()
                Component.onDestruction: if (counted) root.loadingWidgets--
              }

              // Hyprland also blurs behind every window, which shows through
              // where a window is see-through (a settings sidebar, a terminal):
              // the wallpaper and the widgets blurred, cut to the windows. The
              // window pictures don't have it, and the blur popped in as the
              // real desktop took over.
              Item {
                id: windowsGlass
                anchors.fill: parent
                visible: root.hyprBlur && !!tile.ws && tile.ws.windows.length > 0
                layer.enabled: visible
                layer.smooth: true
                layer.effect: MultiEffect {
                  maskEnabled: true
                  maskSource: windowsMask
                  maskThresholdMin: 0.5
                  maskSpreadAtMin: 1.0
                }
                MultiEffect {
                  anchors.fill: parent
                  source: thumbWallpaper
                  autoPaddingEnabled: false
                  blurEnabled: true
                  blur: 1.0
                  blurMax: 64
                  blurMultiplier: Math.max(0, root.glassRadius * win.thumbScale / 64 - 1)
                  saturation: root.glassSaturation
                }
                MultiEffect {
                  visible: widgetsPicture.visible
                  x: widgetsPicture.x
                  y: widgetsPicture.y
                  width: widgetsPicture.width
                  height: widgetsPicture.height
                  source: widgetsPicture
                  autoPaddingEnabled: false
                  blurEnabled: true
                  blur: 1.0
                  blurMax: 64
                  blurMultiplier: Math.max(0, root.glassRadius * win.thumbScale / 64 - 1)
                  saturation: root.glassSaturation
                }
                Rectangle {
                  anchors.fill: parent
                  color: "black"
                  opacity: 1 - root.glassBrightness
                }
              }
              Item {
                id: windowsMask
                anchors.fill: parent
                visible: false
                layer.enabled: windowsGlass.visible
                Repeater {
                  model: windowsGlass.visible ? tile.ws.windows : []
                  Rectangle {
                    required property var modelData
                    visible: !modelData.fullscreen
                    x: modelData.x * win.thumbScale
                    y: modelData.y * win.thumbScaleY
                    width: modelData.w * win.thumbScale
                    height: modelData.h * win.thumbScaleY
                    radius: root.windowRounding * win.thumbScale
                    antialiasing: true
                  }
                }
              }

              Repeater {
                model: tile.ws ? tile.ws.windows : []

                Item {
                  id: thumb
                  required property var modelData
                  readonly property var w: modelData
                  readonly property var waylandToplevel: w.toplevel ? w.toplevel.wayland : null
                  // Render at (up to) 1600 px wide into a mipmapped layer and
                  // scale that: plain bilinear downscaling of the full capture
                  // aliases (see bfcavaco.alttab).
                  // The tile that grows to fill the screen draws its windows at
                  // their own size instead, so they end up pixel-sharp.
                  readonly property real renderW: tile.big ? w.w : Math.min(1600, w.w)
                  // Opening waits for every window's first picture (at most
                  // prepareMs): one arriving during the zoom dropped frames.
                  // (counted: what it added, as waiting may read false once the
                  // tile is being destroyed)
                  readonly property bool waiting: root.preparing && !!waylandToplevel && !shot.hasContent
                  property bool counted: false
                  function count() { if (waiting !== counted) { counted = waiting; root.waitingCaptures += waiting ? 1 : -1 } }
                  onWaitingChanged: count()
                  Component.onCompleted: count()
                  Component.onDestruction: if (counted) root.waitingCaptures--
                  readonly property real renderH: renderW * w.h / w.w

                  x: w.x * win.thumbScale
                  y: w.y * win.thumbScaleY
                  width: w.w * win.thumbScale
                  height: w.h * win.thumbScaleY

                  // Hyprland's border, outside the window and rounded. Drawn at
                  // the window's own size and scaled with it: a border under a
                  // pixel wide is dropped, and the tile that grows to the screen
                  // must end with it whole.
                  readonly property real barH: w.bar ? root.barHeight : 0
                  Rectangle {
                    visible: root.borderSize > 0 && !thumb.w.fullscreen
                    readonly property real bw: root.borderSize
                    x: -bw * win.thumbScale
                    y: -(bw + thumb.barH) * win.thumbScaleY
                    width: thumb.w.w + bw * 2
                    height: thumb.w.h + thumb.barH + bw * 2
                    transform: Scale { xScale: win.thumbScale; yScale: win.thumbScaleY }
                    radius: root.windowRounding + root.borderSize
                    color: "transparent"
                    antialiasing: true
                    border.width: bw
                    border.color: thumb.w.address === root.activeAddress ? root.activeBorder : root.inactiveBorder
                  }

                  // The titlebar, as omarchy-hyprland-titlebars draws it: the app's
                  // icon on the left, minimize, maximize, tile and close on the
                  // right (20 px buttons, 8 px apart, 10 px from the edge). Drawn
                  // at the window's size and scaled, like the border.
                  Item {
                    visible: thumb.w.bar
                    y: -thumb.barH * win.thumbScaleY
                    width: thumb.w.w
                    height: root.barHeight
                    transform: Scale { xScale: win.thumbScale; yScale: win.thumbScaleY }
                    Rectangle {
                      anchors.fill: parent
                      color: root.barColor
                      topLeftRadius: root.windowRounding
                      topRightRadius: root.windowRounding
                      antialiasing: true
                    }
                    Image {
                      x: 11
                      anchors.verticalCenter: parent.verticalCenter
                      width: 16
                      height: 16
                      sourceSize: Qt.size(64, 64)
                      source: thumb.w.icon
                      fillMode: Image.PreserveAspectFit
                      asynchronous: true
                      smooth: true
                      mipmap: true
                    }
                    Repeater {
                      model: ["close", "tile", "maximize", "minimize"]
                      Item {
                        required property string modelData
                        required property int index
                        readonly property real stroke: 1
                        x: parent.width - 10 - 20 - index * 28 + 4
                        y: Math.floor((root.barHeight - 11) / 2)
                        width: 11
                        height: 11
                        Rectangle {
                          visible: modelData === "minimize"
                          y: Math.floor((parent.height - parent.stroke) / 2)
                          width: parent.width; height: parent.stroke
                          color: root.barText
                        }
                        Rectangle {
                          visible: modelData === "maximize" || modelData === "tile"
                          anchors.fill: parent
                          color: "transparent"
                          border.width: parent.stroke
                          border.color: root.barText
                        }
                        Rectangle {
                          visible: modelData === "tile"
                          x: Math.floor((parent.width - parent.stroke) / 2)
                          width: parent.stroke; height: parent.height
                          color: root.barText
                        }
                        Rectangle {
                          visible: modelData === "tile"
                          x: Math.floor(parent.width / 2)
                          y: Math.floor((parent.height - parent.stroke) / 2)
                          width: parent.width / 2; height: parent.stroke
                          color: root.barText
                        }
                        Repeater {
                          model: modelData === "close" ? [45, -45] : []
                          Rectangle {
                            required property var modelData
                            anchors.centerIn: parent
                            width: 11 * Math.SQRT2
                            height: 1
                            rotation: modelData
                            antialiasing: true
                            color: root.barText
                          }
                        }
                      }
                    }
                  }

                  // The app's icon stands in only for a window whose picture
                  // doesn't come: a capture takes a moment to arrive, and the
                  // icon flashed up in its place every time.
                  property bool captureLate: false
                  Timer { interval: 700; running: true; onTriggered: thumb.captureLate = true }

                  Rectangle {
                    anchors.fill: parent
                    visible: !shot.hasContent && thumb.captureLate
                    radius: Style.space(4)
                    color: Commons.Color.menu.background
                    border.width: 1
                    border.color: Util.alpha(Commons.Color.menu.text, 0.15)

                    Image {
                      anchors.centerIn: parent
                      width: Math.round(Math.min(parent.width, parent.height) * 0.45)
                      height: width
                      sourceSize: Qt.size(width * 2, height * 2)
                      source: thumb.w.icon
                      fillMode: Image.PreserveAspectFit
                      asynchronous: true
                      smooth: true
                    }
                  }

                  // Hyprland's rounded corners, cut at the window's own size
                  // on the tile that grows to the screen (on a small tile they
                  // are under a pixel).
                  readonly property bool rounded: tile.big && root.windowRounding > 0 && !w.fullscreen
                  Item {
                    id: roundMask
                    visible: false
                    width: thumb.renderW
                    height: thumb.renderH
                    layer.enabled: thumb.rounded
                    Rectangle {
                      anchors.fill: parent
                      radius: root.windowRounding * thumb.renderW / thumb.w.w
                      // Under a titlebar the top corners are the bar's.
                      topLeftRadius: thumb.w.bar ? 0 : radius
                      topRightRadius: thumb.w.bar ? 0 : radius
                      antialiasing: true
                    }
                  }
                  Component {
                    id: roundEffect
                    MultiEffect {
                      maskEnabled: true
                      maskSource: roundMask
                      maskThresholdMin: 0.5
                      maskSpreadAtMin: 1.0
                    }
                  }

                  Item {
                    visible: shot.hasContent
                    width: thumb.renderW
                    height: thumb.renderH
                    // The window's own opacity, as Hyprland draws it.
                    opacity: thumb.w.transparent ? (thumb.w.address === root.activeAddress ? 0.985 : 0.96) : 1
                    transform: Scale { xScale: thumb.width / thumb.renderW; yScale: thumb.height / thumb.renderH }
                    layer.enabled: shot.hasContent && (!tile.big || thumb.rounded)
                    layer.mipmap: !tile.big
                    layer.smooth: true
                    layer.effect: thumb.rounded ? roundEffect : null

                    ScreencopyView {
                      id: shot
                      anchors.fill: parent
                      smooth: true
                      captureSource: root.mapped ? thumb.waylandToplevel : null
                      // Still during the opening zoom: new pictures arriving then
                      // dropped frames.
                      live: root.open && !root.preparing && !root.revealing
                      paintCursor: false
                    }
                  }
                }
              }

            }

            // Each monitor's active workspace: a green frame around its picture.
            Rectangle {
              visible: tile.isActive && opacity > 0
              opacity: !root.entering && !tile.isOrigin ? 1 : 0
              Behavior on opacity { enabled: root.open; NumberAnimation { duration: Style.duration(160); easing.type: Easing.OutCubic } }
              x: picture.x - width / 2 + picture.width / 2
              y: picture.y - height / 2 + picture.height / 2
              width: picture.width + border.width * 2
              height: picture.height + border.width * 2
              radius: root.tileRadius + border.width
              color: "transparent"
              border.width: Math.max(3, Style.space(3))
              border.color: root.activeColor
            }

            MouseArea {
              id: hover
              x: picture.x
              y: picture.y
              width: picture.width
              height: tile.height
              hoverEnabled: true
              // An open hand: the tile can be picked up and dragged; closed
              // while it is.
              cursorShape: tile.dragging ? Qt.ClosedHandCursor : Qt.OpenHandCursor

              // Pressed here, in window coordinates; a drag starts once the
              // pointer has gone a little way, and a click is then not a click.
              property real pressX: 0
              property real pressY: 0
              property bool dragged: false

              function tileAt(p) {
                // By the tiles' own grid places, not childAt: the tiles under
                // the pointer have stepped aside, and the dragged one is there.
                var q = tiles.mapFromItem(null, p.x, p.y)
                var kids = tiles.children
                for (var i = 0; i < kids.length; i++) {
                  var c = kids[i]
                  if (c.index === undefined) continue
                  if (q.x >= c.x && q.x < c.x + c.width && q.y >= c.y && q.y < c.y + c.height) return c.index
                }
                return -1
              }

              onPressed: function(mouse) {
                var p = mapToItem(null, mouse.x, mouse.y)
                pressX = p.x
                pressY = p.y
                dragged = false
              }
              onReleased: function(mouse) {
                if (dragged) root.endDrag()
              }
              onCanceled: if (dragged) root.endDrag()
              // Hovering is followed for the whole window (pointerWatch below);
              // this only picks the tile up and drags it.
              onPositionChanged: function(mouse) {
                var p = mapToItem(null, mouse.x, mouse.y)
                if (pressed && !root.entering) {
                  if (!dragged && Math.abs(p.x - pressX) + Math.abs(p.y - pressY) > Style.space(8)) {
                    dragged = true
                    // The pointer takes the tile where it is, without a glide.
                    tile.glide = false
                    tile.dragDX = p.x - pressX
                    tile.dragDY = p.y - pressY
                    root.beginDrag(win.screenName, tile.index)
                    tile.glide = true
                  }
                  if (dragged) {
                    tile.glide = false
                    tile.dragDX = p.x - pressX
                    tile.dragDY = p.y - pressY
                    tile.glide = true
                    root.dragOver(tileAt(p))
                  }
                }
              }
              onClicked: if (!dragged) root.activate(win.screenName, tile.index)
            }
          }
        }
      }

      // The zoom follows the pointer over the whole window: on every real
      // move it goes to the tile under the pointer, or off when the pointer
      // is over none. Watching each tile's own hover missed leaving a tile
      // that came under a resting pointer (after a drop, or at opening), so
      // the zoom stayed until the pointer reached another tile. Only real
      // movement counts: a pointer that just rests somewhere when the
      // overview opens changes nothing, and Qt also reports positions when
      // the tiles zoom under a resting pointer. The selection itself stays,
      // for the arrows to pick up.
      Item {
        id: pointerWatch
        anchors.fill: parent
        z: 100

        // The tile under window point p: the zoomed one by its zoomed size
        // first, since it covers its neighbours' edges, then the others.
        function tileUnder(p) {
          var kids = tiles.children
          var best = -1
          for (var i = 0; i < kids.length; i++) {
            var c = kids[i]
            if (c.index === undefined) continue
            var s = c.scale
            var cx = tiles.x + c.x + c.width / 2, cy = tiles.y + c.y + c.height / 2
            if (Math.abs(p.x - cx) <= c.width * s / 2 && Math.abs(p.y - cy) <= c.height * s / 2) {
              if (s > 1) return c.index
              if (best < 0) best = c.index
            }
          }
          return best
        }

        HoverHandler {
          onPointChanged: {
            if (!hovered || !root.open || root.entering || root.orderDragging || root.orderSettling) return
            var p = point.position
            var moved = win.ptrSerial === root.openSerial
              && (Math.abs(p.x - win.ptrX) > 2 || Math.abs(p.y - win.ptrY) > 2)
            if (win.ptrSerial !== root.openSerial || moved) {
              win.ptrSerial = root.openSerial
              win.ptrX = p.x
              win.ptrY = p.y
            }
            if (!moved) return
            var index = pointerWatch.tileUnder(p)
            if (index >= 0) root.select(win.screenName, index)
            else if (root.selMonitor === win.screenName || root.selShown) root.selShown = false
          }
        }
      }

    }
  }
}
