// Everything the plugin registers with Hyprland, counted when it is registered and when it is
// removed (gap d of M1): bus and signal listeners, event-loop timers, tracked doLaters, the key
// handler on the seat's handler stack, the seat grab, the Lua functions, the hyprctl command and
// the bus event. Listeners and timers are also kept as weak references, so "removed" means the
// object is really gone (nobody else still holds it), not just that we let go of it.
//
// hyprctl omaspaces dump prints the counts ("hooks ..." line). At unload, after the last
// removal, cleanup() appends the final counts to stateDir()/unload-counts, one line per unload:
//   <build id> <instance> listeners_added=N listeners_live=0 timers_added=N timers_live=0
//   dolaters_queued=N dolaters_ran=N dolaters_pending=0 handler_pushes=N handler_removes=N
//   grabs_set=N grabs_live=0 lua_added=N lua_removed=N hyprctl_added=N hyprctl_removed=N
//   events_added=N events_removed=N
// T9 checks every *_live and pending field is 0 and every added/removed pair is equal.
#pragma once

#include "common.hpp"

OMASPACES_NS {
    struct SHooks {
        uint64_t                                            listenersAdded = 0;
        std::vector<WP<Hyprutils::Signal::CSignalListener>> listenerRefs; // pruned of expired ones at each add
        uint64_t                                            timersAdded = 0, timersRemoved = 0;
        std::vector<WP<CEventLoopTimer>>                    timerRefs;
        uint64_t                                            doLatersQueued = 0, doLatersRan = 0;
        uint64_t                                            handlerPushes = 0, handlerRemoves = 0;
        uint64_t                                            grabsSet = 0, grabsEnded = 0;
        uint64_t                                            luaAdded = 0, luaRemoved = 0;
        uint64_t                                            hyprctlAdded = 0, hyprctlRemoved = 0;
        uint64_t                                            eventsAdded = 0, eventsRemoved = 0;
    };

    namespace hooks {
        // A listener we keep (g->listeners, a monitor's presented listener): counted and watched.
        CHyprSignalListener listener(CHyprSignalListener l);
        int                 liveListeners(); // listeners of ours that still exist

        // CEventLoopTimer: add to the event loop, counted and watched; remove (and reset t).
        void addTimer(const SP<CEventLoopTimer>& t);
        void removeTimer(SP<CEventLoopTimer>& t) noexcept;
        int  liveTimers();

        // A tracked doLater: fn runs at the next idle unless the returned lock is dropped first.
        UP<SEventLoopDoLaterLock> doLater(std::function<void()> fn);
        int                       pendingDoLaters(); // locks held now (each lambda drops its own)

        // One line for dump(), and the unload record (without the id and instance).
        std::string describe();
        std::string record();
    }
}
