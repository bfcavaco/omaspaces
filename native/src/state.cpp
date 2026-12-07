#include "state.hpp"
#include "guard.hpp"
#include "compat.hpp"
#include "actions.hpp"

OMASPACES_NS {
    SState* g = nullptr;

    namespace {
        constexpr float kSelectMs = 130;   // selection zoom, OutBack (Service.qml:1559-1565)
        constexpr float kGreyMs   = 220;   // grey of the other monitors, OutCubic (:1517)
        constexpr float kOthersOutMs = 120, kOthersInMs = 180; // non-big tiles at a close / a reversal
        constexpr float kDecorInMs = 160, kDecorOutMs = 120;   // big tile's shadow and frame
        constexpr float kSelZoom = 1.09F;

        float dur(float ms) {
            return g->animsOn ? ms : 0.F;
        }

        void enter(EState s, bool announce) {
            const EState from = g->state;
            g->state          = s;
            ++g->serial;
            tlog("state", "from={} to={} serial={} announce={}", stateName(from), stateName(s), g->serial, announce ? 1 : 0);
            if (announce) {
                Pointer::Cursor::overrideController->setOverride("default", Pointer::Cursor::CURSOR_OVERRIDE_SPECIAL_ACTION);
                compat::announceOpened();
            }
        }

        // From tick() (inside RENDER_BEGIN) the side effects wait for the next idle; a toggle that
        // comes first drops them. The state is CLOSED at once either way, so nothing more is drawn.
        void finish(bool inlineEffects) {
            enter(EState::CLOSED, false);
            g->closedAt      = Time::steadyNow();
            g->closedPending = true;
            g->closedLater.reset();
            if (g->watchdog)
                g->watchdog->updateTimeout(std::nullopt);
            if (inlineEffects) {
                closedSideEffects();
                return;
            }
            g->closedLater = g_pEventLoopManager->doLaterLock([] {
                guarded("closed", [] {
                    if (g && g->closedPending && g->state == EState::CLOSED)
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
                g_pEventLoopManager->addTimer(g->watchdog);
            }
            g->watchdog->updateTimeout(std::chrono::milliseconds(100));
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
                    g->sel         = focusedActive();
                    g->selPrev     = {};
                    g->zoom        = SAnim{.from = 1, .to = 0, .durMs = openMs(), .start = t0, .kind = ECurve::BEZIER, .bez = &g->openCurve};
                    g->others      = SAnim::constant(1);
                    g->decor       = SAnim::constant(0);
                    g->selZoom     = SAnim::constant(kSelZoom);
                    g->selPrevZoom = SAnim::constant(1);
                    for (const auto& m : State::monitorState()->monitors()) {
                        if (!m)
                            continue;
                        auto& f            = frameOf(m);
                        f.postsWithoutDraw = 0;
                        f.grey = SAnim{.from = 0, .to = m->m_id == g->sel.monitor ? 0.F : 1.F, .durMs = dur(kGreyMs), .start = t0, .kind = ECurve::OUT_CUBIC};
                    }
                    actions::warpRunningSlides();
                    input::take();
                    live::wake(now);
                    armWatchdog();
                    enter(EState::OPENING, /*announce=*/!resumed);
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
                    input::take(); // also cancels a pending release
                    live::wake(now);
                    enter(EState::OPENING, /*announce=*/false);
                    break;
                case EState::CANCELLED: return true;
            }
            damageAll();
            return true;
        });
    }

    void beginClose(Time::steady_tp t0) {
        const float e0 = g->zoom.value(t0);
        g->zoom.retarget(1, t0, std::max(frameMs(), closeMs() * (1 - e0)), ECurve::BEZIER, &g->closeCurve);
        g->others.retarget(0, t0, dur(kOthersOutMs), ECurve::OUT_CUBIC);
        g->decor.retarget(0, t0, dur(kDecorOutMs), ECurve::OUT_CUBIC);
        retargetGreys(t0, g->zoom.durMs, true);
        input::releaseLater(); // never inside the handler stack's dispatch (A.6)
        enter(EState::CLOSING, /*announce=*/false); // the pump stops (§7.5)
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
        // focus the target's window. Our mouse listeners still cancel motion until the release.
        input::dropPointerGrab();
        g->big            = before;
        g->big[s.monitor] = s.workspace;
        // CLOSING before the switch: what the switch sets off (the pointer warp, the refocus, the
        // workspace bus events) neither moves the selection nor re-asserts (§9.3).
        beginClose(t0);
        const int  anim     = actions::wsAnimMs();
        const bool switched = actions::switchTo(s.monitor, s.workspace);
        // Close onto what every monitor really shows now (a workspace rule can put a new
        // workspace on another monitor); the M1 cover (§9.4) holds every monitor that changed.
        const auto after = activePerMonitor();
        g->big           = after;
        for (const auto& [mon, ws] : after)
            if (const auto it = before.find(mon); it == before.end() || it->second != ws)
                g->switched.insert(mon);
        if (!g->switched.empty())
            g->coverUntil = now + std::chrono::milliseconds(anim + 30);
        tlog("commit", "mon={} ws={} switched={} monitors_switched={} cover_ms={}", s.monitor, s.workspace, switched ? 1 : 0, g->switched.size(),
             g->coverUntil ? msBetween(now, *g->coverUntil) : 0.F);
        damageAll();
    }

    void select(const SSelection& s, Time::steady_tp t) {
        if (s == g->sel)
            return;
        const bool sameTile = s.monitor == g->sel.monitor && s.workspace == g->sel.workspace;
        if (!sameTile || s.shown != g->sel.shown) {
            if (g->sel.shown) { // the old one shrinks back from where it is
                g->selPrev     = g->sel;
                g->selPrevZoom = g->selZoom;
                g->selPrevZoom.retarget(1, t, dur(kSelectMs), ECurve::OUT_BACK);
            }
            if (s.shown)
                g->selZoom = SAnim{.from = 1, .to = kSelZoom, .durMs = dur(kSelectMs), .start = t, .kind = ECurve::OUT_BACK};
        }
        const MONITORID old = g->sel.monitor;
        g->sel              = s;
        if (old != s.monitor)
            retargetGreys(t, dur(kGreyMs), false);
        tlog("select", "mon={} ws={} index={} shown={}", s.monitor, s.workspace, s.lastIndex, s.shown ? 1 : 0);
        damageAll();
    }

    void onMonitorAdded(const PHLMONITOR& mon) {
        if (!g || !mon || g->state == EState::CLOSED)
            return;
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
        if (g->state == EState::OPENING && g->zoom.done(t)) {
            enter(EState::OPEN, false);
            g->decor.retarget(1, t, dur(kDecorInMs), ECurve::OUT_CUBIC);
        } else if (g->state == EState::CLOSING && g->zoom.done(t) && (!g->coverUntil || t >= *g->coverUntil))
            finish(/*inlineEffects=*/false);
    }

    void closedSideEffects() {
        g->closedPending = false;
        live::handBack();
        Pointer::Cursor::overrideController->unsetOverride(Pointer::Cursor::CURSOR_OVERRIDE_SPECIAL_ACTION);
        if (g->announced)
            compat::announceClosed();
        g_pInputManager->simulateMouseMovement();
        damageAll();
        tlog("closed", "serial={}", g->serial);
    }

    void cancelNow(bool inlineCtx, const char* why) {
        if (!g || g->state == EState::CLOSED)
            return;
        tlog("cancel", "why={} inline={}", why ? why : "?", inlineCtx ? 1 : 0);
        enter(EState::CANCELLED, false);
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
