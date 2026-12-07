// Liveness (§7.5, A.5): wake the hidden board workspaces at the key, pump their frame callbacks
// once per refresh, re-assert "not suspended" when Hyprland re-runs updateSuspendedStates, and hand
// suspension back to Hyprland at CLOSED.
//
// STAGE 1: wake, pump and reassert are compiling stubs, already called from the right places
// (toggle, RENDER_POST, the workspace and window bus listeners). Stage 2 fills them.
#pragma once

#include "common.hpp"

OMASPACES_NS {
    struct SLiveState {
        uint64_t wakes = 0, pumps = 0, reasserts = 0; // counters for the log and dump
    };

    namespace live {
        // toggle() (open, or a reversal back to OPENING): unsuspend the hidden board windows and
        // send them frame callbacks now, one frame before the first RENDER_POST.
        void wake(Time::steady_tp now);

        // RENDER_POST of mon, at most once per refresh, not in CLOSING: frame callbacks for the
        // hidden workspaces of mon's board (sendFrameEventsToWorkspace + every subsurface).
        void pump(const PHLMONITOR& mon, Time::steady_tp now, bool fromToggle);

        // Bus workspace.active/.specialActive/.moveToMonitor and window.moveToWorkspace, while
        // OPENING or OPEN: setSuspended(false) for the board's hidden windows in the same call.
        void reassert();

        // CLOSED or CANCELLED (deferred) and unload: Hyprland decides suspension again.
        void handBack();
    }
}
