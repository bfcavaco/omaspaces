// Liveness (§7.5, A.5): wake the hidden board workspaces at the key, pump their frame callbacks
// once per refresh, re-assert "not suspended" when Hyprland re-runs updateSuspendedStates, and hand
// suspension back to Hyprland at CLOSED.
//
// Only hidden workspaces of a monitor's own board are pumped, at that monitor's RENDER_POST:
// visible workspaces (a special workspace shown on a monitor included) get their frame events
// from their own output, and a second, unsynchronised source would let clients render at up to
// twice the refresh rate. Nothing is pumped in CLOSING or CLOSED, while locked, or with
// live_hidden = 0.
#pragma once

#include "common.hpp"

OMASPACES_NS {
    struct SLiveState {
        uint64_t                  wakes = 0, pumps = 0, reasserts = 0, laterReasserts = 0; // calls that did something
        uint64_t                  pumpedWorkspaces = 0, pumpedWindows = 0, framedSurfaces = 0, unsuspended = 0;
        uint64_t                  handBacks = 0;
        UP<SEventLoopDoLaterLock> reassertLater; // the second pass of a re-assert (O23)
        bool                      reassertPending = false;
    };

    namespace live {
        // toggle() (open, or a reversal back to OPENING): unsuspend the hidden board windows and
        // send them frame callbacks now, one frame before the first RENDER_POST.
        void wake(Time::steady_tp now);

        // RENDER_POST of mon in OPENING and OPEN, at most once per refresh: frame callbacks for the
        // hidden workspaces of mon's board that live on mon (sendFrameEventsToWorkspace, then
        // setSuspended(false) and frame(now) on every surface of every window, subsurfaces
        // included: Hyprland skips the subsurfaces of windows it did not render).
        void pump(const PHLMONITOR& mon, Time::steady_tp now, bool fromToggle);

        // Bus workspace.active/.specialActive/.moveToMonitor and window.moveToWorkspace, while
        // OPENING or OPEN: setSuspended(false) for the board's hidden windows, at once and again
        // from a tracked doLater (reassertSoon). O23, measured in 0.57.2: these events (and
        // window.active) fire BEFORE the call's updateSuspendedStates, so the synchronous pass finds
        // nothing to do and the deferred pass undoes the suspension. The xdg configure that carries
        // a suspension is itself sent from an idle callback, after ours when ours was queued first.
        void reassert(const char* src);

        // Only the deferred pass, queued now (once until it ran). Called for every key press while
        // OPENING or OPEN, before Hyprland's binds run: a bind that switches workspace also changes
        // the keyboard focus, and the configure of the window losing it is queued before the
        // workspace events fire; a pass queued at the key runs before that configure is sent.
        void reassertSoon(const char* src);

        // CLOSED or CANCELLED (deferred) and unload: Hyprland decides suspension again.
        void handBack();

        // One line for dump().
        std::string describe();
    }
}
