#include "state.hpp"
#include "guard.hpp"
#include "compat.hpp"
#include "actions.hpp"
#include "render.hpp"

OMASPACES_NS {
    SState* g = nullptr;

    namespace {
        constexpr float kSelectMs = 130;   // selection zoom, OutBack (Service.qml:1559-1565)
        constexpr float kGreyMs   = 220;   // grey of the other monitors, OutCubic (:1517)
        constexpr float kOthersOutMs = 120, kOthersInMs = 180; // non-big tiles at a close / a reversal
        constexpr float kDecorInMs = 160, kDecorOutMs = 120;   // big tile's shadow and frame
        constexpr float kSelZoom = 1.09F;
        // A selection change while OPENING ends the open within this (or sooner): the origin is
        // still 1.04-1.17x 150-250 ms after the key and would cover the tile that zooms in.
        constexpr float kOpenTailMs = 80;

        float dur(float ms) {
            return g->animsOn ? ms : 0.F;
        }

        // The arrow over the overview, in the lowest override group (IN-06): Hyprland's kill mode
        // and drag cursors (CURSOR_OVERRIDE_SPECIAL_ACTION) win over it and are never unset by
        // us. A window-edge resize cursor left from before the open would win too; it goes, and
        // the pointer refocus at the close re-evaluates it.
        void announceOpen() {
            Pointer::Cursor::overrideController->unsetOverride(Pointer::Cursor::CURSOR_OVERRIDE_WINDOW_EDGE);
            Pointer::Cursor::overrideController->setOverride("default", Pointer::Cursor::CURSOR_OVERRIDE_UNKNOWN);
            compat::announceOpened();
        }

        // The full-size wallpaper of a selected tile that is not its monitor's active one (that one
        // shows the live wallpaper layer): the likely target of a close with a switch, as QML's
        // fullWallpaper. Decoded off the main thread; the quarter-size texture stands in until then.
        void wantFullFor(const SSelection& s) {
            if (!s.shown || s.workspace <= 0)
                return;
            const auto mon = monitorById(s.monitor);
            if (!mon)
                return;
            if (mon->m_activeWorkspace)
                if (const auto id = mon->m_activeWorkspace->numberedID(); id && *id == s.workspace)
                    return;
            g->assets.wantFull(mon, s.workspace);
        }

        void enter(EState s) {
            const EState from = g->state;
            g->state          = s;
            ++g->serial;
            if ((from == EState::CLOSED || from == EState::CANCELLED) && s != EState::CLOSED && s != EState::CANCELLED)
                g->tilefb.opening = g->serial; // a new opening: its pictures and card snapshot are made again (tilefb.cpp)
            tlog("state", "from={} to={} serial={}", stateName(from), stateName(s), g->serial);
        }

        // From tick() (inside RENDER_BEGIN) the side effects wait for the next idle; a toggle that
        // comes first drops them. The state is CLOSED at once either way, so nothing more is drawn.
        void finish(bool inlineEffects) {
            enter(EState::CLOSED);
            render::releaseBlurOffs(); // backstop: a render that aborted before POST_WINDOWS
            render::blurBack();        // no pre-blur made during the overview stays (render.hpp)
            reorder::onClosed();       // a glide still under way ends with the drawing
            g->closedAt      = Time::steadyNow();
            g->closedPending = true;
            g->closedLater.reset();
            if (g->watchdog)
                g->watchdog->updateTimeout(std::nullopt);
            if (inlineEffects) {
                closedSideEffects();
                return;
            }
            g->closedLater = hooks::doLater([] {
                guarded("closed", [] {
                    if (!g)
                        return;
                    g->closedLater.reset(); // it ran: nothing pending
                    if (g->closedPending && g->state == EState::CLOSED)
                        closedSideEffects();
                });
            });
        }

        void onWatchdog() { // §10.9
            if (!g || !openish() || g->drawnSinceOpen)
                return;
            tlog("watchdog", "frames={} drawn=0", g->framesSinceOpen);
            if (g->framesSinceOpen > 0)
                markBroken("frames were rendered but the overview was never drawn");
            else
                cancelNow(true, "no frame rendered");
        }

        void armWatchdog() {
            g->drawnSinceOpen  = false;
            g->framesSinceOpen = 0;
            if (!g->watchdog) {
                g->watchdog = makeShared<CEventLoopTimer>(std::nullopt, [](SP<CEventLoopTimer>, void*) { guarded("watchdog", [] { onWatchdog(); }); }, nullptr);
                hooks::addTimer(g->watchdog);
            }
            g->watchdog->updateTimeout(std::chrono::milliseconds(100));
        }

        // M3a: a close never commits a reorder (its tiles glide home or on during CLOSING), and waits
        // for the cover the last commit asked for (bfcavaco.background's slide after an id change,
        // reorder.hpp).
        void closeReorder() {
            if (const auto cover = reorder::onClose(); cover && (!g->coverUntil || *cover > *g->coverUntil))
                g->coverUntil = cover;
        }

        void retargetGreys(Time::steady_tp t, float ms, bool toZero) {
            for (const auto& m : State::monitorState()->monitors()) {
                if (!m)
                    continue;
                auto&       f      = frameOf(m);
                const float target = toZero || m->m_id == g->sel.monitor ? 0.F : 1.F;
                f.grey.retarget(target, t, ms, ECurve::OUT_CUBIC);
            }
        }

        bool isActiveTile(MONITORID mon, WsNum ws) {
            const auto m = monitorById(mon);
            if (!m || !m->m_activeWorkspace)
                return false;
            const auto id = m->m_activeWorkspace->numberedID();
            return id && *id == ws;
        }

        // The zoom tile (mon, ws) goes to: QML's zoomed (Service.qml:1506) is highlighted &&
        // !isActive && !entering && !isOrigin. QML sets entering at every close, with or without
        // a chosen tile (Service.qml:815), so no tile keeps its zoom while CLOSING; isOrigin is
        // the big tile while OPENING (model.cpp).
        float zoomTarget(MONITORID mon, WsNum ws) {
            // D18 (the user's choice, unlike QML): the active tile zooms too once the selection
            // has moved since the open; before that it is the open's own selection, at 1.
            if (!g->sel.shown || g->sel.monitor != mon || g->sel.workspace != ws || (!g->navigated && isActiveTile(mon, ws)))
                return 1.F;
            if (g->state == EState::CLOSING)
                return 1.F;
            if (g->state != EState::OPEN)
                if (const auto it = g->big.find(mon); it != g->big.end() && it->second == ws)
                    return 1.F;
            return kSelZoom;
        }
    }

    // QML's Behavior on scale, per tile: every tile whose target changed is retargeted at t from
    // the value it has (OutBack, 130 ms); settled tiles at 1 drop out. The selection gets a
    // timeline when it needs one. Called at every event that can change a target.
    void reconcileZoom(Time::steady_tp t) {
        if (g->sel.shown && g->sel.workspace > 0 && zoomTarget(g->sel.monitor, g->sel.workspace) != 1.F)
            g->tileZoom.try_emplace({g->sel.monitor, g->sel.workspace}, SAnim::constant(1));
        for (auto it = g->tileZoom.begin(); it != g->tileZoom.end();) {
            SAnim&      a    = it->second;
            const float want = zoomTarget(it->first.first, it->first.second);
            if (a.to != want)
                a.retarget(want, t, dur(kSelectMs), ECurve::OUT_BACK);
            if (a.to == 1.F && a.done(t))
                it = g->tileZoom.erase(it);
            else
                ++it;
        }
    }

    const char* stateName(EState s) {
        switch (s) {
            case EState::CLOSED: return "CLOSED";
            case EState::OPENING: return "OPENING";
            case EState::OPEN: return "OPEN";
            case EState::CLOSING: return "CLOSING";
            case EState::CANCELLED: return "CANCELLED";
        }
        return "?";
    }

    bool locked() {
        return g_pSessionLockManager && g_pSessionLockManager->isSessionLocked();
    }

    bool openish() {
        return g && (g->state == EState::OPENING || g->state == EState::OPEN);
    }

    float openMs() {
        return g->animsOn ? static_cast<float>(g->opt.openMs.get()) : 0.F;
    }

    float closeMs() {
        return g->animsOn ? static_cast<float>(g->opt.closeMs.get()) : 0.F;
    }

    float frameMs() {
        float best = 0;
        for (const auto& m : State::monitorState()->monitors())
            if (m)
                best = best == 0 ? periodMs(m) : std::min(best, periodMs(m));
        return best > 0 ? best : 16.68F;
    }

    void damageAll() {
        for (const auto& m : State::monitorState()->monitors())
            if (m)
                g_pHyprRenderer->damageMonitor(m);
    }

    PHLMONITOR monitorById(MONITORID id) {
        for (const auto& m : State::monitorState()->monitors())
            if (m && m->m_id == id)
                return m;
        return nullptr;
    }

    std::map<MONITORID, WsNum> activePerMonitor() {
        std::map<MONITORID, WsNum> out;
        for (const auto& m : State::monitorState()->monitors()) {
            if (!m || !m->m_activeWorkspace)
                continue;
            if (const auto id = m->m_activeWorkspace->numberedID(); id && *id > 0)
                out[m->m_id] = *id;
        }
        return out;
    }

    SSelection focusedActive() {
        SSelection s;
        const auto mon = Desktop::focusState()->monitor();
        if (!mon)
            return s;
        s.monitor = mon->m_id;
        if (mon->m_activeWorkspace)
            if (const auto id = mon->m_activeWorkspace->numberedID(); id)
                s.workspace = *id;
        s.shown = true;
        return s;
    }

    SMonFrame& frameOf(const PHLMONITOR& mon) {
        return g->frames[mon->m_id];
    }

    void refreshSettings() {
        g->animsOn  = animationsEnabled();
        g->rounding = decorationRounding();
        const auto setCurve = [](const std::string& src, std::string& have, Hyprutils::Animation::CBezierCurve& curve, const char* what) {
            if (src == have)
                return;
            if (!parseBezier(src, curve)) {
                logOnce(what, std::format("{} \"{}\" is not x1,y1,x2,y2; using 0.23,1,0.32,1", what, src));
                parseBezier("0.23,1,0.32,1", curve);
            }
            have = src;
        };
        setCurve(g->opt.openBezier.get(), g->openCurveSrc, g->openCurve, "open_bezier");
        setCurve(g->opt.closeBezier.get(), g->closeCurveSrc, g->closeCurve, "close_bezier");
        // M2 experiments (§5.6): registered so a config may already name them, not acted on yet.
        if (g->opt.prewarmOnAlt.get() != 0)
            logOnce("prewarm_on_alt", "plugin:omaspaces:prewarm_on_alt is an M2 experiment and does nothing in this build");
        if (g->opt.keepVideoAwake.get() != 0)
            logOnce("keep_video_awake", "plugin:omaspaces:keep_video_awake is an M2 experiment and does nothing in this build");
        if (g->opt.damage.get() != "full")
            logOnce("damage", "plugin:omaspaces:damage = commit is M2; this build always damages in full while open");
    }

    bool toggle(std::optional<bool> want, const char* source) noexcept {
        return guardedOr("toggle", false, [&]() -> bool {
            if (!g)
                return false;
            if (g->unloading) { // a Lua handler of the unload's closed announce (LT-01)
                tlog("toggle", "source={} declined=unloading state={}", source, stateName(g->state));
                return false;
            }
            const auto now = Time::steadyNow();
            const auto t0  = keyAnchor(now);
            // Only an open (from CLOSED, or a reversal of CLOSING) is declined: a close always
            // goes through, or the bind would open QML on top of a closing native overview.
            const bool  opens = (g->state == EState::CLOSED || g->state == EState::CLOSING) && want != false;
            const char* why   = nullptr;
            if (opens) {
                if (g->broken)
                    why = "broken";
                else if (locked())
                    why = "locked";
                else if (directScanout() != 0)
                    why = "direct_scanout";
                else if (compat::qmlOverlayMapped())
                    why = "qml_overlay";
            }
            ++g->toggles;
            tlog("toggle", "source={} want={} state={} anchor={} key_age_ms={:.3f} declined={} e={:.5f}", source,
                 want ? (*want ? "open" : "close") : "toggle", stateName(g->state), ns(t0), msBetween(t0, now), why ? why : "-",
                 g->state == EState::CLOSED ? 1.F : g->zoom.value(t0));
            if (why)
                return false; // the bind dispatches QML instead (§5.5)

            switch (g->state) {
                case EState::CLOSED: {
                    if (want == false)
                        return true;
                    refreshSettings();
                    // A CLOSED cleanup that has not run yet is dropped: its cursor override and
                    // Socket2 "openlayer" still stand, so this open does not repeat them.
                    const bool resumed = std::exchange(g->closedPending, false);
                    g->closedLater.reset();
                    g->big = activePerMonitor();
                    g->switched.clear();
                    g->coverUntil.reset();
                    // The selection is the active tile, which is drawn at 1: no tile is zoomed,
                    // so a switch while open starts every tile from the zoom it shows.
                    g->sel    = focusedActive();
                    g->navigated = false;
                    g->tileZoom.clear();
                    g->zoom   = SAnim{.from = 1, .to = 0, .durMs = openMs(), .start = t0, .kind = ECurve::BEZIER, .bez = &g->openCurve};
                    g->others = SAnim::constant(1);
                    g->decor  = SAnim::constant(0);
                    for (const auto& m : State::monitorState()->monitors()) {
                        if (!m)
                            continue;
                        auto& f            = frameOf(m);
                        f.postsWithoutDraw = 0;
                        f.grey = SAnim{.from = 0, .to = m->m_id == g->sel.monitor ? 0.F : 1.F, .durMs = dur(kGreyMs), .start = t0, .kind = ECurve::OUT_CUBIC};
                    }
                    // The state first (LT-02, IN-03): a throw in what follows then cancels as any
                    // other (fault -> cancelNow, which releases what take() took). The announce
                    // stays last: its Lua handlers may toggle again, and must see a whole open.
                    enter(EState::OPENING);
                    actions::warpRunningSlides();
                    input::take();
                    live::wake(now);
                    render::quietClosingWindows(); // a window closed just before still fades out (T7)
                    armWatchdog();
                    if (!resumed)
                        announceOpen();
                    break;
                }
                case EState::OPENING:
                case EState::OPEN:
                    if (want == true)
                        return true;
                    g->big = activePerMonitor();
                    beginClose(t0);
                    break;
                case EState::CLOSING:
                    if (want == false)
                        return true;
                    // Shrink back from where it is: the remaining distance at the open speed.
                    g->zoom.retarget(0, t0, std::max(frameMs(), openMs() * g->zoom.value(t0)), ECurve::BEZIER, &g->closeCurve);
                    g->others.retarget(1, t0, dur(kOthersInMs), ECurve::OUT_CUBIC);
                    g->coverUntil.reset();
                    retargetGreys(t0, dur(kGreyMs), false);
                    enter(EState::OPENING);
                    reconcileZoom(t0); // the selection zooms again (QML: entering ends)
                    input::take(); // also cancels a pending release
                    live::wake(now);
                    break;
                case EState::CANCELLED: return true;
            }
            damageAll();
            return true;
        });
    }

    void beginClose(Time::steady_tp t0) {
        closeReorder();
        const float e0 = g->zoom.value(t0);
        g->zoom.retarget(1, t0, std::max(frameMs(), closeMs() * (1 - e0)), ECurve::BEZIER, &g->closeCurve);
        g->others.retarget(0, t0, dur(kOthersOutMs), ECurve::OUT_CUBIC);
        g->decor.retarget(0, t0, dur(kDecorOutMs), ECurve::OUT_CUBIC);
        retargetGreys(t0, g->zoom.durMs, true);
        input::releaseLater(); // never inside the handler stack's dispatch (A.6)
        enter(EState::CLOSING); // the pump stops (§7.5)
        reconcileZoom(t0);      // a commit's target leaves its zoom as it grows
        // A monitor a reorder switched (its active tile renumbered, §9.6) draws its active tile
        // from a texture over the close and the cover: its full-size wallpaper goes up now. The
        // reorder's own request was deferred and per monitor, so a later selection replaced it,
        // and a deferred request never goes up while CLOSING (review rvbmerge). commit() asks
        // again for the monitors its switch adds.
        for (const MONITORID m : g->switched)
            if (const auto it = g->big.find(m); it != g->big.end())
                g->assets.wantFull(monitorById(m), it->second, /*now=*/true);
    }

    void closeOverview(const char* why) {
        if (!openish())
            return;
        const auto now = Time::steadyNow();
        const auto t0  = keyAnchor(now);
        tlog("close", "why={} state={} e={:.5f}", why ? why : "?", stateName(g->state), g->zoom.value(t0));
        g->big = activePerMonitor();
        beginClose(t0);
        damageAll();
    }

    void commit(const SSelection& s) {
        if (!openish())
            return;
        const auto now    = Time::steadyNow();
        const auto t0     = keyAnchor(now);
        const auto before = activePerMonitor();
        // The pointer grab goes now (the key handler waits for the deferred release): a seat grab
        // refuses keyboard focus to every surface it does not hold, so the switch below could not
        // focus the target's window. Taken out without a refocus: nothing focuses the window
        // under the pointer first. Our mouse listeners still cancel motion until the release.
        input::dropPointerGrab();
        g->big            = before;
        g->big[s.monitor] = s.workspace;
        // CLOSING before the switch: what the switch sets off (the pointer warp, the refocus, the
        // workspace bus events) neither moves the selection nor re-asserts (§9.3).
        beginClose(t0);
        const int  anim     = actions::wsAnimMs();
        const bool switched = actions::switchTo(s.monitor, s.workspace);
        // The keyboard has followed the switch; clicks stay ours until CLOSED (IN-02).
        input::guardClosing();
        // Close onto what every monitor really shows now (a workspace rule can put a new
        // workspace on another monitor); the M1 cover (§9.4) holds every monitor that changed.
        const auto after = activePerMonitor();
        g->big           = after;
        reconcileZoom(t0);
        for (const auto& [mon, ws] : after)
            if (const auto it = before.find(mon); it == before.end() || it->second != ws)
                g->switched.insert(mon);
        if (!g->switched.empty()) // never shorter than a reorder's cover (beginClose)
            g->coverUntil = std::max(g->coverUntil.value_or(now), now + std::chrono::milliseconds(anim + 30));
        for (const MONITORID m : g->switched) // the growing tile and the cover show these (§9.4): uploaded now
            if (const auto it = after.find(m); it != after.end())
                g->assets.wantFull(monitorById(m), it->second, /*now=*/true);
        tlog("commit", "mon={} ws={} switched={} monitors_switched={} cover_ms={}", s.monitor, s.workspace, switched ? 1 : 0, g->switched.size(),
             g->coverUntil ? msBetween(now, *g->coverUntil) : 0.F);
        damageAll();
    }

    void select(const SSelection& s, Time::steady_tp t) {
        if (s == g->sel)
            return;
        const bool sameTile = s.monitor == g->sel.monitor && s.workspace == g->sel.workspace;
        // The user navigates while the origin still settles into its slot: the open ends within
        // kOpenTailMs from where it is (e continuous, as a reversal), so the origin never covers
        // the tile that zooms in (review C3). The tail counts from now, not from the key's time:
        // a late key (up to 50 ms old) would otherwise have spent most of the tail already, and
        // the open would end in one frame.
        if (g->state == EState::OPENING && !sameTile && s.shown) {
            const auto  tt   = std::max(t, Time::steadyNow());
            const float left = g->zoom.durMs * (1 - g->zoom.progress(tt));
            if (left > kOpenTailMs)
                g->zoom.retarget(0, tt, kOpenTailMs, ECurve::BEZIER, &g->openCurve);
        }
        const MONITORID old = g->sel.monitor;
        if (!sameTile)
            g->navigated = true;
        g->sel              = s;
        reconcileZoom(t); // the old one shrinks back from where it is, the new one zooms in
        if (old != s.monitor)
            retargetGreys(t, dur(kGreyMs), false);
        wantFullFor(s); // the likely target of a close with a switch: its full-size wallpaper
        tlog("select", "mon={} ws={} index={} shown={}", s.monitor, s.workspace, s.lastIndex, s.shown ? 1 : 0);
        damageAll();
    }

    void followActive(const PHLWORKSPACE& ws) {
        if (!openish() || !ws)
            return;
        const auto id  = ws->numberedID();
        const auto mon = ws->m_monitor.lock();
        if (!id || *id <= 0 || !mon || mon->m_activeWorkspace != ws || Desktop::focusState()->monitor() != mon)
            return;
        // As QML picks the selection at its open: the focused monitor's active tile, shown.
        const auto s = actions::resolve(SSelection{.monitor = mon->m_id, .workspace = *id, .lastIndex = 0, .shown = true});
        if (!s || s->monitor != mon->m_id || s->workspace != *id)
            return; // not a tile of that monitor's board
        tlog("follow", "mon={} ws={} from_mon={} from_ws={}", s->monitor, s->workspace, g->sel.monitor, g->sel.workspace);
        // A switch from outside is not navigation (D18): the new active tile zooms only if the
        // user had already moved the selection in this open.
        const bool navigated = g->navigated;
        select(*s, Time::steadyNow());
        g->navigated = navigated;
        reconcileZoom(Time::steadyNow());
    }

    void onActiveChanged(const PHLWORKSPACE& ws) {
        if (!g || g->state == EState::CLOSED || !ws)
            return;
        reconcileZoom(Time::steadyNow());
    }

    float tileZoomAt(MONITORID mon, WsNum ws, Time::steady_tp t) {
        const auto it = g->tileZoom.find({mon, ws});
        return it == g->tileZoom.end() ? 1.F : it->second.value(t);
    }

    void onMonitorAdded(const PHLMONITOR& mon) {
        if (!g || !mon || g->state == EState::CLOSED)
            return;
        reorder::abort("monitor added"); // the boards may change: no move survives it
        if (mon->m_activeWorkspace)
            if (const auto id = mon->m_activeWorkspace->numberedID(); id && *id > 0)
                g->big[mon->m_id] = *id;
        auto& f            = frameOf(mon);
        f.postsWithoutDraw = 0;
        f.grey             = SAnim::constant(g->state == EState::CLOSING || mon->m_id == g->sel.monitor ? 0.F : 1.F);
        tlog("monitor", "added={} state={} big={}", mon->m_name, stateName(g->state), g->big.contains(mon->m_id) ? static_cast<int64_t>(g->big[mon->m_id]) : -1);
        damageAll();
    }

    void onMonitorRemoved(const PHLMONITOR& mon) {
        if (!g || !mon)
            return;
        reorder::abort("monitor removed");
        g->frames.erase(mon->m_id);
        g->big.erase(mon->m_id);
        g->switched.erase(mon->m_id);
        if (g->state == EState::CLOSED)
            return;
        PHLMONITOR next;
        int        usable = 0;
        for (const auto& m : State::monitorState()->monitors()) {
            if (!m || m.get() == mon.get() || m->m_isUnsafeFallback || !m->m_enabled)
                continue;
            ++usable;
            if (!next)
                next = m;
        }
        tlog("monitor", "removed={} state={} usable_left={}", mon->m_name, stateName(g->state), usable);
        if (usable == 0) {
            cancelNow(false, "no monitor left");
            return;
        }
        if (g->sel.monitor != mon->m_id)
            return;
        // §10.5: the selection moves to the focused monitor (or the first usable one).
        if (const auto f = Desktop::focusState()->monitor(); f && f.get() != mon.get() && !f->m_isUnsafeFallback)
            next = f;
        SSelection s;
        s.monitor = next->m_id;
        if (next->m_activeWorkspace)
            if (const auto id = next->m_activeWorkspace->numberedID(); id)
                s.workspace = *id;
        s.shown = g->sel.shown;
        select(s, Time::steadyNow());
    }

    void tick(Time::steady_tp t) {
        // IN-01 backstop: someone replaced or removed our empty pointer grab while open (a layer
        // turning keyboard-exclusive on a commit has no layer.opened). Without it the input is
        // no longer ours: titlebars.so would act on clicks through the tiles.
        if (openish() && g->input.held && g->input.grab && g_pSeatManager->m_seatGrab != g->input.grab) {
            cancelNow(false, "seat grab replaced");
            return;
        }
        if (g->state == EState::OPENING && g->zoom.done(t)) {
            enter(EState::OPEN);
            g->decor.retarget(1, t, dur(kDecorInMs), ECurve::OUT_CUBIC);
            reconcileZoom(t); // the origin is a plain tile from now on
        } else if (g->state == EState::CLOSING && g->zoom.done(t) && (!g->coverUntil || t >= *g->coverUntil))
            finish(/*inlineEffects=*/false);
    }

    void closedSideEffects() {
        g->closedPending = false;
        // Step by step (LT-02): a throw in one must not skip the others (fault() cannot redo
        // them at CLOSED).
        guarded("closed handback", [] { live::handBack(); });
        guarded("closed focus", [] { input::closedFocus(); }); // the closing guard ends, focus back
        guarded("closed cursor", [] { Pointer::Cursor::overrideController->unsetOverride(Pointer::Cursor::CURSOR_OVERRIDE_UNKNOWN); });
        guarded("closed assets", [] {
            if (g)
                g->assets.releaseIdle();
        }); // decoded wallpapers (assets.hpp)
        guarded("closed pictures", [] {
            if (g)
                tilefb::armExpiry();
        }); // tile pictures kept for keep_ms (tilefb.hpp)
        guarded("closed announce", [] {
            if (g && g->announced)
                compat::announceClosed();
        });
        if (!g)
            return;
        damageAll();
        tlog("closed", "serial={}", g->serial);
    }

    void cancelNow(bool inlineCtx, const char* why) {
        if (!g)
            return;
        reorder::abort("cancel"); // never a commit (a queued one is dropped)
        if (g->state == EState::CLOSED) {
            // IN-03: input taken at CLOSED is a half-done open (a throw between take() and the
            // rest of the open) or a closing guard left over: give it back, or every unbound
            // key, click and motion stays ours.
            if (g->input.held || g->input.closingGuard || g->input.grab) {
                tlog("cancel", "why={} inline={} closed_held=1", why ? why : "?", inlineCtx ? 1 : 0);
                if (inlineCtx)
                    input::releaseNow();
                else if (!g->input.releaseLater)
                    input::releaseLater();
            }
            return;
        }
        tlog("cancel", "why={} inline={}", why ? why : "?", inlineCtx ? 1 : 0);
        enter(EState::CANCELLED);
        if (inlineCtx)
            input::releaseNow();
        else
            input::releaseLater();
        finish(inlineCtx);
    }

    void markBroken(const char* why) {
        if (!g)
            return;
        const bool first = !g->broken;
        g->broken        = true;
        if (first)
            g->brokenWhy = why ? why : "?";
        tlog("broken", "why={}", why ? why : "?");
        cancelNow(false, why);
        notifyOnce("broken", std::format("disabled for this session ({}); Alt+Up uses the QML overview", why ? why : "?"));
    }
}
