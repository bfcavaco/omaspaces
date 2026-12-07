// Actions (§9.3): commit, switch without slide, monitor focus, pointer warp; M3 reorder/remove.
//
// STAGE 1: switchTo() is a compiling stub (no switch, returns false), already called by
// state::commit(). warpRunningSlides() is implemented (the open warps a running slide).
#pragma once

#include "common.hpp"

OMASPACES_NS {
    namespace actions {
        // Make ws the active workspace of monitor mon without Hyprland's slide: focus the monitor
        // and warp the pointer if needed, changeWorkspace (create it if missing), warp the slide.
        // True if the active workspace changed.
        bool switchTo(MONITORID mon, WsNum ws);

        // Finish any running workspace slide (m_renderOffset, m_alpha) at once.
        void warpRunningSlides();

        // Duration of Hyprland's workspaces animation in ms (the cover of §9.4).
        int wsAnimMs();
    }
}
