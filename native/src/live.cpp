#include "live.hpp"
#include "state.hpp"
#include "guard.hpp"

OMASPACES_NS {
    // Debug evidence for O23 (debug_timing only): was a window suspended when a re-assert pass ran,
    // i.e. had Hyprland's updateSuspendedStates already run? CWindow::m_suspended is private; read
    // it through the explicit-instantiation access rule ([temp.spec.general]/6), as render.cpp
    // reads the pass's element list. Read-only.
    struct SSuspendedTag {
        friend auto suspendedMember(SSuspendedTag);
    };
    template <auto MEMBER>
    struct SSuspendedAccess {
        friend auto suspendedMember(SSuspendedTag) {
            return MEMBER;
        }
    };
    template struct SSuspendedAccess<&Desktop::View::CWindow::m_suspended>;

    namespace {
        bool liveOn() {
            return g->opt.liveHidden.get() != 0 && !locked();
        }

        bool isSuspended(const PHLWINDOW& w) {
            return (*w).*suspendedMember(SSuspendedTag{});
        }

        bool wakeable(const PHLWINDOW& w) {
            return w && w->mapped() && !w->isHidden();
        }

        struct SPumpCount {
            int workspaces = 0, windows = 0, surfaces = 0, woken = 0; // woken: were suspended
        };

        // One hidden workspace ws of mon: Hyprland's frame events for it, then every window's
        // surfaces (subsurfaces included) and "not suspended".
        void pumpWorkspace(const PHLMONITOR& mon, const PHLWORKSPACE& ws, Time::steady_tp now, SPumpCount& c) {
            g_pHyprRenderer->sendFrameEventsToWorkspace(mon, ws, now);
            ++c.workspaces;
            for (const auto& w : Desktop::windowState()->windows()) {
                if (!wakeable(w) || w->m_workspace != ws)
                    continue;
                if (isSuspended(w))
                    ++c.woken;
                w->setSuspended(false); // no-op when unchanged (Window.hpp:222)
                ++c.windows;
                if (const auto surf = w->resource()) {
                    int n = 0;
                    surf->breadthfirst([now](SP<CWLSurfaceResource> s, const Vector2D&, void* data) {
                        s->frame(now);
                        ++*static_cast<int*>(data);
                    }, &n);
                    c.surfaces += n;
                }
            }
        }
    }

    namespace {
        struct SUnsuspend {
            int windows = 0, wasSuspended = 0; // board windows set to "not suspended"; of those, suspended before
        };

        // Every mapped window of a hidden board workspace: "not suspended".
        SUnsuspend unsuspendBoards() {
            SUnsuspend r;
            for (const auto& w : Desktop::windowState()->windows())
                if (wakeable(w) && w->m_workspace && !w->m_workspace->visible() && onAnyBoard(w->m_workspace)) {
                    if (isSuspended(w))
                        ++r.wasSuspended;
                    w->setSuspended(false);
                    ++r.windows;
                }
            g->live.unsuspended += r.wasSuspended;
            return r;
        }
    }

    namespace live {
        void wake(Time::steady_tp now) {
            if (!liveOn())
                return;
            ++g->live.wakes;
            for (const auto& m : State::monitorState()->monitors())
                if (m)
                    pump(m, now, true);
        }

        void pump(const PHLMONITOR& mon, Time::steady_tp now, bool fromToggle) {
            if (!mon || !liveOn())
                return;
            auto& f = frameOf(mon);
            if (!fromToggle && f.lastPump) {
                const float since = msBetween(*f.lastPump, now);
                if (since < periodMs(mon) / 2)
                    return; // once per refresh
                // small_tile_hz (off by default): while the tiles shrink in, the hidden ones (all
                // small) get frame callbacks at that rate only, to leave the GPU to the zoom (§7.7).
                if (const auto hz = g->opt.smallTileHz.get(); hz > 0 && g->state == EState::OPENING && since < 1000.F / static_cast<float>(hz) - periodMs(mon) / 2)
                    return;
            }
            f.lastPump = now;
            SBoard b; // fresh: f.board may be from an earlier frame (or an earlier opening)
            buildBoard(mon, b);
            SPumpCount c;
            for (int i = 0; i < b.n; ++i) {
                const auto ws = b.tiles[i].ws.lock();
                if (!ws || ws->m_monitor.get() != mon.get() || ws->visible())
                    continue; // placeholders, guests of another monitor (D9: none), visible ones
                pumpWorkspace(mon, ws, now, c);
            }
            ++g->live.pumps;
            g->live.pumpedWorkspaces += c.workspaces;
            g->live.pumpedWindows += c.windows;
            g->live.framedSurfaces += c.surfaces;
            g->live.unsuspended += c.woken;
            tlog("pump", "mon={} wake={} workspaces={} windows={} surfaces={} woken={}", mon->m_id, fromToggle ? 1 : 0, c.workspaces, c.windows, c.surfaces, c.woken);
        }

        void reassert(const char* src) {
            if (!openish() || !liveOn())
                return;
            const SUnsuspend n = unsuspendBoards();
            ++g->live.reasserts;
            // was_suspended > 0 here: Hyprland's updateSuspendedStates ran before the bus event.
            tlog("reassert", "pass=sync src={} windows={} was_suspended={} later_pending={}", src, n.windows, n.wasSuspended, g->live.reassertPending ? 1 : 0);
            reassertSoon(src);
        }

        void reassertSoon(const char* src) {
            if (!openish() || !liveOn())
                return;
            if (g->live.reassertPending)
                return; // the queued pass is earlier in the idle queue than a new one would be
            (void)src;
            g->live.reassertPending = true;
            g->live.reassertLater   = hooks::doLater([] {
                guarded("reassert later", [] {
                    if (!g)
                        return;
                    g->live.reassertLater.reset(); // it ran: nothing pending
                    g->live.reassertPending = false;
                    if (!openish() || !liveOn())
                        return;
                    const SUnsuspend m = unsuspendBoards();
                    ++g->live.laterReasserts;
                    tlog("reassert", "pass=later windows={} was_suspended={}", m.windows, m.wasSuspended);
                });
            });
        }

        void handBack() {
            g->live.reassertLater.reset();
            g->live.reassertPending = false;
            // Hyprland decides suspension again (GlobalWindowController.hpp:9,13). Harmless when
            // nothing was woken.
            Desktop::globalWindowController()->updateSuspendedStates();
            ++g->live.handBacks;
            tlog("handback", "serial={}", g->serial);
        }

        std::string describe() {
            const auto& l = g->live;
            return std::format("live on={} wakes={} pumps={} pumped_workspaces={} pumped_windows={} framed_surfaces={} reasserts={} later_reasserts={} unsuspended={} handbacks={}\n",
                               liveOn() ? 1 : 0, l.wakes, l.pumps, l.pumpedWorkspaces, l.pumpedWindows, l.framedSurfaces, l.reasserts, l.laterReasserts, l.unsuspended,
                               l.handBacks);
        }
    }
}
