#include "live.hpp"
#include "state.hpp"
#include "guard.hpp"

OMASPACES_NS {
    namespace live {
        void wake(Time::steady_tp now) {
            // STAGE 2 (A.5): for every monitor, pump(mon, now, true): unsuspend the hidden board
            // windows and send their surfaces frame callbacks now.
            (void)now;
            ++g->live.wakes;
        }

        void pump(const PHLMONITOR& mon, Time::steady_tp now, bool fromToggle) {
            // STAGE 2 (A.5): unless live_hidden is 0 or the session is locked, at most once per
            // refresh (frameOf(mon).lastPump): for each hidden workspace of mon's board that lives
            // on mon, sendFrameEventsToWorkspace(mon, ws, now), and for each mapped, not hidden
            // window of it setSuspended(false) plus frame(now) on every surface (breadthfirst).
            (void)mon;
            (void)now;
            (void)fromToggle;
            ++g->live.pumps;
        }

        void reassert() {
            // STAGE 2 (A.5): while OPENING or OPEN (and live_hidden, not locked), setSuspended(false)
            // for every mapped, not hidden window of a hidden workspace that is on a board.
            if (!openish())
                return;
            ++g->live.reasserts;
        }

        void handBack() {
            // Hyprland decides suspension again (GlobalWindowController.hpp:9,13). Harmless when
            // nothing was woken.
            Desktop::globalWindowController()->updateSuspendedStates();
        }
    }
}
