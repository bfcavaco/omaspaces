#include "actions.hpp"
#include "state.hpp"
#include "guard.hpp"
#include "hooks.hpp"
#include "input.hpp"
#include "reorder.hpp"

OMASPACES_NS {
    namespace {
        constexpr int kMaxMons = 8;

        struct SNavMon {
            PHLMONITOR mon;
            SBoard     board;
            int        cols = 1;
        };

        // Every monitor's board as it is now, the monitors ordered by x, then y (§8.1). Built at
        // each navigation key (not a hot path), so it never disagrees with Hyprland's state.
        struct SNav {
            int     n = 0;
            SNavMon mons[kMaxMons];
            int     order[kMaxMons] = {}; // indices into mons, sorted

            const SNavMon& at(int i) const {
                return mons[order[i]];
            }
            int find(MONITORID id) const {
                for (int i = 0; i < n; ++i)
                    if (at(i).mon->m_id == id)
                        return i;
                return -1;
            }
        };

        void buildNav(SNav& nav) {
            nav.n = 0;
            for (const auto& m : State::monitorState()->monitors()) {
                if (!m || nav.n >= kMaxMons)
                    continue;
                SNavMon& nm = nav.mons[nav.n];
                nm.mon      = m;
                buildBoard(m, nm.board);
                nm.cols          = layoutFor(std::max(1, nm.board.n), m->m_size.x, m->m_size.y, g->assets.theme().k).cols;
                nav.order[nav.n] = nav.n;
                ++nav.n;
            }
            std::sort(nav.order, nav.order + nav.n, [&](int a, int b) {
                const Vector2D& pa = nav.mons[a].mon->m_position;
                const Vector2D& pb = nav.mons[b].mon->m_position;
                return pa.x != pb.x ? pa.x < pb.x : pa.y < pb.y;
            });
        }

        int indexIn(const SBoard& b, WsNum ws) {
            for (int i = 0; i < b.n; ++i)
                if (b.tiles[i].id == ws)
                    return i;
            return -1;
        }

        SSelection tile(const SNavMon& nm, int i) {
            return SSelection{.monitor = nm.mon->m_id, .workspace = nm.board.tiles[i].id, .lastIndex = i, .shown = true};
        }

        // §6.3 on a built nav: sets the monitor's position in the order (mi) and the tile index (i).
        std::optional<SSelection> resolveIn(const SNav& nav, const SSelection& s, int& mi, int& i) {
            mi = nav.find(s.monitor);
            bool sameMonitor = mi >= 0;
            if (mi < 0) {
                if (const auto f = Desktop::focusState()->monitor())
                    mi = nav.find(f->m_id);
                if (mi < 0 && nav.n > 0)
                    mi = 0;
            }
            if (mi < 0)
                return std::nullopt;
            const SNavMon& nm = nav.at(mi);
            const int      n  = nm.board.n;
            if (n == 0)
                return std::nullopt;
            i = sameMonitor ? indexIn(nm.board, s.workspace) : -1;
            if (i < 0)
                i = sameMonitor ? std::clamp(s.lastIndex, 0, n - 1) : std::max(0, nm.board.active);
            SSelection out = tile(nm, i);
            out.shown      = s.shown;
            return out;
        }

        PHLWORKSPACE numberedWorkspace(WsNum id) {
            for (const auto& ref : State::workspaceState()->workspaces()) {
                const auto ws = ref.lock();
                if (!ws)
                    continue;
                if (const auto n = ws->numberedID(); n && *n == id)
                    return ws;
            }
            return nullptr;
        }

        std::optional<WsNum> activeOf(const PHLMONITOR& mon) {
            if (!mon || !mon->m_activeWorkspace)
                return std::nullopt;
            return mon->m_activeWorkspace->numberedID();
        }
    }

    namespace actions {
        std::optional<SSelection> resolve(const SSelection& s) {
            SNav nav;
            buildNav(nav);
            int mi = -1, i = -1;
            return resolveIn(nav, s, mi, i);
        }

        void move(EMove m, Time::steady_tp t) {
            if (!openish())
                return;
            SNav nav;
            buildNav(nav);
            int        mi = -1, i = -1;
            const auto cur = resolveIn(nav, g->sel, mi, i);
            if (!cur)
                return;
            const bool wasShown = g->sel.shown;
            // The pointer hid the selection: the first arrow only brings it back where it was
            // (Service.qml move()).
            if (!wasShown && (m == EMove::LEFT || m == EMove::RIGHT || m == EMove::UP || m == EMove::DOWN)) {
                SSelection s = *cur;
                s.shown      = true;
                select(s, t);
                return;
            }
            const SNavMon& nm   = nav.at(mi);
            const int      n    = nm.board.n;
            const int      cols = std::max(1, nm.cols);
            const auto     neighbour = [&](int d) -> const SNavMon* {
                const int k = mi + d;
                if (k < 0 || k >= nav.n || nav.at(k).board.n == 0)
                    return nullptr;
                return &nav.at(k);
            };

            switch (m) {
                case EMove::UP:
                case EMove::DOWN: {
                    const int dy = m == EMove::UP ? -1 : 1;
                    const int j  = i + dy * cols;
                    if (j >= 0 && j < n)
                        i = j;
                    else if (dy > 0 && i / cols < (n - 1) / cols)
                        i = n - 1; // the row below is short: its last tile
                    select(tile(nm, i), t);
                    return;
                }
                case EMove::LEFT:
                case EMove::RIGHT: {
                    const int dx  = m == EMove::RIGHT ? 1 : -1;
                    const int col = i % cols, row = i / cols;
                    if (dx > 0 && col < cols - 1 && i + 1 < n) {
                        select(tile(nm, i + 1), t);
                        return;
                    }
                    if (dx < 0 && col > 0) {
                        select(tile(nm, i - 1), t);
                        return;
                    }
                    // Off the row's edge: the neighbouring monitor, on the same row where it has one.
                    const SNavMon* o = neighbour(dx);
                    if (!o)
                        return;
                    const int on = o->board.n, oc = std::max(1, o->cols);
                    const int orow   = std::min(row, (on - 1) / oc);
                    const int target = dx > 0 ? orow * oc : std::min(on - 1, orow * oc + oc - 1);
                    select(tile(*o, target), t);
                    return;
                }
                case EMove::HOME:
                case EMove::END: {
                    // Service.qml edge(): first or last tile; already there, on to the neighbouring
                    // monitor (End: the next one's first tile, Home: the previous one's last), no
                    // wrapping. Shows a hidden selection either way.
                    const bool last   = m == EMove::END;
                    const int  target = last ? n - 1 : 0;
                    if (i != target) {
                        select(tile(nm, target), t);
                        return;
                    }
                    const SNavMon* o = neighbour(last ? 1 : -1);
                    if (!o) {
                        if (!wasShown)
                            select(tile(nm, i), t);
                        return;
                    }
                    select(tile(*o, last ? 0 : o->board.n - 1), t);
                    return;
                }
                case EMove::MON_LEFT:
                case EMove::MON_RIGHT: {
                    const SNavMon* o = neighbour(m == EMove::MON_RIGHT ? 1 : -1);
                    if (!o)
                        return;
                    select(tile(*o, std::max(0, o->board.active)), t);
                    return;
                }
            }
        }

        void commitSelection() {
            if (!openish())
                return;
            if (const auto s = resolve(g->sel))
                commit(*s);
            else
                closeOverview("commit without a board");
        }

        void removeSelection(Time::steady_tp t) {
            if (g->state != EState::OPEN || reorder::busy() || g->input.removeLater)
                return;
            const auto cur = resolve(g->sel);
            if (!cur)
                return;
            if (!g->sel.shown) {
                SSelection s = *cur;
                s.shown      = true;
                select(s, t);
                return;
            }
            g->input.removeLater = hooks::doLater([pressed = *cur] {
                const SSelection sel = pressed; // ours: the reset below may destroy the capture
                guarded("remove", [&] {
                    if (!g)
                        return;
                    g->input.removeLater.reset();
                    if (g->state != EState::OPEN || reorder::busy())
                        return;
                    SNav nav;
                    buildNav(nav);
                    int        mi = -1, i = -1;
                    const auto now = resolveIn(nav, sel, mi, i);
                    if (!now || now->monitor != sel.monitor || now->workspace != sel.workspace || nav.at(mi).board.n < 2)
                        return; // the board changed since the press
                    const SSelection next = tile(nav.at(mi), std::max(i - 1, 0));
                    const auto       out  = HyprlandAPI::invokeHyprctlCommand(
                        "eval", std::format("assert(assert(omaspaces_remove, 'no omaspaces_remove function')({}, {}) ~= false, 'refused')", sel.monitor, sel.workspace));
                    const bool ok = out.starts_with("ok");
                    tlog("remove", "mon={} ws={} next={} ok={} out=\"{}\"", sel.monitor, sel.workspace, next.workspace, ok ? 1 : 0, ok ? "" : out);
                    if (!ok) {
                        if (out.find("no omaspaces_remove") != std::string::npos)
                            notifyOnce("remove", "Delete needs the Lua function omaspaces_remove (see the README)");
                        else if (out.find("refused") == std::string::npos)
                            logErr("remove of workspace {}: {}", sel.workspace, out);
                        return;
                    }
                    if (g->state != EState::OPEN)
                        return;
                    select(next, Time::steadyNow());
                    reconcileZoom(Time::steadyNow());
                    damageAll();
                });
            });
        }

        bool switchTo(MONITORID monId, WsNum id) {
            const auto mon = monitorById(monId);
            if (!mon || id == 0)
                return false;
            const auto before  = activeOf(mon);
            const auto focused = Desktop::focusState()->monitor();
            const bool refocus = focused != mon;
            if (refocus) {
                // As QML: the pointer goes along to the chosen monitor, to its centre.
                if (const auto r = Config::Actions::focusMonitor(mon); !r)
                    logOnce("focusMonitor", std::format("focusMonitor({}) failed: {}", mon->m_name, r.error().message));
                Pointer::mgr()->warpTo(mon->m_position + mon->m_size / 2.0);
            }
            if (before && *before == id) {
                tlog("switch", "mon={} ws={} refocus={} changed=0 already=1", monId, id, refocus ? 1 : 0);
                return false;
            }
            // A workspace that does not exist yet is created by name, as Hyprland's own workspace
            // dispatcher (and QML) do: on the monitor a workspace rule binds it to, otherwise on
            // the focused monitor, which is mon now (O15).
            const auto ws      = numberedWorkspace(id);
            const auto ruleMon = ws ? std::string{} : Config::workspaceRuleMgr()->getBoundMonitorStringForWS(std::to_string(id));
            const auto r       = ws ? Config::Actions::changeWorkspace(ws) : Config::Actions::changeWorkspace(std::to_string(id));
            if (!r)
                logOnce("changeWorkspace", std::format("changeWorkspace({}) failed: {}", id, r.error().message));
            warpRunningSlides(); // Hyprland's slide never plays (§9.3)
            const auto after   = activeOf(mon);
            const bool changed = after && *after == id;
            const auto landed  = numberedWorkspace(id);
            tlog("switch", "mon={} ws={} refocus={} created={} rule_mon={} changed={} landed_mon={} err={}", monId, id, refocus ? 1 : 0, ws ? 0 : 1,
                 ruleMon.empty() ? std::string{"-"} : ruleMon, changed ? 1 : 0, landed && landed->m_monitor ? landed->m_monitor->m_name : std::string{"-"}, r ? 0 : 1);
            return changed;
        }

        void warpRunningSlides() {
            for (const auto& ref : State::workspaceState()->workspaces()) {
                const auto ws = ref.lock();
                if (!ws)
                    continue;
                if (ws->m_renderOffset && ws->m_renderOffset->isBeingAnimated())
                    ws->m_renderOffset->warp();
                if (ws->m_alpha && ws->m_alpha->isBeingAnimated())
                    ws->m_alpha->warp();
            }
        }

        int wsAnimMs() {
            if (!g->animsOn)
                return 0;
            const auto& tree = Config::animationTree();
            if (!tree)
                return 300;
            float best = -1;
            for (const char* name : {"workspaces", "workspacesIn", "workspacesOut"}) {
                if (!tree->nodeExists(name))
                    continue;
                const auto cfg = tree->getAnimationPropertyConfig(name);
                if (!cfg)
                    continue;
                const auto vals = cfg->pValues.lock();
                const auto* v   = vals ? vals.get() : cfg.get();
                if (v->internalEnabled == 0) {
                    best = std::max(best, 0.F);
                    continue;
                }
                best = std::max(best, v->internalSpeed * 100.F); // speed is in deciseconds
            }
            if (best < 0)
                return 300; // no such node: Omarchy's 300 ms
            return std::clamp(static_cast<int>(std::lround(best)), 0, 5000);
        }
    }
}
