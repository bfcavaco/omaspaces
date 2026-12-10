// Actions (§9.1 table, §9.3, §6.3): moving the selection over the boards, commit, and the switch
// without Hyprland's slide. M3 adds reorder and remove.
#pragma once

#include "common.hpp"
#include "model.hpp"

OMASPACES_NS {
    namespace actions {
        enum class EMove : uint8_t {
            LEFT,      // previous tile, on into the monitor on the left at the row edge
            RIGHT,     // next tile, on into the monitor on the right at the row edge
            UP,        // the row above, within the monitor
            DOWN,      // the row below (the last tile if the row below is short)
            HOME,      // first tile; pressed again, the previous monitor's last tile
            END,       // last tile; pressed again, the next monitor's first tile
            MON_LEFT,  // the monitor on the left, on its active workspace
            MON_RIGHT, // the monitor on the right, on its active workspace
        };

        // Arrows, Tab, Home, End, Alt+Left/Right (Service.qml move, edge, monitorStep). The first
        // move after the pointer hid the selection only shows it again (except Home/End and the
        // monitor steps, which also act).
        void move(EMove m, Time::steady_tp t);

        // §6.3: the selection found again on the current boards, by workspace id, otherwise by its
        // last index (clamped); its monitor gone, the focused monitor's active workspace.
        std::optional<SSelection> resolve(const SSelection& s);

        // Enter, Space: commit the (resolved) selection, shown or not, as QML does.
        void commitSelection();

        // Delete (M3b): remove the selected tile's workspace. Which windows go where is the user's
        // configuration's: the Lua global omaspaces_remove(monitor_id, workspace_id), shared with
        // its other shortcuts, called from a tracked doLater (never inside the key dispatch). The
        // tile before it is selected then, unless the function raised an error or returned false.
        // A hidden selection is only shown; ignored while a tile is dragged or settles.
        void removeSelection(Time::steady_tp t);

        // Make ws the active workspace of monitor mon without Hyprland's slide: focus the monitor
        // and warp the pointer to its centre if it is not focused; changeWorkspace (by name for a
        // workspace that does not exist yet: a workspace rule may then put it on another monitor,
        // as with Hyprland's own dispatcher and QML); warp the slide. True if mon's active
        // workspace changed.
        bool switchTo(MONITORID mon, WsNum ws);

        // Finish any running workspace slide (m_renderOffset, m_alpha) at once.
        void warpRunningSlides();

        // Duration of Hyprland's workspaces animation in ms (the M1 cover of §9.4); 0 when off.
        int wsAnimMs();
    }
}
