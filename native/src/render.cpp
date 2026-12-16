#include "render.hpp"
#include <hyprland/src/desktop/rule/windowRule/WindowRuleApplicator.hpp>
#include <hyprland/src/desktop/rule/layerRule/LayerRuleApplicator.hpp>
#include <hyprland/src/render/pass/SurfacePassElement.hpp>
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
        Render::CRenderPass& currentPassOf(Render::CRenderContext& ctx) {
            return ctx.m_currentPass ? *ctx.m_currentPass : ctx.m_pass; // as IHyprRenderer::addPassElement
        }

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
        // Debug only (debug_timing): the elements of the frame's pass that will blur live (what
        // the driver thread and the GPU pay for, §7.6), counted at RENDER_LAST_MOMENT, when the
        // top layers and the cursor are in. Read-only, same access as above.
        int countLiveBlurs(Render::CRenderContext& ctx) {
            int  n     = 0;
            auto count = [&](Render::CRenderPass& pass) {
                for (const auto& d : pass.*passElementsMember(SPassElementsTag{}))
                    if (d.element && d.element->needsLiveBlur(ctx))
                        ++n;
            };
            count(ctx.m_pass);
            if (ctx.m_currentPass && ctx.m_currentPass != &ctx.m_pass)
                count(*ctx.m_currentPass);
            return n;
        }

        size_t passSize(Render::CRenderContext& ctx) {
            return (currentPassOf(ctx).*passElementsMember(SPassElementsTag{})).size();
        }

        // The big tile while it grows or shrinks: its layers' live blur weighed by w (0..1). On
        // the surface elements our own layer call added (from index FROM on), never on others:
        // fadeAlpha takes w and alpha is divided by w, so the surface itself keeps the alpha it
        // had (ALPHA = alpha * fadeAlpha), while Hyprland passes fadeAlpha on as the blur strength
        // (blurA, ElementRenderer.cpp:343): Kawase scales the blur radius by it (Kawase.cpp:177)
        // and the backdrop is drawn at blurA times its alpha (OpenGL.cpp:1955). So the radius and
        // the backdrop's alpha both grow with w, as in Hyprland's own fades; continuous, and
        // exact at w = 1.
        int weighBlur(Render::CRenderContext& ctx, size_t from, float w) {
            auto& els = currentPassOf(ctx).*passElementsMember(SPassElementsTag{});
            int   n   = 0;
            for (size_t i = from; i < els.size(); ++i) {
                auto& d = els[i];
                if (!d.element || d.element->type() != EK_SURFACE)
                    continue;
                auto& data = static_cast<CSurfacePassElement*>(d.element.get())->m_data;
                if (!data.blur || data.fadeAlpha <= 0 || (data.texture && data.texture->m_opaque && data.alpha * data.fadeAlpha >= 1))
                    continue; // an opaque surface at full alpha never blurs (SurfacePassElement.cpp:87)
                data.alpha /= w; // ALPHA = alpha * fadeAlpha stays; blurA = fadeAlpha takes w
                data.fadeAlpha *= w;
                ++n;
            }
            return n;
        }
    }

    // ---------------------------------------------------------------- layer blur off (§7.6)

    namespace {
        // Turns the blur rule of mon's layer surfaces of one layer (0 background, 1 bottom) off
        // at the setprop level, the slot's content saved into OUT. shouldBlur() reads the rule
        // (LayerSurface.cpp:520-530) and renderLayer() reads shouldBlur() once per call
        // (Renderer.cpp:1047), so the elements a call adds while it is off draw without live
        // blur; nothing else reads it during a render (LayerFadeout reads it at an unmap). A
        // surface with ext-background-effect is not ruled by it and keeps its blur.
        void blurOff(const PHLMONITOR& mon, int layer, std::vector<SBlurSaved>& out) {
            for (const auto& ref : mon->m_layerSurfaceLayers[layer]) {
                const auto ls = ref.lock();
                if (!ls || !ls->m_ruleApplicator)
                    continue;
                auto& v = ls->m_ruleApplicator->blur();
                if (!v.valueOrDefault())
                    continue; // not blurred: nothing to take back
                std::optional<bool> prev;
                if (v.hasValue() && v.getPriority() == Desktop::Types::PRIORITY_SET_PROP)
                    prev = v.value();
                v.set(false, Desktop::Types::PRIORITY_SET_PROP);
                out.push_back(SBlurSaved{.ls = ls, .setProp = prev});
                ++g->blurOffs;
            }
        }

        // Puts every saved slot back as it was, in reverse order (a surface saved twice ends
        // with its first, original content).
        void blurRestore(std::vector<SBlurSaved>& saved) noexcept {
            try {
                for (auto it = saved.rbegin(); it != saved.rend(); ++it)
                    if (const auto ls = it->ls.lock(); ls && ls->m_ruleApplicator)
                        ls->m_ruleApplicator->blur().matchOptional(it->setProp, Desktop::Types::PRIORITY_SET_PROP);
            } catch (...) { g->broken = true; }
            saved.clear();
        }

        // Around one of our layer calls in a tile: the layer's blur off, back when it ends.
        class CBlurOffScope {
          public:
            CBlurOffScope(const PHLMONITOR& mon, int layer, bool on) {
                if (on)
                    blurOff(mon, layer, m_saved);
            }
            ~CBlurOffScope() {
                blurRestore(m_saved);
            }
            CBlurOffScope(const CBlurOffScope&)            = delete;
            CBlurOffScope& operator=(const CBlurOffScope&) = delete;
            size_t count() const {
                return m_saved.size();
            }

          private:
            std::vector<SBlurSaved> m_saved;
        };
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

        // With hide_no_screen_share 1 (D16; off by default, the user's choice), the windows and
        // layer surfaces of a noScreenShare rule never show in a tile, on any
        // path (design M2 §7, D16): a monitor screencopy copies the presented frame, tiles
        // included. Their surfaces are dropped from the pass (DISCARD) and a black box stands in
        // at alpha a, as Hyprland's own monitor share does for a visible one
        // (ScreenshareFrame.cpp:286-320). The big tile does the same until it is full screen
        // (kNssShowE), where Hyprland's own box covers the window in a capture: a fade with e
        // showed the window at intensity e in a capture taken during the zoom (review rvbpic).
        // Called after each part of the tile (layers 0 and 1, windows), so a box keeps its
        // place in the stack.
        constexpr float kNssShowE = 0.999F;

        int hideNoShare(Render::CRenderContext& ctx, const PHLMONITOR& mon, size_t from, const PHLMONITOR& WM, const Vector2D& origin, float s, float a, bool discard) {
            if (g->opt.hideNoShare.get() == 0)
                return 0; // D16: the user chose to see them (hide_no_screen_share 0, the default)
            auto&                  els = currentPassOf(ctx).*passElementsMember(SPassElementsTag{});
            std::vector<PHLWINDOW> hidden;
            std::vector<PHLLS>     hiddenLs;
            for (size_t i = from; i < els.size(); ++i) {
                auto& d = els[i];
                if (!d.element || d.element->type() != EK_SURFACE)
                    continue;
                const auto& sd = static_cast<CSurfacePassElement*>(d.element.get())->m_data;
                const auto& w  = sd.pWindow;
                const auto& ls = sd.pLS;
                const bool  wNss = w && w->m_ruleApplicator && w->m_ruleApplicator->noScreenShare().valueOrDefault();
                const bool  lNss = !w && ls && ls->m_ruleApplicator && ls->m_ruleApplicator->noScreenShare().valueOrDefault();
                if (!wNss && !lNss)
                    continue;
                if (discard)
                    d.discard = true;
                if (wNss && std::ranges::find(hidden, w) == hidden.end())
                    hidden.push_back(w);
                if (lNss && std::ranges::find(hiddenLs, ls) == hiddenLs.end())
                    hiddenLs.push_back(ls);
            }
            if (a > 0.002F) {
                for (const auto& w : hidden) {
                    const CBox     b = w->getWindowMainSurfaceBox();
                    const Vector2D p = WM ? b.pos() - WM->m_position : b.pos();
                    addRect(ctx, mon, CBox{origin + p * s, b.size() * s}, CHyprColor(0, 0, 0, a), 0);
                }
                for (const auto& ls : hiddenLs) {
                    const CBox b = ls->m_geometry;
                    addRect(ctx, mon, CBox{origin + (b.pos() - mon->m_position) * s, b.size() * s}, CHyprColor(0, 0, 0, a), 0);
                }
            }
            return static_cast<int>(hidden.size() + hiddenLs.size());
        }

        // Steps 5-8 of a tile (§7.2) at scale s, its top-left at `origin` (logical): the tile
        // itself on the direct path, or a picture's canvas (tile pictures, tilefb.hpp: origin 0,
        // radius 0, the rest look: wallpaper at 0.9, cards from the opening's snapshot).
        struct SContent {
            float    s = 1;
            Vector2D origin;
            float    radius = 0;
            bool     canvas = false;
            bool     bigCanvas = false; // the big tile through its positioned canvas (tilefb::drawBig)
        };

        void content(Render::CRenderContext& ctx, const PHLMONITOR& mon, const STilePlan& tp, const SMonFrame& f, const SContent& c) {
            const double   W  = mon->m_size.x;
            const double   SC = mon->m_scale;
            const float    s  = c.s;
            const Vector2D B  = c.origin * SC / s; // the hints apply to pixel boxes: (p_px + B) * s (RR-02)
            const auto     WS = tp.ws.lock();
            const auto     WM = WS ? WS->m_monitor.lock() : nullptr;
            const Vector2D D  = WM ? WM->m_position - mon->m_position : Vector2D{}; // 0 on its own board (§7.3)
            const STheme&  th = g->assets.theme();
            const CBox     box = c.canvas ? CBox{c.origin, Vector2D{W * s, mon->m_size.y * s}} : tp.box;
            const float    wallA = c.canvas ? 0.9F : tp.wallA;
            const float    dim   = c.canvas ? (tp.liveWallpaper ? 0.1F : 0.F) : tp.liveWallDim;

            // Layers 0 and 1 in a small tile draw without their live blur (§7.6, §8.5): each
            // blurred surface would blur the whole screen behind it again at full size (about 1.2
            // ms of GPU and of driver-thread CPU each per output frame with blur 12 x 4; 5-6
            // tiles per output halved the frame rate on 3 outputs), and what it frosts is the
            // scrim and the neighbours behind the tile, not the tile's own wallpaper. In a
            // picture the cards are frosted from the tile's own wallpaper instead (tilefb.hpp).
            // The big tile keeps it, weighed by tp.blurW: in full with frosted pictures (the
            // look is frosted at both ends of the zoom), else by e (Round A: its cards frost in
            // as it grows and out as it shrinks). Below 1 % the blur is not drawn at all.
            // In the big tile's canvas with frosted pictures its cards are frosted from its own
            // wallpaper too (tilefb::addBigCards): Hyprland's live blur at the tile's scale
            // reached past the tile into the scrim and the neighbours, so the cards went about a
            // quarter darker, with seams, for the whole zoom (review rvbpic).
            const bool bigFrost = c.bigCanvas && tilefb::bigFullBlur();
            const bool unblur   = c.canvas || bigFrost || !tp.big || tp.blurW < 0.01F;
            // noScreenShare boxes (hideNoShare): opaque, surfaces dropped, until the big tile is full screen
            const bool  nssShown = tp.big && !c.canvas && tp.e >= kNssShowE;
            const float nssA     = nssShown ? 0.F : 1.F;

            if (c.canvas)
                addRect(ctx, mon, box, th.bg, 0); // the backdrop under the 0.9 wallpaper, as on the direct path

            // 5. wallpaper: a texture, except the monitor's active tile, which shows the live layer 0
            if (!tp.liveWallpaper) {
                if (const auto tex = g->assets.wallpaper(tp.id, mon, c.canvas || (tp.big && box.w * 2 >= W))) // canvases: the full-size texture when it is there (tilefb stamps it)
                    addTexture(ctx, mon, tex, box, wallA, c.radius, box);
            } else {
                {
                    CTileHint     hint(ctx, B, s);
                    CNestedScope  nested(ctx, mon);
                    CBlurOffScope off(mon, 0, unblur);
                    const size_t  before = passSize(ctx);
                    addLayers(ctx, mon, 0, f.now);
                    if (!unblur && tp.blurW < 1)
                        weighBlur(ctx, before, tp.blurW);
                    hideNoShare(ctx, mon, before, nullptr, c.origin, s, nssA, !nssShown);
                }
                if (dim > 0.002F)
                    addRect(ctx, mon, box, th.bg.modifyA(dim), c.radius);
            }

            // 6. this monitor's bottom layer (Omasense cards): live, or in a picture the
            // opening's snapshot with its frost
            if (!c.canvas || !tilefb::addCards(ctx, mon, tp, s)) {
                CBlurOffScope off(mon, 1, unblur);
                auto          live = [&](Render::CRenderContext& cx) {
                    CTileHint    hint(cx, B, s);
                    CNestedScope nested(cx, mon);
                    const size_t before = passSize(cx);
                    addLayers(cx, mon, 1, f.now);
                    if (!unblur && tp.blurW < 1)
                        weighBlur(cx, before, tp.blurW);
                    hideNoShare(cx, mon, before, nullptr, c.origin, s, nssA, !nssShown);
                };
                // frosted only when some card has a blur rule (the cards' alpha is the frost's mask)
                if (!(bigFrost && off.count() > 0 && tilefb::addBigCards(ctx, mon, tp, live)))
                    live(ctx);
            }

            // 7. the windows; renderAllClientsForWorkspace pushes its own TRANSLATE/SCALE hint (F6),
            // 8. identity afterwards
            if (WS) {
                const size_t before = passSize(ctx);
                {
                    CIdentityAfter identity(ctx);
                    CNestedScope   nested(ctx, mon);
                    (g_pHyprRenderer.get()->*SRendererAccess::allClients())(ctx, mon, WS, f.now, Render::eSceneMode::WORKSPACE_WINDOWS, B - D * SC, s);
                }
                hideNoShare(ctx, mon, before, WM, c.origin, s, nssA, !nssShown);
            }
        }

        // One tile (§7.2 items 3-10).
        void drawTile(Render::CRenderContext& ctx, const PHLMONITOR& mon, const STilePlan& tp, const SMonFrame& f, const tilefb::SDecision& d) {
            const double   W  = mon->m_size.x;
            const float    S  = static_cast<float>(tp.box.w / W);
            if (S <= 0.0001F)
                return;
            const STheme&  th = g->assets.theme();

            // 3. shadow (a texture, stretched), 4. backdrop
            if (tp.shadowA > 0.002F)
                if (const auto& sh = g->assets.shadow())
                    addTexture(ctx, mon, sh, CBox{tp.box.x - kShadowPad, tp.box.y - kShadowPad + kShadowOffset, tp.box.w + 2 * kShadowPad, tp.box.h + 2 * kShadowPad},
                               tp.shadowA, 0, CBox{});
            addRect(ctx, mon, tp.box, th.bg, tp.radius);

            // 5-8: the tile's picture (tilefb.hpp), or the big tile through its positioned
            // canvas, with its picture over it near the slot, or the direct path
            const auto     it   = d.mode.find(tp.id);
            // WARM (the big tile's picture, made for the OPEN hand-over) renders from the warm list
            const auto     mode = it == d.mode.end() || it->second == tilefb::WARM ? tilefb::DIRECT : it->second;
            const Vector2D pos{tp.box.x, tp.box.y};
            bool           done = mode != tilefb::DIRECT && tilefb::drawPicture(ctx, mon, tp, d, mode, [&](Render::CRenderContext& c, const STilePlan& t, float s) {
                content(c, mon, t, f, SContent{.s = s, .canvas = true});
            });
            if (!done && tp.big && S < 0.9999F &&
                tilefb::drawBig(ctx, mon, tp, [&](Render::CRenderContext& c) { content(c, mon, tp, f, SContent{.s = S, .origin = pos, .bigCanvas = true}); })) {
                tilefb::drawOverlay(ctx, mon, tp, tilefb::overlayAlpha(tp.e));
                done = true;
            }
            if (!done)
                content(ctx, mon, tp, f, SContent{.s = S, .origin = pos, .radius = tp.radius});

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
            // tile pictures (tilefb.hpp): what each tile draws from, the opening's card
            // snapshot first, then the tiles, then the pictures of tiles under the big tile
            tilefb::SDecision& dec = f.pictures;
            tilefb::decide(ctx, mon, f, dec);
            tilefb::addSnapshot(ctx, mon, dec, [&](Render::CRenderContext& c, float s) {
                CTileHint     hint(c, Vector2D{}, s);
                CNestedScope  nested(c, mon);
                CBlurOffScope off(mon, 1, true);
                const size_t  before = passSize(c);
                addLayers(c, mon, 1, f.now);
                hideNoShare(c, mon, before, nullptr, Vector2D{}, s, 1.F, true);
            });
            if (p.insertBar) // a tile dragged in from another monitor goes in here (reorder.cpp); in a gap, under the dragged copy
                addRect(ctx, mon, *p.insertBar, g->assets.theme().green, static_cast<float>(p.insertBar->w / 2));
            for (const STilePlan& tp : p.order)
                drawTile(ctx, mon, tp, f, dec);
            for (const int i : dec.warm)
                tilefb::drawPicture(ctx, mon, f.scratch[i], dec, tilefb::WARM, [&](Render::CRenderContext& c, const STilePlan& t, float s) {
                    content(c, mon, t, f, SContent{.s = s, .canvas = true});
                });

            ++g->draws;
            g->culledTiles += p.culled;
            if (timing) {
                const int pbAfter = countPreBlurs(ctx);
                if (pbAfter > pbBefore)
                    g->nestedPreBlurs += pbAfter - pbBefore;
                // Per tile, for the tests (T10): the draw order (QML's z), every zoom that is not
                // 1, the big tile's blur weight.
                std::string order, zs;
                float       blurW   = -1;
                int         bigFull = -1; // the big tile's wallpaper: 1 full-size texture, 0 quarter-size, -1 live or none
                CBox        bigBox{};
                std::string picModes; // per drawn tile, its picture mode (tilefb::EMode, T12)
                for (const STilePlan& tp : p.order) {
                    std::format_to(std::back_inserter(order), "{}{}{}", order.empty() ? "" : ",", tp.id, tp.big ? "b" : (tp.active ? "a" : ""));
                    if (std::abs(tp.z - 1.F) > 1e-5F)
                        std::format_to(std::back_inserter(zs), "{}{}:{:.5f}", zs.empty() ? "" : ",", tp.id, tp.z);
                    const auto pm = f.pictures.mode.find(tp.id);
                    std::format_to(std::back_inserter(picModes), "{}{}:{}", picModes.empty() ? "" : ",", tp.id, pm == f.pictures.mode.end() ? 0 : static_cast<int>(pm->second));
                    if (tp.big) {
                        bigBox = tp.box;
                        blurW = tp.blurW;
                        if (!tp.liveWallpaper && tp.box.w * 2 >= mon->m_size.x)
                            bigFull = g->assets.hasFull(tp.id, mon) ? 1 : 0;
                    }
                }
                tlog("draw", "mon={} stage={} ctx_snap={} ctx_cap={} e={:.5f} tiles={} drawn={} culled={} scrim={} preblur_before={} preblur_after={} cpu_us={:.1f} "
                             "render={} t={} sel={} order={} zs={} blur_w={:.3f} desk_off={} big_full={} blur_full={} pics={} big_box={:.2f},{:.2f},{:.2f},{:.2f}",
                     mon->m_id, stage == RENDER_POST_WINDOWS ? "POST_WINDOWS" : "LAST_MOMENT", ctx.m_renderingSnapshot ? 1 : 0, ctx.m_renderingCapture ? 1 : 0, p.e,
                     p.tiles, p.order.size(), p.culled, p.scrimCovered ? 0 : 1, pbBefore, pbAfter, msBetween(cpu0, Time::steadyNow()) * 1000.F, f.renders, ns(f.t),
                     g->sel.shown && g->sel.monitor == mon->m_id ? static_cast<int64_t>(g->sel.workspace) : -1, order, zs.empty() ? "-" : zs, blurW, f.deskOffs, bigFull, tilefb::bigFullBlur() ? 1 : 0, picModes, bigBox.x, bigBox.y, bigBox.w, bigBox.h);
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
                        blurRestore(f.deskBlurOff); // a render that never reached its restore (none known)
                        const auto now = Time::steadyNow();
                        const bool ctx = ev.context.has_value();
                        const bool snap = ctx && ev.context->get().m_renderingSnapshot;
                        const bool cap  = ctx && ev.context->get().m_renderingCapture;
                        f.now           = now;
                        f.t             = predictPresent(f, ev.monitor, now);
                        f.drawn         = false;
                        f.main          = ctx && !snap && !cap; // the watchdog counts main renders only
                        f.deskOffs      = 0;
                        ++f.renders;
                        const bool closed = g->state == EState::CLOSED;
                        if (!closed && f.main)
                            ++g->framesSinceOpen;
                        tick(f.t);
                        // The desktop's own layers 0 and 1, drawn before our tiles, lie under the
                        // scrim (or the big tile): their live blur only costs (§7.6). Their blur
                        // rule is off from here until POST_WINDOWS, after Hyprland's layer calls;
                        // only for a render we draw over (the same test as drawMonitor). Not while
                        // the big tile covers the output (the open's first frame, the close's last
                        // ones and the cover): a pre-blur made in a render without their blur
                        // (translucent windows, the xray scrim) would show in the big tile's
                        // windows, so the next covered render makes it again from the blurred
                        // layers and the handover stays exact (T5).
                        if (ctx && !snap && g->state != EState::CLOSED && !locked() && !ev.monitor->isMirror()) {
                            planFrame(ev.monitor, f, f.t);
                            if (!f.plan.empty && !f.plan.scrimCovered) {
                                blurOff(ev.monitor, 0, f.deskBlurOff);
                                blurOff(ev.monitor, 1, f.deskBlurOff);
                                f.deskOffs = static_cast<int>(f.deskBlurOff.size());
                                if (!f.deskBlurOff.empty()) {
                                    g->deskUnblurred = true;
                                    f.preBlurStale   = true;
                                }
                            } else if (!f.plan.empty && std::exchange(f.preBlurStale, false))
                                ev.monitor->m_blurFBDirty = true;
                        }
                        if (!closed || g->state != EState::CLOSED || now - g->closedAt < std::chrono::seconds(1))
                            tlog("begin", "mon={} render={} ctx={} snap={} cap={} t={} lead_ms={:.3f} state={} e={:.5f}", ev.monitor->m_id, f.renders, ctx ? 1 : 0,
                                 snap ? 1 : 0, cap ? 1 : 0, ns(f.t), msBetween(now, f.t), stateName(g->state), g->state == EState::CLOSED ? 1.F : g->zoom.value(f.t));
                        break;
                    }
                    case RENDER_POST_WINDOWS:
                    case RENDER_LAST_MOMENT: {
                        if (ev.stage == RENDER_LAST_MOMENT && ev.context && f.main && g->state != EState::CLOSED)
                            tilefb::gpuMark(ev.monitor, true); // debug_gpu: the pass renders between here and POST
                        blurRestore(f.deskBlurOff); // Hyprland's layer calls of this render are done
                        if (ev.stage == RENDER_LAST_MOMENT && ev.context && timingBuffer() &&
                            (g->state != EState::CLOSED || Time::steadyNow() - g->closedAt < std::chrono::seconds(1)))
                            tlog("blurs", "mon={} render={} live={} state={}", ev.monitor->m_id, f.renders, countLiveBlurs(ev.context->get()), stateName(g->state));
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
                        blurRestore(f.deskBlurOff);
                        if (g->state == EState::CLOSED || locked())
                            break;
                        if (f.main)
                            tilefb::gpuMark(ev.monitor, false);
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

        void releaseBlurOffs() noexcept {
            try {
                for (auto& [id, f] : g->frames)
                    blurRestore(f.deskBlurOff);
            } catch (...) {}
        }

        void blurBack() noexcept {
            try {
                if (!std::exchange(g->deskUnblurred, false))
                    return;
                // A pre-blur that ran during the overview (a layer 0/1 commit made it dirty)
                // holds the desktop's layers without their blur; the next render makes it again.
                for (const auto& m : State::monitorState()->monitors())
                    if (m)
                        m->m_blurFBDirty = true;
                tlog("blurback", "monitors={}", State::monitorState()->monitors().size());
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
            if (const auto it = g->frames.find(mon->m_id); it != g->frames.end())
                blurRestore(it->second.deskBlurOff);
            onMonitorRemoved(mon); // drops the frame data (its presented listener too)
            tilefb::dropMonitor(mon->m_id);
            g->assets.dropMonitor(mon->m_id);
        }

        std::string dump() {
            std::string out = std::format("state={} serial={} broken={} e_now={:.5f} toggles={} draws={} nested_preblurs={} culled={} closed_pending={} announced={} "
                                          "cursor_redraws={} blur_offs={} blur_held={}\n",
                                          stateName(g->state), g->serial, g->broken ? 1 : 0, g->state == EState::CLOSED ? 1.F : g->zoom.value(Time::steadyNow()),
                                          g->toggles, g->draws, g->nestedPreBlurs, g->culledTiles, g->closedPending ? 1 : 0, g->announced ? 1 : 0, g->cursorRedraws,
                                          g->blurOffs, std::ranges::fold_left(g->frames, size_t{0}, [](size_t n, const auto& kv) { return n + kv.second.deskBlurOff.size(); }));
            const std::string& shape = (*Pointer::Cursor::overrideController).*cursorShapeMember(SCursorShapeTag{});
            std::format_to(std::back_inserter(out), "selection mon={} ws={} index={} shown={} cursor_override={}\n", g->sel.monitor, g->sel.workspace, g->sel.lastIndex,
                           g->sel.shown ? 1 : 0, shape.empty() ? std::string{"-"} : shape);
            out += live::describe();
            out += input::describe();
            out += reorder::describe();
            out += g->assets.describe();
            out += tilefb::dump();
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
                    std::format_to(std::back_inserter(out), "  drawn ws={} big={} box={:.1f},{:.1f},{:.1f},{:.1f} r={:.1f} shadow={:.2f} frame={:.2f} grey={:.2f} live_wall={} wall_a={:.3f} z={:.4f}\n", tp.id,
                                   tp.big ? 1 : 0, tp.box.x, tp.box.y, tp.box.w, tp.box.h, tp.radius, tp.shadowA, tp.frameA, tp.grey, tp.liveWallpaper ? 1 : 0,
                                   tp.liveWallpaper ? 1 - tp.liveWallDim : tp.wallA, tp.z);
            }
            return out;
        }
    }
}
