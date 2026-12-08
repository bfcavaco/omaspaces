#include "render.hpp"
#include <hyprland/src/desktop/rule/windowRule/WindowRuleApplicator.hpp>
#include "access.hpp"
#include "state.hpp"
#include "guard.hpp"

OMASPACES_NS {
    // ---------------------------------------------------------------- pre-blur count (debug)

    // [temp.spec.general]/6: access checking does not apply to the names in an explicit
    // instantiation, so this instantiation can name the pass's private element list. The friend
    // it defines returns that member pointer. Read-only, used only with debug_timing (O19).
    struct SPassElementsTag {
        friend auto passElementsMember(SPassElementsTag);
    };
    template <auto MEMBER>
    struct SPassElementsAccess {
        friend auto passElementsMember(SPassElementsTag) {
            return MEMBER;
        }
    };
    template struct SPassElementsAccess<&Render::CRenderPass::m_passElements>;

    // The cursor override in force (dump: "restored at CLOSED"), read-only, same access.
    struct SCursorShapeTag {
        friend auto cursorShapeMember(SCursorShapeTag);
    };
    template <auto MEMBER>
    struct SCursorShapeAccess {
        friend auto cursorShapeMember(SCursorShapeTag) {
            return MEMBER;
        }
    };
    template struct SCursorShapeAccess<&Pointer::Cursor::CShapeOverrideController::m_overrideShape>;

    namespace {
        int countIn(Render::CRenderPass& pass) {
            int n = 0;
            for (const auto& d : pass.*passElementsMember(SPassElementsTag{}))
                if (d.element && d.element->type() == EK_PRE_BLUR)
                    ++n;
            return n;
        }
    }

    int countPreBlurs(Render::CRenderContext& ctx) {
        int n = countIn(ctx.m_pass);
        if (ctx.m_currentPass && ctx.m_currentPass != &ctx.m_pass)
            n += countIn(*ctx.m_currentPass);
        return n;
    }

    namespace {
        using R = Render::IHyprRenderer;

        // Pass element boxes are in monitor pixels; ours are logical (scale 1 here; M4: fractional).
        CBox px(const CBox& b, const PHLMONITOR& mon) {
            CBox out = b;
            out.scale(mon->m_scale);
            return out;
        }

        void addRect(Render::CRenderContext& ctx, const PHLMONITOR& mon, const CBox& box, const CHyprColor& color, float radius) {
            CRectPassElement::SRectData d;
            d.box   = px(box, mon);
            d.color = color;
            d.round = static_cast<int>(std::lround(radius * mon->m_scale));
            R::addPassElement(ctx, makeUnique<CRectPassElement>(d));
        }

        void addTexture(Render::CRenderContext& ctx, const PHLMONITOR& mon, const SP<Render::ITexture>& tex, const CBox& box, float a, float radius, const CBox& clip) {
            CTexPassElement::SRenderData d;
            d.tex     = tex;
            d.box     = px(box, mon);
            d.a       = a;
            d.round   = static_cast<int>(std::lround(radius * mon->m_scale));
            d.clipBox = px(clip, mon);
            R::addPassElement(ctx, makeUnique<CTexPassElement>(std::move(d)));
        }

        void addLayers(Render::CRenderContext& ctx, const PHLMONITOR& mon, int layer, const Time::steady_tp& now) {
            for (const auto& ref : mon->m_layerSurfaceLayers[layer]) {
                const auto ls = ref.lock();
                if (!ls || !ls->mapped())
                    continue;
                (g_pHyprRenderer.get()->*SRendererAccess::layer())(ctx, ls, mon, now, false, false, false);
            }
        }

        // One tile (§7.2 items 3-10).
        void drawTile(Render::CRenderContext& ctx, const PHLMONITOR& mon, const STilePlan& tp, const SMonFrame& f) {
            const double   W  = mon->m_size.x;
            const float    S  = static_cast<float>(tp.box.w / W);
            if (S <= 0.0001F)
                return;
            const double   SC = mon->m_scale;
            const Vector2D B  = Vector2D{tp.box.x, tp.box.y} * SC / S; // the hints apply to pixel boxes: (p_px + B) * S (RR-02)
            const auto     WS = tp.ws.lock();
            const auto     WM = WS ? WS->m_monitor.lock() : nullptr;
            const Vector2D D  = WM ? WM->m_position - mon->m_position : Vector2D{}; // 0 on its own board (§7.3)
            const STheme&  th = g->assets.theme();

            // 3. shadow (a texture, stretched), 4. backdrop
            if (tp.shadowA > 0.002F)
                if (const auto& sh = g->assets.shadow())
                    addTexture(ctx, mon, sh, CBox{tp.box.x - kShadowPad, tp.box.y - kShadowPad + kShadowOffset, tp.box.w + 2 * kShadowPad, tp.box.h + 2 * kShadowPad},
                               tp.shadowA, 0, CBox{});
            addRect(ctx, mon, tp.box, th.bg, tp.radius);

            // 5. wallpaper: a texture, except the monitor's active tile, which shows the live layer 0
            if (!tp.liveWallpaper) {
                if (const auto tex = g->assets.wallpaper(tp.id, mon, tp.big && tp.box.w * 2 >= W))
                    addTexture(ctx, mon, tex, tp.box, tp.wallA, tp.radius, tp.box);
            } else {
                {
                    CTileHint    hint(ctx, B, S);
                    CNestedScope nested(ctx, mon);
                    addLayers(ctx, mon, 0, f.now);
                }
                if (tp.liveWallDim > 0.002F)
                    addRect(ctx, mon, tp.box, th.bg.modifyA(tp.liveWallDim), tp.radius);
            }

            // 6. this monitor's bottom layer (Omasense cards), live in every tile
            {
                CTileHint    hint(ctx, B, S);
                CNestedScope nested(ctx, mon);
                addLayers(ctx, mon, 1, f.now);
            }

            // 7. the windows; renderAllClientsForWorkspace pushes its own TRANSLATE/SCALE hint (F6),
            // 8. identity afterwards
            if (WS) {
                CIdentityAfter identity(ctx);
                CNestedScope   nested(ctx, mon);
                (g_pHyprRenderer.get()->*SRendererAccess::allClients())(ctx, mon, WS, f.now, Render::eSceneMode::WORKSPACE_WINDOWS, B - D * SC, S);
            }

            // 9. grey (M1: background at 0.45), 10. active-workspace frame
            if (tp.grey > 0.002F)
                addRect(ctx, mon, tp.box, th.bg.modifyA(0.45F * tp.grey), tp.radius);
            if (tp.frameA > 0.002F) {
                CBorderPassElement::SBorderData b;
                b.box        = px(tp.box, mon);
                b.grad1      = Config::CGradientValueData(th.green);
                b.a          = tp.frameA;
                b.round      = static_cast<int>(std::lround(tp.radius * mon->m_scale));
                b.borderSize = static_cast<int>(std::lround(kFrameWidth * mon->m_scale));
                b.outerRound = static_cast<int>(std::lround((tp.radius + kFrameWidth) * mon->m_scale));
                R::addPassElement(ctx, makeUnique<CBorderPassElement>(b));
            }
        }

        bool drawMonitor(Render::CRenderContext& ctx, const PHLMONITOR& mon, SMonFrame& f, eRenderStage stage) {
            if (ctx.m_renderingSnapshot || locked() || mon->isMirror())
                return false;
            const auto cpu0 = Time::steadyNow();
            planFrame(mon, f, f.t);
            const SFramePlan& p = f.plan;
            if (p.empty)
                return false;
            const bool timing  = timingBuffer() != nullptr;
            const int  pbBefore = timing ? countPreBlurs(ctx) : 0;

            // 1. scrim, unless the big tile covers the monitor
            if (!p.scrimCovered) {
                const int64_t blur = g->opt.backdropBlur.get();
                CRectPassElement::SRectData scrim;
                scrim.box   = px(CBox{0, 0, mon->m_size.x, mon->m_size.y}, mon);
                scrim.color = g->assets.theme().bg.modifyA(std::clamp(g->opt.scrimAlpha.get(), 0.F, 1.F));
                scrim.blur  = blur >= 1;
                scrim.xray  = blur == 2;
                R::addPassElement(ctx, makeUnique<CRectPassElement>(scrim));
            }
            // 2. no culling by Hyprland for the rest of this pass
            R::addPassElement(ctx, makeUnique<CNoSimplifyElement>());
            for (const STilePlan& tp : p.order)
                drawTile(ctx, mon, tp, f);

            ++g->draws;
            g->culledTiles += p.culled;
            if (timing) {
                const int pbAfter = countPreBlurs(ctx);
                if (pbAfter > pbBefore)
                    g->nestedPreBlurs += pbAfter - pbBefore;
                tlog("draw", "mon={} stage={} ctx_snap={} ctx_cap={} e={:.5f} tiles={} drawn={} culled={} scrim={} preblur_before={} preblur_after={} cpu_us={:.1f}",
                     mon->m_id, stage == RENDER_POST_WINDOWS ? "POST_WINDOWS" : "LAST_MOMENT", ctx.m_renderingSnapshot ? 1 : 0, ctx.m_renderingCapture ? 1 : 0, p.e,
                     p.tiles, p.order.size(), p.culled, p.scrimCovered ? 0 : 1, pbBefore, pbAfter, msBetween(cpu0, Time::steadyNow()) * 1000.F);
            }
            return true;
        }

        void onPresented(MONITORID id, const Time::steady_tp& t) {
            if (!g)
                return;
            const auto it = g->frames.find(id);
            if (it == g->frames.end())
                return;
            it->second.lastPresented = t;
            if (g->state != EState::CLOSED || Time::steadyNow() - g->closedAt < std::chrono::seconds(1))
                tlog("presented", "mon={} t={} state={}", id, ns(t), stateName(g->state));
        }
    }

    namespace render {
        void onStage(const Event::SRenderStageEvent& ev) {
            if (!g || g->inside > 0 || !ev.monitor)
                return;
            guarded("stage", [&] {
                if (ev.monitor->isMirror()) // renderMirrored copies the source's frame, overview included (RR-01)
                    return;
                auto& f = frameOf(ev.monitor);
                if (!f.presented)
                    attachMonitor(ev.monitor);
                switch (ev.stage) {
                    case RENDER_BEGIN: {
                        const auto now = Time::steadyNow();
                        const bool ctx = ev.context.has_value();
                        const bool snap = ctx && ev.context->get().m_renderingSnapshot;
                        const bool cap  = ctx && ev.context->get().m_renderingCapture;
                        f.now           = now;
                        f.t             = predictPresent(f, ev.monitor, now);
                        f.drawn         = false;
                        f.main          = ctx && !snap && !cap; // the watchdog counts main renders only
                        ++f.renders;
                        const bool closed = g->state == EState::CLOSED;
                        if (!closed && f.main)
                            ++g->framesSinceOpen;
                        tick(f.t);
                        if (!closed || g->state != EState::CLOSED || now - g->closedAt < std::chrono::seconds(1))
                            tlog("begin", "mon={} render={} ctx={} snap={} cap={} t={} lead_ms={:.3f} state={} e={:.5f}", ev.monitor->m_id, f.renders, ctx ? 1 : 0,
                                 snap ? 1 : 0, cap ? 1 : 0, ns(f.t), msBetween(now, f.t), stateName(g->state), g->state == EState::CLOSED ? 1.F : g->zoom.value(f.t));
                        break;
                    }
                    case RENDER_POST_WINDOWS:
                    case RENDER_LAST_MOMENT: {
                        if (!ev.context || f.drawn)
                            break;
                        f.drawn = true; // the stage fired (watchdog), drawn or not
                        if (g->state == EState::CLOSED)
                            break;
                        if (ev.stage == RENDER_LAST_MOMENT)
                            logOnce("lastmoment", "RENDER_POST_WINDOWS did not come on this render path; drawing at RENDER_LAST_MOMENT");
                        if (drawMonitor(ev.context->get(), ev.monitor, f, ev.stage)) {
                            g->drawnSinceOpen = true;
                            // RR-04: the solitary-client path recorded the software cursor before
                            // LAST_MOMENT; record it again on top (a no-op for a hardware cursor).
                            if (ev.stage == RENDER_LAST_MOMENT && g_pHyprRenderer->shouldRenderCursor()) {
                                CRegion all{0, 0, INT16_MAX, INT16_MAX};
                                Pointer::mgr()->renderSoftwareCursorsFor(ev.context->get(), ev.monitor, f.now, all);
                                ++g->cursorRedraws;
                            }
                        }
                        break;
                    }
                    case RENDER_POST: {
                        if (g->state == EState::CLOSED || locked())
                            break;
                        if (f.main)
                            f.postsWithoutDraw = f.drawn ? 0 : f.postsWithoutDraw + 1;
                        tlog("post", "mon={} main={} drawn={} state={}", ev.monitor->m_id, f.main ? 1 : 0, f.drawn ? 1 : 0, stateName(g->state));
                        if (f.postsWithoutDraw >= 2) {
                            markBroken("two frames without the draw stage");
                            break;
                        }
                        if (openish()) // the pump stops at CLOSING (§7.5)
                            live::pump(ev.monitor, Time::steadyNow(), false);
                        g_pHyprRenderer->damageMonitor(ev.monitor); // M1: every refresh is rendered while open
                        break;
                    }
                    default: break;
                }
            });
        }

        namespace {
            Desktop::Types::COverridableVar<bool>* noWobbleOf(const PHLWINDOW& w) {
                return w && w->m_ruleApplicator ? &w->m_ruleApplicator->noWobble() : nullptr;
            }

            std::vector<PHLWINDOWREF>::iterator findQuieted(const PHLWINDOW& w) {
                return std::ranges::find_if(g->quieted, [&](const PHLWINDOWREF& r) { return r.lock() == w; });
            }

            void quiet(const PHLWINDOW& w, const char* why) {
                auto* v = noWobbleOf(w);
                if (!v || findQuieted(w) != g->quieted.end())
                    return;
                if (v->hasValue() && v->getPriority() == Desktop::Types::PRIORITY_SET_PROP)
                    return; // a setprop of someone else's: theirs to keep
                v->set(true, Desktop::Types::PRIORITY_SET_PROP);
                std::erase_if(g->quieted, [](const PHLWINDOWREF& r) { return r.expired(); });
                g->quieted.emplace_back(w);
                tlog("quiet", "why={} windows={}", why, g->quieted.size());
            }
        }

        void onWindowClose(const PHLWINDOW& w) {
            if (g && g->state != EState::CLOSED)
                quiet(w, "close");
        }

        void onWindowOpen(const PHLWINDOW& w) {
            if (!g || !w)
                return;
            const auto it = findQuieted(w);
            if (it == g->quieted.end())
                return;
            if (auto* v = noWobbleOf(w))
                v->unset(Desktop::Types::PRIORITY_SET_PROP);
            g->quieted.erase(it);
            tlog("quiet", "why=open windows={}", g->quieted.size());
        }

        void quietClosingWindows() {
            for (const auto& w : Desktop::windowState()->windows())
                if (w && !w->mapped())
                    quiet(w, "fading");
        }

        void releaseQuieted() noexcept {
            try {
                for (const auto& r : g->quieted)
                    if (auto* v = noWobbleOf(r.lock()))
                        v->unset(Desktop::Types::PRIORITY_SET_PROP);
                g->quieted.clear();
            } catch (...) {}
        }

        void attachMonitor(const PHLMONITOR& mon) {
            if (!g || !mon)
                return;
            auto&           f  = frameOf(mon);
            const MONITORID id = mon->m_id;
            f.presented        = hooks::listener(mon->m_events.presented.listen([id](const Time::steady_tp& t) {
                if (g)
                    guarded("presented", [&] { onPresented(id, t); });
            }));
            if (f.plan.order.capacity() < kMaxTiles)
                f.plan.order.reserve(kMaxTiles);
        }

        void detachMonitor(const PHLMONITOR& mon) {
            if (!g || !mon)
                return;
            onMonitorRemoved(mon); // drops the frame data (its presented listener too)
            g->assets.dropMonitor(mon->m_id);
        }

        std::string dump() {
            std::string out = std::format("state={} serial={} broken={} e_now={:.5f} toggles={} draws={} nested_preblurs={} culled={} closed_pending={} announced={} "
                                          "cursor_redraws={}\n",
                                          stateName(g->state), g->serial, g->broken ? 1 : 0, g->state == EState::CLOSED ? 1.F : g->zoom.value(Time::steadyNow()),
                                          g->toggles, g->draws, g->nestedPreBlurs, g->culledTiles, g->closedPending ? 1 : 0, g->announced ? 1 : 0, g->cursorRedraws);
            const std::string& shape = (*Pointer::Cursor::overrideController).*cursorShapeMember(SCursorShapeTag{});
            std::format_to(std::back_inserter(out), "selection mon={} ws={} index={} shown={} cursor_override={}\n", g->sel.monitor, g->sel.workspace, g->sel.lastIndex,
                           g->sel.shown ? 1 : 0, shape.empty() ? std::string{"-"} : shape);
            out += live::describe();
            out += input::describe();
            out += reorder::describe();
            out += g->assets.describe();
            out += hooks::describe();
            for (const auto& m : State::monitorState()->monitors()) {
                if (!m)
                    continue;
                const auto it = g->frames.find(m->m_id);
                std::format_to(std::back_inserter(out), "monitor id={} name={} pos={},{} size={}x{} scale={} active={}\n", m->m_id, m->m_name, m->m_position.x, m->m_position.y,
                               m->m_size.x, m->m_size.y, m->m_scale, m->m_activeWorkspace && m->m_activeWorkspace->numberedID() ? (int64_t)*m->m_activeWorkspace->numberedID() : -1);
                SBoard b;
                buildBoard(m, b);
                const SLayout L = layoutFor(std::max(1, b.n), m->m_size.x, m->m_size.y, g->assets.theme().k);
                std::format_to(std::back_inserter(out), "  board n={} cols={} rows={} tile={}x{} gap={} grid={},{}\n", b.n, L.cols, L.rows, L.tileW, L.tileH, L.gap, L.x0, L.y0);
                for (int i = 0; i < b.n; ++i) {
                    const CBox tb = tileBox(L, i);
                    std::format_to(std::back_inserter(out), "  tile index={} ws={} exists={} active={} mosaic={:.1f},{:.1f},{:.1f},{:.1f}\n", i, b.tiles[i].id, b.tiles[i].ws ? 1 : 0,
                                   i == b.active ? 1 : 0, tb.x, tb.y, tb.w, tb.h);
                }
                if (it == g->frames.end())
                    continue;
                const auto& p = it->second.plan;
                std::format_to(std::back_inserter(out), "  last_plan e={:.5f} drawn={} culled={} scrim={}\n", p.e, p.order.size(), p.culled, p.scrimCovered ? 0 : 1);
                for (const auto& tp : p.order)
                    std::format_to(std::back_inserter(out), "  drawn ws={} big={} box={:.1f},{:.1f},{:.1f},{:.1f} r={:.1f} shadow={:.2f} frame={:.2f} grey={:.2f} live_wall={} wall_a={:.3f}\n", tp.id,
                                   tp.big ? 1 : 0, tp.box.x, tp.box.y, tp.box.w, tp.box.h, tp.radius, tp.shadowA, tp.frameA, tp.grey, tp.liveWallpaper ? 1 : 0,
                                   tp.liveWallpaper ? 1 - tp.liveWallDim : tp.wallA);
            }
            return out;
        }
    }
}
