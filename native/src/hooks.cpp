#include "hooks.hpp"
#include "state.hpp"

OMASPACES_NS {
    namespace {
        template <typename T>
        void pruneExpired(std::vector<WP<T>>& refs) {
            std::erase_if(refs, [](const WP<T>& r) { return r.expired(); });
        }

        template <typename T>
        int countLive(const std::vector<WP<T>>& refs) {
            int n = 0;
            for (const auto& r : refs)
                if (!r.expired())
                    ++n;
            return n;
        }
    }

    namespace hooks {
        CHyprSignalListener listener(CHyprSignalListener l) {
            auto& h = g->hooks;
            pruneExpired(h.listenerRefs);
            h.listenerRefs.emplace_back(l);
            ++h.listenersAdded;
            return l;
        }

        int liveListeners() {
            return countLive(g->hooks.listenerRefs);
        }

        void addTimer(const SP<CEventLoopTimer>& t) {
            auto& h = g->hooks;
            pruneExpired(h.timerRefs);
            g_pEventLoopManager->addTimer(t);
            h.timerRefs.emplace_back(t);
            ++h.timersAdded;
        }

        void removeTimer(SP<CEventLoopTimer>& t) noexcept {
            try {
                if (!t)
                    return;
                g_pEventLoopManager->removeTimer(t);
                t.reset();
                if (g)
                    ++g->hooks.timersRemoved;
            } catch (...) {}
        }

        int liveTimers() {
            return countLive(g->hooks.timerRefs);
        }

        UP<SEventLoopDoLaterLock> doLater(std::function<void()> fn) {
            ++g->hooks.doLatersQueued;
            return g_pEventLoopManager->doLaterLock([fn = std::move(fn)] {
                if (!g) // unloaded meanwhile (the build stays mapped: -z nodelete)
                    return;
                ++g->hooks.doLatersRan;
                fn();
            });
        }

        int pendingDoLaters() {
            return (g->closedLater ? 1 : 0) + (g->input.releaseLater ? 1 : 0) + (g->input.leaveLater ? 1 : 0) + (g->live.reassertLater ? 1 : 0);
        }

        std::string describe() {
            const auto& h    = g->hooks;
            const auto  last = g->input.lastGrab.lock();
            return std::format("hooks listeners_added={} listeners_live={} timers_added={} timers_removed={} timers_live={} dolaters_queued={} dolaters_ran={} "
                               "dolaters_pending={} handler_pushes={} handler_removes={} grabs_set={} grabs_ended={} grabs_live={} lua_added={} lua_removed={} "
                               "hyprctl_added={} hyprctl_removed={} events_added={} events_removed={}\n",
                               h.listenersAdded, liveListeners(), h.timersAdded, h.timersRemoved, liveTimers(), h.doLatersQueued, h.doLatersRan, pendingDoLaters(),
                               h.handlerPushes, h.handlerRemoves, h.grabsSet, h.grabsEnded, last && g_pSeatManager->m_seatGrab == last ? 1 : 0, h.luaAdded, h.luaRemoved,
                               h.hyprctlAdded, h.hyprctlRemoved, h.eventsAdded, h.eventsRemoved);
        }

        std::string record() {
            const auto& h = g->hooks;
            const auto  last      = g->input.lastGrab.lock(); // the last grab we installed, if anyone still holds it
            const int   grabsLive = last && g_pSeatManager && g_pSeatManager->m_seatGrab == last ? 1 : 0;
            return std::format("listeners_added={} listeners_live={} timers_added={} timers_live={} dolaters_queued={} dolaters_ran={} dolaters_pending={} "
                               "handler_pushes={} handler_removes={} grabs_set={} grabs_live={} lua_added={} lua_removed={} hyprctl_added={} hyprctl_removed={} "
                               "events_added={} events_removed={}",
                               h.listenersAdded, liveListeners(), h.timersAdded, liveTimers(), h.doLatersQueued, h.doLatersRan, pendingDoLaters(), h.handlerPushes,
                               h.handlerRemoves, h.grabsSet, grabsLive, h.luaAdded, h.luaRemoved, h.hyprctlAdded, h.hyprctlRemoved, h.eventsAdded, h.eventsRemoved);
        }
    }
}
