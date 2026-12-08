#include "tilefb.hpp"
#include <hyprland/src/render/OpenGL.hpp>
#include <hyprland/src/desktop/view/window/WindowPresentation.hpp>
#include <hyprland/src/desktop/view/Popup.hpp>
#include <hyprland/src/render/pass/ClearPassElement.hpp>
#include <hyprland/src/render/pass/SurfacePassElement.hpp>
#include <hyprland/src/desktop/rule/windowRule/WindowRuleApplicator.hpp>
#include <hyprland/src/desktop/rule/layerRule/LayerRuleApplicator.hpp>
#include <hyprland/src/animation/AnimationManager.hpp>
#include <GLES3/gl32.h>
#include <unordered_set>
#include "access.hpp"
#include "state.hpp"
#include "guard.hpp"

OMASPACES_NS {
    // The private element list of a pass (same access rule as render.cpp's pre-blur count).
    struct STfbPassTag {
        friend auto tfbPassMember(STfbPassTag);
    };
    template <auto MEMBER>
    struct STfbPassAccess {
        friend auto tfbPassMember(STfbPassTag) {
            return MEMBER;
        }
    };
    template struct STfbPassAccess<&Render::CRenderPass::m_passElements>;

    namespace tilefb {
        namespace {
            using R = Render::IHyprRenderer;

            // The overlay of the big tile's picture ends at this zoom (design §6.5): at the
            // slot (e = 0) the canvas is covered by the picture it becomes at OPEN, and from
            // e = kOverlayE on only the canvas is drawn. With the default curves that is about
            // the last 130 ms of an open and the first 20 ms of a close.
            constexpr float kOverlayE = 0.1F;
            // The frost's size: a quarter of the monitor (Hyprland's blur at 12 x 4 leaves
            // nothing finer).
            constexpr double kFrostDiv = 4;
            // Card pixels below this alpha are not frosted (QML's widgetsGlass threshold).
            constexpr float kCardAlpha = 0.05F;

            SState& S() {
                return g->tilefb;
            }

            void mix(uint64_t& h, uint64_t v) {
                h ^= v + 0x9e3779b97f4a7c15ULL + (h << 6) + (h >> 2);
            }
            uint64_t q(double v, double step) {
                return static_cast<uint64_t>(static_cast<int64_t>(std::lround(v / step)));
            }

            void track(uint64_t& h, CWLSurfaceResource* s) {
                auto& t = S().tracks[s];
                if (!t.commit) {
                    t.commit = s->m_events.commit.listen([s] {
                        if (!g)
                            return;
                        if (auto it = S().tracks.find(s); it != S().tracks.end())
                            ++it->second.n;
                    });
                    t.destroy = s->m_events.destroy.listen([s] {
                        if (!g)
                            return;
                        if (auto it = S().tracks.find(s); it != S().tracks.end())
                            it->second.dead = true;
                    });
                }
                mix(h, reinterpret_cast<uintptr_t>(s));
                mix(h, t.n);
            }

            // The commit counters of a surface tree (subsurfaces included).
            void commits(uint64_t& h, const SP<CWLSurfaceResource>& root) {
                if (!root)
                    return;
                root->breadthfirst([&h](SP<CWLSurfaceResource> s, const Vector2D&, void*) { track(h, s.get()); }, nullptr);
            }

            void pruneTracks() {
                std::erase_if(S().tracks, [](const auto& kv) { return kv.second.dead; });
            }

            // D16: only with hide_no_screen_share (the user's choice: shown by default).
            bool noShare(const PHLWINDOW& w) {
                return g->opt.hideNoShare.get() != 0 && w && w->m_ruleApplicator && w->m_ruleApplicator->noScreenShare().valueOrDefault();
            }
            bool noShare(const PHLLS& ls) {
                return g->opt.hideNoShare.get() != 0 && ls && ls->m_ruleApplicator && ls->m_ruleApplicator->noScreenShare().valueOrDefault();
            }

            // Windows with a running animation (position, size, alpha, dim, border colour and
            // angle, shadow: every animated variable Hyprland made for the window or one of its
            // decorations), collected once per decide(). Their tiles' stamps change on every
            // frame while it runs, so the busy-tile re-render (hz-capped) follows it, and the
            // stamp of the settled state differs from the last one rendered, so one more render
            // shows the end state. The rest of the stamp quantises the box and leaves the
            // border out: a picture rendered on the event's first frame stayed at that state
            // (review rvbpic: a focus fade or a move froze for the whole opening).
            std::unordered_set<const void*> g_busy;
            uint64_t                        g_busyTick = 0;

            void collectBusy() {
                g_busy.clear();
                ++g_busyTick;
                const auto& m = Animation::mgr();
                if (!m)
                    return;
                for (const auto& wv : m->m_vActiveAnimatedVariables) {
                    // the variables are owned by unique pointers: read through the weak one, never lock() it
                    if (wv.expired())
                        continue;
                    auto* v = wv.get();
                    if (!v || !v->isBeingAnimated())
                        continue;
                    PHLWINDOW w;
                    switch (v->m_Type) {
                        case AVARTYPE_FLOAT: w = static_cast<CAnimatedVariable<float>*>(v)->m_Context.pWindow.lock(); break;
                        case AVARTYPE_VECTOR: w = static_cast<CAnimatedVariable<Vector2D>*>(v)->m_Context.pWindow.lock(); break;
                        case AVARTYPE_COLOR: w = static_cast<CAnimatedVariable<CHyprColor>*>(v)->m_Context.pWindow.lock(); break;
                        default: break;
                    }
                    if (w)
                        g_busy.insert(w.get());
                }
            }

            Vector2D storedSize(const PHLMONITOR& mon, const SFramePlan& p) {
                return Vector2D{std::max(1.0, std::round(p.layout.tileW * mon->m_scale * 2)), std::max(1.0, std::round(p.layout.tileH * mon->m_scale * 2))};
            }

            // The layer-1 surfaces of mon: which and where (the snapshot is taken again when they change).
            uint64_t layer1Set(const PHLMONITOR& mon, bool& blurred, bool& any) {
                uint64_t h = 0x11;
                blurred = any = false;
                for (const auto& ref : mon->m_layerSurfaceLayers[1]) {
                    const auto ls = ref.lock();
                    if (!ls || !ls->mapped())
                        continue;
                    any = true;
                    mix(h, reinterpret_cast<uintptr_t>(ls.get()));
                    mix(h, q(ls->m_geometry.x, 1));
                    mix(h, q(ls->m_geometry.y, 1));
                    mix(h, q(ls->m_geometry.w, 1));
                    mix(h, q(ls->m_geometry.h, 1));
                    const bool lb = ls->m_ruleApplicator && ls->m_ruleApplicator->blur().valueOrDefault();
                    mix(h, lb); // a rule change takes the snapshot again (its blurred flag follows)
                    mix(h, noShare(ls));
                    if (lb)
                        blurred = true;
                }
                return h;
            }

            bool frostOn() {
                return g->opt.tilePicturesFrost.get() != 0;
            }

            // Everything a picture depends on (design §3), except the commits of layer 1, which
            // come in through the per-opening snapshot (its generation).
            uint64_t stampOf(const PHLMONITOR& mon, const STilePlan& tp, const Vector2D& stored, const SSnap* snap) {
                uint64_t   h  = 0x5eed;
                const auto WS = tp.ws.lock();
                mix(h, reinterpret_cast<uintptr_t>(WS.get()));
                mix(h, q(stored.x, 1));
                mix(h, q(stored.y, 1));
                mix(h, tp.liveWallpaper);
                const STheme& th = g->assets.theme();
                mix(h, q(th.bg.r, 1.0 / 255));
                mix(h, q(th.bg.g, 1.0 / 255));
                mix(h, q(th.bg.b, 1.0 / 255));
                mix(h, S().configGen);
                mix(h, frostOn());
                // the wallpaper textures: the one a texture tile's canvas draws (the full-size one
                // when it is there, render.cpp) and the quarter-size one, the frost's source
                mix(h, reinterpret_cast<uintptr_t>(g->assets.wallpaper(tp.id, mon, true).get()));
                mix(h, reinterpret_cast<uintptr_t>(g->assets.wallpaper(tp.id, mon, false).get()));
                if (tp.liveWallpaper)
                    for (const auto& ref : mon->m_layerSurfaceLayers[0])
                        if (const auto ls = ref.lock(); ls && ls->mapped() && ls->wlSurface())
                            commits(h, ls->wlSurface()->resource());
                if (snap && snap->valid) {
                    mix(h, snap->gen);
                    mix(h, snap->set);
                } else
                    for (const auto& ref : mon->m_layerSurfaceLayers[1]) // no snapshot: the live cards
                        if (const auto ls = ref.lock(); ls && ls->mapped() && ls->wlSurface())
                            commits(h, ls->wlSurface()->resource());
                if (WS) {
                    const auto focus = Desktop::focusState()->window();
                    for (const auto& w : Desktop::windowState()->windows()) {
                        if (!w || w->m_workspace != WS)
                            continue;
                        if (!w->mapped() && w->presentation().alphaTotal() <= 0.001F)
                            continue;
                        mix(h, reinterpret_cast<uintptr_t>(w.get()));
                        const CBox b = w->getFullWindowBoundingBox();
                        mix(h, q(b.x, 0.25));
                        mix(h, q(b.y, 0.25));
                        mix(h, q(b.w, 0.25));
                        mix(h, q(b.h, 0.25));
                        mix(h, q(w->presentation().alphaTotal(), 1.0 / 255));
                        mix(h, q(w->presentation().dimPercent(), 1.0 / 255));
                        mix(h, w == focus);
                        mix(h, w->mapped());
                        mix(h, noShare(w));
                        mix(h, std::hash<std::string>{}(w->metadata().title()));
                        if (g_busy.contains(w.get()))
                            mix(h, g_busyTick); // animating: changed on every frame (collectBusy)
                        if (w->wlSurface())
                            commits(h, w->wlSurface()->resource());
                        if (const auto& head = w->popupHead())
                            head->breadthfirst(
                                [&h](SP<Desktop::View::CPopup> p, void*) {
                                    if (p && p->resource())
                                        commits(h, p->resource());
                                },
                                nullptr);
                    }
                }
                return h;
            }

            SP<SPic> picFor(const PHLMONITOR& mon, const STilePlan& tp, bool create) {
                const auto WS = tp.ws.lock();
                if (!WS)
                    return nullptr;
                const auto k  = std::pair{mon->m_id, static_cast<const void*>(WS.get())};
                auto       it = S().pics.find(k);
                if (it != S().pics.end() && it->second->ws.lock() != WS) { // another workspace at a reused address
                    S().pics.erase(it);
                    it = S().pics.end();
                }
                if (it == S().pics.end()) {
                    if (!create)
                        return nullptr;
                    auto p = makeShared<SPic>();
                    p->ws  = WS;
                    p->mon = mon->m_id;
                    it     = S().pics.emplace(k, p).first;
                }
                return it->second;
            }

            void eglCurrent() {
                if (g_pHyprRenderer && g_pHyprRenderer->glBackend())
                    g_pHyprRenderer->glBackend()->makeEGLCurrent();
            }

            void failed(MONITORID mon) {
                ++S().st.fails;
                if (++S().failRun[mon] == 3)
                    logOnce(std::format("tilefb-off-{}", mon).c_str(), std::format("tile pictures off on monitor {} after three failures (until a config reload)", mon));
            }

            // Drawing state for one of our own render targets: the binding guard and the saved
            // draw state (scopes of the caller) must be in place.
            void target(Render::CRenderContext& ctx, const SP<Render::IFramebuffer>& fb, const Vector2D& fbSize, const CRegion& damage) {
                auto& rd = ctx.m_data;
                g_pHyprRenderer->bindFB(ctx, fb);
                rd.currentWindow.reset();
                rd.surface.reset();
                rd.clipBox                    = {};
                rd.damage                     = damage;
                rd.finalDamage                = damage;
                rd.transformDamage            = false;
                rd.fbSize                     = fbSize;
                rd.renderModif                = {};
                rd.renderingTransformedSource = false;
                g_pHyprRenderer->setProjectionType(ctx, Render::RPT_EXPORT);
            }

            // texture -> box of the bound target, plain (no blend when opaque is asked)
            void blit(Render::CRenderContext& ctx, const SP<Render::ITexture>& tex, const CBox& box, bool blend) {
                if (!blend)
                    g_pHyprRenderer->blend(false);
                CTexPassElement::SRenderData d;
                d.tex = tex;
                d.box = box;
                g_pHyprRenderer->draw(ctx, d, ctx.m_data.damage);
                if (!blend)
                    g_pHyprRenderer->blend(true);
            }

            // Strips what a canvas must not do: live blur (it would frost the main pass's
            // backdrop, not the tile, design item 1b) and the windows of a noScreenShare rule
            // (render.cpp draws their black boxes).
            void stripPass(Render::CRenderPass& pass) {
                for (auto& d : pass.*tfbPassMember(STfbPassTag{})) {
                    if (!d.element || d.element->type() != EK_SURFACE)
                        continue;
                    auto& sd = static_cast<CSurfacePassElement*>(d.element.get())->m_data;
                    if ((sd.pWindow && noShare(sd.pWindow)) || (sd.pLS && noShare(sd.pLS))) {
                        d.discard = true;
                        ++S().st.nss;
                        continue;
                    }
                    if (sd.blur) {
                        sd.blur = false;
                        ++S().st.stripped;
                    }
                }
            }

            // The frost of one wallpaper texture, made on first use (pass-render time): the
            // texture at monitor size through Hyprland's blur (its size, passes, brightness,
            // contrast, vibrancy and noise), kept at a quarter of the monitor.
            SP<Render::ITexture> frostOf(Render::CRenderContext& ctx, const SP<Render::ITexture>& wall) {
                if (!wall)
                    return nullptr;
                const auto MON = ctx.m_data.pMonitor;
                if (!MON)
                    return nullptr;
                const Vector2D full = MON->m_transformedSize;
                const Vector2D sz{std::round(full.x / kFrostDiv), std::round(full.y / kFrostDiv)};
                auto&          fr = S().frosts[wall.get()];
                fr.lastUse        = Time::steadyNow();
                if (fr.fb && fr.fb->isAllocated() && fr.src.lock() == wall && fr.fb->m_size == sz)
                    return fr.fb->getTexture();
                const auto src = g_pHyprRenderer->getWorkBuffer(ctx);
                if (!src)
                    return nullptr;
                if (!fr.fb)
                    fr.fb = g_pHyprRenderer->createFB("omaspaces-frost");
                if (!fr.fb->isAllocated() || fr.fb->m_size != sz) {
                    if (!fr.fb->alloc(static_cast<int>(sz.x), static_cast<int>(sz.y), src->m_drmFormat))
                        return nullptr;
                    if (ctx.m_data.currentFB)
                        fr.fb->setImageDescription(ctx.m_data.currentFB->imageDescription());
                }
                const CRegion all{CBox{{}, full}};
                target(ctx, src, full, all);
                blit(ctx, wall, CBox{{}, full}, false);
                const auto blurred = g_pHyprRenderer->blurFramebuffer(ctx, src, 1.F, all);
                if (!blurred || !blurred->getTexture())
                    return nullptr;
                target(ctx, fr.fb, sz, CRegion{CBox{{}, sz}});
                blit(ctx, blurred->getTexture(), CBox{{}, sz}, false);
                fr.src = wall;
                ++S().st.frosts;
                return fr.fb->getTexture();
            }

            // What a picture element shares with the cards element of its canvas.
            struct SCanvasShared {
                SP<Render::ITexture> frost; // monitor-sized, the frost at the canvas's content box
            };

            // Inside a picture canvas: the snapshot of layer 1, its cards frosted with the tile's
            // own wallpaper through Hyprland's stencil path (OpenGL.cpp:1885-1975): the frost
            // where a card's alpha is at least kCardAlpha, then the cards. The canvas is a
            // monitor-sized work buffer, so it has the monitor's stencil.
            class CCardsElement : public IPassElement {
              public:
                SP<SSnap>          snap;
                SP<SCanvasShared>  shared;
                CBox               box; // canvas pixels

                std::vector<UP<IPassElement>> draw(Render::CRenderContext& ctx) override {
                    guarded("tile cards", [&] {
                        if (!snap || !snap->valid || !snap->fb || !snap->fb->getTexture())
                            return;
                        Render::GL::CHyprOpenGLImpl::STextureRenderData d;
                        d.damage = &ctx.m_data.damage;
                        d.a      = 1.F;
                        if (shared && shared->frost) {
                            d.blur           = true;
                            d.blurredBG      = shared->frost;
                            d.blurA          = 1.F;
                            d.discardMode    = DISCARD_ALPHA;
                            d.discardOpacity = kCardAlpha;
                        }
                        g_pHyprRenderer->glBackend()->renderTexture(ctx, snap->fb->getTexture(), box, d);
                    });
                    return {};
                }
                bool needsLiveBlur(Render::CRenderContext&) override {
                    return false;
                }
                bool needsPrecomputeBlur(Render::CRenderContext&) override {
                    return false;
                }
                const char* passName() override {
                    return "COmaspacesTileCards";
                }
                ePassElementType type() override {
                    return EK_CUSTOM;
                }
                std::optional<CBox> boundingBox(Render::CRenderContext&) override {
                    return box;
                }
                bool disableSimplification(Render::CRenderContext&) override {
                    return true;
                }
            };

            // The layer-1 snapshot of this opening, rendered at pass-render time before any picture.
            class CSnapElement : public IPassElement {
              public:
                SP<SSnap>               snap;
                UP<Render::CRenderPass> pass;
                MONITORID               mon = MONITOR_INVALID;

                std::vector<UP<IPassElement>> draw(Render::CRenderContext& ctx) override {
                    guarded("tile snapshot", [&] {
                        snap->valid    = false;
                        const auto MON = ctx.m_data.pMonitor;
                        const int  w = static_cast<int>(snap->size.x), h = static_cast<int>(snap->size.y);
                        if (!MON || !pass || !g_pHyprRenderer->glBackend() || w <= 0 || h <= 0 || w > MON->m_transformedSize.x || h > MON->m_transformedSize.y) {
                            failed(mon);
                            return;
                        }
                        if (!snap->fb)
                            snap->fb = g_pHyprRenderer->createFB("omaspaces-cards");
                        if (!snap->fb->isAllocated() || snap->fb->m_size != snap->size) {
                            if (!snap->fb->alloc(w, h, DRM_FORMAT_ARGB8888)) { // the cards' alpha is the frost's mask
                                failed(mon);
                                return;
                            }
                            if (ctx.m_data.currentFB)
                                snap->fb->setImageDescription(ctx.m_data.currentFB->imageDescription());
                        }
                        {
                            Render::GL::CFramebufferBindingGuard bindings{g_pHyprRenderer->glBackend()};
                            auto                                 state = ctx.saveDrawState();
                            const CRegion                        dmg{0, 0, w, h};
                            target(ctx, snap->fb, snap->size, dmg);
                            g_pHyprRenderer->draw(ctx, CClearPassElement::SClearData{CHyprColor(0, 0, 0, 0)});
                            ctx.m_data.noSimplify                 = true;
                            ctx.m_data.renderingTransformedSource = true; // surfaces take the whole damage (design item 1)
                            {
                                CNestedScope nested(ctx, MON.lock());
                                pass->render(ctx, dmg);
                            }
                            ctx.m_data.renderModif = {};
                        }
                        pass.reset();
                        snap->valid = true;
                        ++S().st.snaps;
                        tlog("tilefb", "snapshot mon={} size={}x{} gen={} blurred={}", mon, w, h, snap->gen, snap->blurred ? 1 : 0);
                    });
                    return {};
                }
                bool needsLiveBlur(Render::CRenderContext&) override {
                    return false;
                }
                bool needsPrecomputeBlur(Render::CRenderContext&) override {
                    return false;
                }
                const char* passName() override {
                    return "COmaspacesTileSnapshot";
                }
                ePassElementType type() override {
                    return EK_CUSTOM;
                }
                std::optional<CBox> boundingBox(Render::CRenderContext&) override {
                    return std::nullopt;
                }
                bool disableSimplification(Render::CRenderContext&) override {
                    return true;
                }
            };

            // One tile's picture: renders its private pass into the picture (when it holds one)
            // at pass-render time, then hands back one rounded, trilinear-filtered quad.
            class CTilePicElement : public IPassElement {
              public:
                SP<SPic>                 pic;
                UP<Render::CRenderPass>  pass;
                SP<SCanvasShared>        shared;
                SP<Render::ITexture>     frostSrc; // the tile's wallpaper texture, when its cards are frosted
                CBox                     box;      // monitor pixels
                Vector2D                 renderPx; // the canvas content (2x the stored picture)
                float                    a     = 1.F;
                int                      round = 0;
                bool                     show  = true;
                WsNum                    id    = 0;
                MONITORID                mon   = MONITOR_INVALID;

                std::vector<UP<IPassElement>> draw(Render::CRenderContext& ctx) override {
                    std::vector<UP<IPassElement>> out;
                    guarded("tile picture", [&] {
                        if (pass && !renderToPic(ctx))
                            return;
                        if (!show || !pic || !pic->valid || !pic->fb || !pic->fb->getTexture())
                            return;
                        CTexPassElement::SRenderData d;
                        d.tex   = pic->fb->getTexture();
                        d.box   = box;
                        d.a     = a;
                        d.round = round;
                        out.emplace_back(makeUnique<CTexPassElement>(std::move(d)));
                        ++S().st.draws;
                    });
                    return out;
                }
                bool needsLiveBlur(Render::CRenderContext&) override {
                    return false;
                }
                bool needsPrecomputeBlur(Render::CRenderContext&) override {
                    return false;
                }
                const char* passName() override {
                    return "COmaspacesTilePicture";
                }
                ePassElementType type() override {
                    return EK_CUSTOM;
                }
                std::optional<CBox> boundingBox(Render::CRenderContext& ctx) override {
                    return box.copy().scale(1.0 / ctx.m_data.pMonitor->m_scale);
                }
                bool disableSimplification(Render::CRenderContext&) override {
                    return true;
                }

              private:
                bool renderToPic(Render::CRenderContext& ctx) {
                    const auto t0  = Time::steadyNow();
                    const auto MON = ctx.m_data.pMonitor;
                    const int  fw = static_cast<int>(renderPx.x), fh = static_cast<int>(renderPx.y);
                    const int  sw = fw / 2, sh = fh / 2;
                    pic->valid    = false;
                    auto fail     = [&] {
                        failed(mon);
                        pass.reset();
                        return false;
                    };
                    if (!MON || !g_pHyprRenderer->glBackend() || sw <= 0 || sh <= 0 || fw > MON->m_transformedSize.x || fh > MON->m_transformedSize.y)
                        return fail();
                    // The canvas: a monitor-sized work buffer (it has the monitor's stencil, which
                    // the frost needs), content in its top-left fw x fh corner.
                    const auto canvas = g_pHyprRenderer->getWorkBuffer(ctx);
                    if (!canvas || !canvas->getTexture())
                        return fail();
                    if (!pic->fb)
                        pic->fb = g_pHyprRenderer->createFB("omaspaces-tile");
                    const Vector2D stored{static_cast<double>(sw), static_cast<double>(sh)};
                    if (!pic->fb->isAllocated() || pic->fb->m_size != stored || pic->fb->m_drmFormat != canvas->m_drmFormat) {
                        if (!pic->fb->alloc(sw, sh, canvas->m_drmFormat))
                            return fail();
                        if (ctx.m_data.currentFB)
                            pic->fb->setImageDescription(ctx.m_data.currentFB->imageDescription());
                    }
                    pic->size        = stored;
                    const Vector2D T = MON->m_transformedSize;
                    {
                        Render::GL::CFramebufferBindingGuard bindings{g_pHyprRenderer->glBackend()};
                        auto                                 state = ctx.saveDrawState();
                        auto&                                rd    = ctx.m_data;
                        SP<Render::IFramebuffer>             frostCanvas;
                        if (frostSrc && shared) {
                            if (const auto frost = frostOf(ctx, frostSrc)) {
                                frostCanvas = g_pHyprRenderer->getWorkBuffer(ctx);
                                if (frostCanvas) {
                                    target(ctx, frostCanvas, T, CRegion{0, 0, fw, fh});
                                    blit(ctx, frost, CBox{0, 0, static_cast<double>(fw), static_cast<double>(fh)}, false);
                                    shared->frost = frostCanvas->getTexture();
                                }
                            }
                        }
                        const CRegion dmg{0, 0, fw, fh};
                        target(ctx, canvas, T, dmg);
                        g_pHyprRenderer->draw(ctx, CClearPassElement::SClearData{CHyprColor(0, 0, 0, 0)});
                        rd.noSimplify                 = true;
                        rd.renderingTransformedSource = true; // surfaces take the whole damage (design item 1)
                        {
                            CNestedScope nested(ctx, MON.lock());
                            pass->render(ctx, dmg);
                        }
                        // 2:1 into the stored picture: every stored pixel's centre samples the
                        // middle of a 2 x 2 block, so linear filtering is the exact box average.
                        target(ctx, pic->fb, stored, CRegion{0, 0, sw, sh});
                        blit(ctx, canvas->getTexture(), CBox{0, 0, T.x / 2, T.y / 2}, false);
                        if (shared)
                            shared->frost.reset();
                    }
                    pass.reset();
                    // mipmaps of our own texture; trilinear from here on. An error left by the
                    // render before is counted and logged once, not taken for the mipmap's.
                    for (GLenum err; (err = glGetError()) != GL_NO_ERROR;) {
                        ++S().st.glErrors;
                        logOnce("tilefb-glerr", std::format("GL error 0x{:x} pending after a tile picture's render (counted in the dump's gl_errors)", err));
                    }
                    const auto tex = pic->fb->getTexture();
                    tex->bind();
                    glGenerateMipmap(GL_TEXTURE_2D);
                    if (glGetError() == GL_NO_ERROR)
                        tex->minFilter = GL_LINEAR_MIPMAP_LINEAR;
                    else {
                        tex->minFilter = GL_LINEAR;
                        ++S().st.mipFails;
                        logOnce("tilefb-mip", "glGenerateMipmap failed; tile pictures use linear filtering");
                    }
                    tex->unbind();
                    pic->valid       = true;
                    pic->lastRender  = Time::steadyNow();
                    S().failRun[mon] = 0;
                    const double us  = msBetween(t0, pic->lastRender) * 1000.0;
                    ++S().st.renders;
                    S().st.renderUsSum += us;
                    S().st.renderUsMax = std::max(S().st.renderUsMax, us);
                    tlog("tilefb", "render mon={} ws={} fb={}x{} frost={} cpu_us={:.1f}", mon, id, sw, sh, frostSrc ? 1 : 0, us);
                    return true;
                }
            };

            // The big tile while it grows or shrinks (design §6.4): its elements, collected
            // exactly as on the direct path (same hints, positions, live blur), render into a
            // monitor-sized work buffer with full-monitor damage (a smaller damage clips hinted
            // surfaces, design item 1); the tile's box of it is drawn back with the tile's
            // rounding. Every pixel inside the rounded box equals the direct path's.
            class CBigCanvasElement : public IPassElement {
              public:
                UP<Render::CRenderPass> pass;
                CBox                    box; // monitor pixels
                int                     round = 0;

                std::vector<UP<IPassElement>> draw(Render::CRenderContext& ctx) override {
                    guarded("big canvas", [&] {
                        const auto MON = ctx.m_data.pMonitor;
                        if (!MON || !pass || !g_pHyprRenderer->glBackend())
                            return;
                        const auto canvas = g_pHyprRenderer->getWorkBuffer(ctx);
                        if (!canvas || !canvas->getTexture())
                            return;
                        {
                            Render::GL::CFramebufferBindingGuard bindings{g_pHyprRenderer->glBackend()};
                            auto                                 state = ctx.saveDrawState();
                            auto&                                rd    = ctx.m_data;
                            g_pHyprRenderer->bindFB(ctx, canvas);
                            // only the tile's box is read back: only it is cleared
                            const CRegion dmg{CBox{{}, MON->m_transformedSize}};
                            rd.damage      = CRegion{box.copy().expand(2).round()};
                            rd.renderModif = {};
                            g_pHyprRenderer->draw(ctx, CClearPassElement::SClearData{CHyprColor(0, 0, 0, 0)});
                            rd.damage      = dmg;
                            rd.finalDamage = dmg;
                            rd.noSimplify = true;
                            CNestedScope nested(ctx, MON.lock());
                            pass->render(ctx, dmg);
                            rd.renderModif = {};
                        }
                        pass.reset();
                        const Vector2D                                  sz = MON->m_transformedSize;
                        Render::GL::CHyprOpenGLImpl::STextureRenderData d;
                        d.damage                      = &ctx.m_data.damage;
                        d.a                           = 1.F;
                        d.round                       = round;
                        d.allowCustomUV               = true;
                        d.primarySurfaceUVTopLeft     = box.pos() / sz;
                        d.primarySurfaceUVBottomRight = (box.pos() + box.size()) / sz;
                        g_pHyprRenderer->glBackend()->renderTexture(ctx, canvas->getTexture(), box, d);
                        ++S().st.bigCanvas;
                    });
                    return {};
                }
                bool needsLiveBlur(Render::CRenderContext&) override {
                    return false;
                }
                bool needsPrecomputeBlur(Render::CRenderContext&) override {
                    return false;
                }
                const char* passName() override {
                    return "COmaspacesBigCanvas";
                }
                ePassElementType type() override {
                    return EK_CUSTOM;
                }
                std::optional<CBox> boundingBox(Render::CRenderContext& ctx) override {
                    return box.copy().scale(1.0 / ctx.m_data.pMonitor->m_scale);
                }
                bool disableSimplification(Render::CRenderContext&) override {
                    return true;
                }
            };

            // Inside the big canvas (addBigCards): the tile's live layer-1 surfaces, rendered at
            // pass-render time into a monitor-sized ARGB buffer (their alpha is the frost's mask)
            // at the tile's place, then drawn into the canvas through Hyprland's stencil path
            // with the tile's frost (its wallpaper's, frostOf) laid at the tile's box, as
            // CCardsElement does in a picture. At full screen this equals the desktop's live
            // blur when only the wallpaper is behind the cards (review rvbpic: 74,25,34 on both).
            class CBigCardsElement : public IPassElement {
              public:
                UP<Render::CRenderPass> pass;
                SP<Render::ITexture>    frostSrc; // the tile's wallpaper texture; null: no frost
                CBox                    box;      // monitor pixels
                MONITORID               mon = MONITOR_INVALID;

                std::vector<UP<IPassElement>> draw(Render::CRenderContext& ctx) override {
                    guarded("big cards", [&] {
                        const auto MON = ctx.m_data.pMonitor;
                        if (!MON || !pass || !g_pHyprRenderer->glBackend())
                            return;
                        const Vector2D T = MON->m_transformedSize;
                        auto&          fb = S().bigCards[mon];
                        if (!fb)
                            fb = g_pHyprRenderer->createFB("omaspaces-big-cards");
                        if (!fb->isAllocated() || fb->m_size != T) {
                            if (!fb->alloc(static_cast<int>(T.x), static_cast<int>(T.y), DRM_FORMAT_ARGB8888))
                                return;
                            if (ctx.m_data.currentFB)
                                fb->setImageDescription(ctx.m_data.currentFB->imageDescription());
                        }
                        const CRegion            inBox{box.copy().expand(2).round()};
                        SP<Render::IFramebuffer> frostCanvas;
                        {
                            Render::GL::CFramebufferBindingGuard bindings{g_pHyprRenderer->glBackend()};
                            auto                                 state = ctx.saveDrawState();
                            auto&                                rd    = ctx.m_data;
                            if (frostSrc)
                                if (const auto frost = frostOf(ctx, frostSrc)) {
                                    frostCanvas = g_pHyprRenderer->getWorkBuffer(ctx);
                                    if (frostCanvas) { // the big canvas's projection (monitor), as the canvas samples it
                                        target(ctx, frostCanvas, T, inBox);
                                        g_pHyprRenderer->setProjectionType(ctx, Render::RPT_MONITOR);
                                        blit(ctx, frost, box, false);
                                    }
                                }
                            target(ctx, fb, T, inBox);
                            g_pHyprRenderer->setProjectionType(ctx, Render::RPT_MONITOR);
                            g_pHyprRenderer->draw(ctx, CClearPassElement::SClearData{CHyprColor(0, 0, 0, 0)});
                            const CRegion all{CBox{{}, T}};
                            rd.damage      = all; // a smaller damage clips hinted surfaces (design item 1)
                            rd.finalDamage = all;
                            rd.noSimplify  = true;
                            {
                                CNestedScope nested(ctx, MON.lock());
                                pass->render(ctx, all);
                            }
                            rd.renderModif = {};
                        }
                        pass.reset();
                        Render::GL::CHyprOpenGLImpl::STextureRenderData d;
                        d.damage = &inBox;
                        d.a      = 1.F;
                        if (frostCanvas) {
                            d.blur           = true;
                            d.blurredBG      = frostCanvas->getTexture();
                            d.blurA          = 1.F;
                            d.discardMode    = DISCARD_ALPHA;
                            d.discardOpacity = kCardAlpha;
                        }
                        const auto uvTL = ctx.m_data.primarySurfaceUVTopLeft, uvBR = ctx.m_data.primarySurfaceUVBottomRight;
                        ctx.m_data.primarySurfaceUVTopLeft     = Vector2D(-1, -1);
                        ctx.m_data.primarySurfaceUVBottomRight = Vector2D(-1, -1);
                        g_pHyprRenderer->glBackend()->renderTexture(ctx, fb->getTexture(), CBox{{}, T}, d);
                        ctx.m_data.primarySurfaceUVTopLeft     = uvTL;
                        ctx.m_data.primarySurfaceUVBottomRight = uvBR;
                        ++S().st.bigCards;
                    });
                    return {};
                }
                bool needsLiveBlur(Render::CRenderContext&) override {
                    return false;
                }
                bool needsPrecomputeBlur(Render::CRenderContext&) override {
                    return false;
                }
                const char* passName() override {
                    return "COmaspacesBigCards";
                }
                ePassElementType type() override {
                    return EK_CUSTOM;
                }
                std::optional<CBox> boundingBox(Render::CRenderContext& ctx) override {
                    return box.copy().scale(1.0 / ctx.m_data.pMonitor->m_scale);
                }
                bool disableSimplification(Render::CRenderContext&) override {
                    return true;
                }
            };

            // Set while drawPicture collects a canvas: the element addCards attaches to.
            CTilePicElement* g_collecting = nullptr;

            void freeWhere(const std::function<bool(const SPic&)>& drop) {
                bool any = false;
                for (const auto& [k, p] : S().pics)
                    any |= drop(*p);
                if (!any)
                    return;
                eglCurrent();
                std::erase_if(S().pics, [&](const auto& kv) {
                    const bool d = drop(*kv.second);
                    S().st.freed += d;
                    return d;
                });
            }

            void expireNow() {
                if (!g)
                    return;
                const auto ttl = std::chrono::milliseconds(g->opt.tilePicturesKeepMs.get());
                const auto now = Time::steadyNow();
                const bool closed = g->state == EState::CLOSED;
                freeWhere([&](const SPic& p) { return p.ws.expired() || (closed && now - p.lastUse > ttl); });
                // Frosts stay for the session, one per wallpaper texture (about 0.9 MB each at
                // 2560 x 1440): rebuilding each one (a monitor-sized blur) in the first frame of
                // every cold open made that frame 4-15 ms longer (review rvbperf). They go with
                // their texture (the wallpaper LRU), a config reload and unload.
                if (std::ranges::any_of(S().frosts, [](const auto& kv) { return kv.second.src.expired(); })) {
                    eglCurrent();
                    std::erase_if(S().frosts, [](const auto& kv) { return kv.second.src.expired(); });
                }
                if (closed && S().pics.empty() && (!S().snaps.empty() || !S().bigCards.empty() || !S().tracks.empty())) {
                    eglCurrent();
                    S().snaps.clear();
                    S().bigCards.clear();
                    S().tracks.clear();
                }
            }

            void onExpiryTimer() {
                if (!g)
                    return;
                expireNow();
                if (g->state == EState::CLOSED && !S().pics.empty() && S().expiry)
                    S().expiry->updateTimeout(std::chrono::seconds(5));
            }
        }

        bool enabled(Render::CRenderContext& ctx, const PHLMONITOR& mon) {
            if (g->opt.tilePictures.get() == 0 || ctx.m_renderingCapture || ctx.m_renderingSnapshot || mon->m_transform != WL_OUTPUT_TRANSFORM_NORMAL ||
                !g_pHyprRenderer->glBackend())
                return false;
            const auto it = S().failRun.find(mon->m_id);
            return it == S().failRun.end() || it->second < 3;
        }

        float refScale(const PHLMONITOR& mon, const SFramePlan& p) {
            const double W = mon->m_size.x;
            if (W <= 0 || p.layout.tileW <= 0)
                return 0;
            // the render is twice the stored picture, which is twice the rest tile
            return static_cast<float>(storedSize(mon, p).x * 2 / (W * mon->m_scale));
        }

        bool bigFullBlur() {
            return g->opt.tilePictures.get() != 0 && frostOn();
        }

        float overlayAlpha(float e) {
            return std::clamp(1.F - e / kOverlayE, 0.F, 1.F);
        }

        void decide(Render::CRenderContext& ctx, const PHLMONITOR& mon, SMonFrame& f, SDecision& out) {
            out = SDecision{};
            if (!enabled(ctx, mon))
                return;
            const SFramePlan& p   = f.plan;
            const float       Sfb = refScale(mon, p);
            if (Sfb <= 0 || Sfb > 1.F)
                return;
            pruneTracks();
            expireNow();
            collectBusy();
            out.Sfb               = Sfb;
            const Vector2D stored = storedSize(mon, p);
            out.stored            = stored;
            const Vector2D renderPx{stored.x * 2, stored.y * 2};
            const double   W   = mon->m_size.x;
            const auto     now = Time::steadyNow();

            // the layer-1 snapshot: once per opening, again when the cards' set or the size changes
            auto& snap = S().snaps[mon->m_id];
            if (!snap)
                snap = makeShared<SSnap>();
            bool           blurred = false, any = false;
            const uint64_t set     = layer1Set(mon, blurred, any);
            if (!any)
                snap->valid = false;
            else if (!snap->valid || snap->serial != S().opening || snap->size != renderPx || snap->set != set) {
                out.snap      = true;
                snap->serial  = S().opening;
                snap->size    = renderPx;
                snap->set     = set;
                snap->blurred = blurred;
                ++snap->gen;
                snap->valid = true; // rendered first in this pass (CSnapElement); a failure clears it
            }

            struct SCand {
                WsNum           id;
                int             idx;
                bool            drawn, sel, first, valid;
                Time::steady_tp last;
            };
            std::vector<SCand> cand;
            std::set<WsNum>    drawn;
            auto               consider = [&](const STilePlan& tp, bool isDrawn) {
                if (isDrawn)
                    out.mode[tp.id] = DIRECT;
                const auto WS = tp.ws.lock();
                if (!WS)
                    return; // a placeholder: its wallpaper only, direct
                if (isDrawn && !tp.big && tp.box.w / W > Sfb * 1.0001)
                    return; // larger than the picture
                const auto pic = picFor(mon, tp, true);
                pic->lastUse   = now;
                pic->id        = tp.id;
                const uint64_t st    = stampOf(mon, tp, stored, snap.get());
                const bool     fresh = pic->valid && pic->stamp == st && pic->size == stored;
                if (fresh) {
                    if (g->state == EState::OPENING)
                        pic->serial = S().opening; // it shows this opening's state
                    if (isDrawn && !tp.big)
                        out.mode[tp.id] = PIC;
                    return;
                }
                out.stamp[tp.id] = st;
                cand.push_back(SCand{tp.id, tp.index, isDrawn && !tp.big, tp.selected, pic->serial != S().opening, pic->valid, pic->lastRender});
            };
            for (const STilePlan& tp : p.order) {
                drawn.insert(tp.id);
                consider(tp, true);
            }
            // tiles under the big tile while it covers them: warmed for this opening
            if (g->state == EState::OPENING)
                for (int i = 0; i < f.board.n; ++i)
                    if (!drawn.contains(f.scratch[i].id))
                        consider(f.scratch[i], false);

            std::ranges::sort(cand, [](const SCand& a, const SCand& b) {
                if (a.first != b.first)
                    return a.first;
                if (a.sel != b.sel)
                    return a.sel;
                return a.last < b.last;
            });
            int64_t budget = g->opt.tilePicturesBudget.get();
            if (budget <= 0)
                budget = INT64_MAX;
            const int64_t hz       = g->opt.tilePicturesHz.get();
            const auto    minGap   = hz > 0 ? std::chrono::microseconds(1000000 / hz) : std::chrono::microseconds(0);
            auto          render   = [&](const SCand& c) {
                if (c.drawn)
                    out.mode[c.id] = RENDER;
                else {
                    out.mode[c.id] = WARM;
                    for (int i = 0; i < f.board.n; ++i)
                        if (f.scratch[i].id == c.id)
                            out.warm.push_back(i);
                }
            };
            auto keep = [&](const SCand& c) {
                if (!c.drawn)
                    return;
                if (c.valid) {
                    out.mode[c.id] = PIC;
                    ++S().st.stale;
                } else
                    ++S().st.direct;
            };
            for (const auto& c : cand) {
                // QML took one capture per opening before the reveal (Service.qml:2026-2038): a
                // picture not yet made for this opening is made before its tile shows, at once
                // for a tile drawn in this frame, within the budget for one the big tile still
                // covers (its first frames cover most of them: the work spreads over them); one
                // made for this opening stays as it is until OPEN. A close changes nothing either.
                if (g->state == EState::OPENING) {
                    if (c.first || !c.valid) {
                        if (c.drawn || budget-- > 0)
                            render(c);
                    } else
                        keep(c);
                    continue;
                }
                if (g->state == EState::CLOSING && c.valid) {
                    keep(c);
                    continue;
                }
                // busy small tiles: at most hz renders per second (the selection: every frame)
                if (c.valid && !c.sel && c.drawn && now - c.last < minGap) {
                    keep(c);
                    continue;
                }
                if (budget-- > 0)
                    render(c);
                else
                    keep(c);
            }

            // The cap applies to pictures off this board's plan only: a visible one is never evicted.
            const size_t cap = static_cast<size_t>(std::max<int64_t>(0, g->opt.tilePicturesCap.get()));
            size_t       mine = 0;
            for (const auto& [k, pic] : S().pics)
                mine += pic->mon == mon->m_id;
            if (mine > cap) {
                std::vector<std::pair<Time::steady_tp, std::pair<MONITORID, const void*>>> old;
                for (const auto& [k, pic] : S().pics)
                    if (pic->mon == mon->m_id && pic->lastUse != now)
                        old.emplace_back(pic->lastUse, k);
                std::ranges::sort(old);
                eglCurrent();
                for (size_t i = 0; i < old.size() && mine > cap; ++i, --mine) {
                    S().pics.erase(old[i].second);
                    ++S().st.evicted;
                }
            }
        }

        void addSnapshot(Render::CRenderContext& ctx, const PHLMONITOR& mon, const SDecision& d, const std::function<void(Render::CRenderContext&, float)>& collectL1) {
            if (!d.snap)
                return;
            const auto it = S().snaps.find(mon->m_id);
            if (it == S().snaps.end() || !it->second)
                return;
            auto el  = makeUnique<CSnapElement>();
            el->snap = it->second;
            el->mon  = mon->m_id;
            el->pass = makeUnique<Render::CRenderPass>();
            {
                auto guard = R::redirectPass(ctx, el->pass.get());
                collectL1(ctx, d.Sfb);
            }
            stripPass(*el->pass);
            R::addPassElement(ctx, std::move(el));
        }

        bool addCards(Render::CRenderContext& ctx, const PHLMONITOR& mon, const STilePlan& tp, float s) {
            if (!g_collecting)
                return false;
            const auto it = S().snaps.find(mon->m_id);
            if (it == S().snaps.end() || !it->second || !it->second->valid)
                return false;
            auto el    = makeUnique<CCardsElement>();
            el->snap   = it->second;
            el->shared = g_collecting->shared;
            el->box    = CBox{{0, 0}, it->second->size};
            if (it->second->blurred && frostOn())
                g_collecting->frostSrc = g->assets.wallpaper(tp.id, mon, false);
            (void)s;
            R::addPassElement(ctx, std::move(el));
            return true;
        }

        bool drawPicture(Render::CRenderContext& ctx, const PHLMONITOR& mon, const STilePlan& tp, const SDecision& d, EMode mode, const FnCollect& collect) {
            if (mode == DIRECT)
                return false;
            const auto pic = picFor(mon, tp, false);
            if (!pic)
                return false;
            const Vector2D stored = d.stored;
            auto           el     = makeUnique<CTilePicElement>();
            el->pic               = pic;
            el->box               = CBox{tp.box}.scale(mon->m_scale);
            el->renderPx          = stored * 2;
            el->round             = static_cast<int>(std::lround(tp.radius * mon->m_scale));
            el->id                = tp.id;
            el->mon               = mon->m_id;
            el->show              = mode != WARM;
            if (mode == RENDER || mode == WARM) {
                const auto st = d.stamp.find(tp.id);
                if (st == d.stamp.end())
                    return false;
                el->shared = makeShared<SCanvasShared>();
                el->pass   = makeUnique<Render::CRenderPass>();
                {
                    auto guard   = R::redirectPass(ctx, el->pass.get());
                    g_collecting = el.get();
                    try {
                        collect(ctx, tp, d.Sfb);
                    } catch (...) {
                        g_collecting = nullptr;
                        throw;
                    }
                    g_collecting = nullptr;
                }
                stripPass(*el->pass);
                pic->stamp  = st->second;
                pic->serial = S().opening;
            } else if (!pic->valid)
                return false;
            R::addPassElement(ctx, std::move(el));
            return true;
        }

        bool drawBig(Render::CRenderContext& ctx, const PHLMONITOR& mon, const STilePlan& tp, const std::function<void(Render::CRenderContext&)>& collect) {
            if (!enabled(ctx, mon) || tp.radius < 0.01F)
                return false;
            auto el   = makeUnique<CBigCanvasElement>();
            el->box   = CBox{tp.box}.scale(mon->m_scale);
            el->round = static_cast<int>(std::lround(tp.radius * mon->m_scale));
            el->pass  = makeUnique<Render::CRenderPass>();
            {
                auto guard = R::redirectPass(ctx, el->pass.get());
                collect(ctx);
            }
            R::addPassElement(ctx, std::move(el));
            return true;
        }

        bool addBigCards(Render::CRenderContext& ctx, const PHLMONITOR& mon, const STilePlan& tp, const std::function<void(Render::CRenderContext&)>& collect) {
            if (!bigFullBlur() || !enabled(ctx, mon))
                return false;
            auto el      = makeUnique<CBigCardsElement>();
            el->box      = CBox{tp.box}.scale(mon->m_scale);
            el->mon      = mon->m_id;
            el->frostSrc = g->assets.wallpaper(tp.id, mon, false);
            el->pass     = makeUnique<Render::CRenderPass>();
            {
                auto guard = R::redirectPass(ctx, el->pass.get());
                collect(ctx);
            }
            stripPass(*el->pass);
            R::addPassElement(ctx, std::move(el));
            return true;
        }

        bool drawOverlay(Render::CRenderContext& ctx, const PHLMONITOR& mon, const STilePlan& tp, float a) {
            if (a <= 0.002F || !enabled(ctx, mon))
                return false;
            const auto pic = picFor(mon, tp, false);
            if (!pic || !pic->valid || pic->serial != S().opening)
                return false;
            auto el    = makeUnique<CTilePicElement>();
            el->pic    = pic;
            el->box    = CBox{tp.box}.scale(mon->m_scale);
            el->round  = static_cast<int>(std::lround(tp.radius * mon->m_scale));
            el->a      = a;
            el->id     = tp.id;
            el->mon    = mon->m_id;
            R::addPassElement(ctx, std::move(el));
            ++S().st.overlays;
            return true;
        }

        void onConfigReloaded() {
            ++S().configGen;
            S().failRun.clear();
            eglCurrent();
            S().frosts.clear(); // the blur settings may have changed (made again on first use)
            if (g->opt.tilePictures.get() == 0) {
                S().st.freed += S().pics.size();
                S().pics.clear();
                S().snaps.clear();
                S().bigCards.clear();
                S().tracks.clear();
            }
        }

        void armExpiry() {
            if (S().pics.empty())
                return;
            if (!S().expiry) {
                S().expiry = makeShared<CEventLoopTimer>(std::nullopt, [](SP<CEventLoopTimer>, void*) { guarded("tilefb expiry", [] { onExpiryTimer(); }); }, nullptr);
                hooks::addTimer(S().expiry);
            }
            S().expiry->updateTimeout(std::chrono::seconds(5));
        }

        void dropMonitor(MONITORID id) {
            freeWhere([&](const SPic& p) { return p.mon == id; });
            eglCurrent();
            S().snaps.erase(id);
            S().bigCards.erase(id);
            S().failRun.erase(id);
            S().gpuT0.erase(id);
        }

        void releaseAll() noexcept {
            try {
                if (!g)
                    return;
                hooks::removeTimer(S().expiry);
                eglCurrent();
                S().pics.clear();
                S().frosts.clear();
                S().snaps.clear();
                S().bigCards.clear();
                S().tracks.clear(); // their listeners unregister here
            } catch (...) {}
        }

        void gpuMark(const PHLMONITOR& mon, bool begin) {
            if (g->opt.debugGpu.get() == 0)
                return;
            glFinish();
            const double t = std::chrono::duration<double, std::micro>(Time::steadyNow().time_since_epoch()).count();
            if (begin)
                S().gpuT0[mon->m_id] = t;
            else if (const auto it = S().gpuT0.find(mon->m_id); it != S().gpuT0.end()) {
                tlog("gpu", "mon={} pass_us={:.1f} state={}", mon->m_id, t - it->second, stateName(g->state));
                S().gpuT0.erase(it);
            }
        }

        std::string dump() {
            size_t bytes = 0;
            int    fbs = 0, valid = 0;
            for (const auto& [k, p] : S().pics)
                if (p->fb && p->fb->isAllocated()) {
                    ++fbs;
                    valid += p->valid;
                    bytes += static_cast<size_t>(p->size.x * p->size.y * 4 * 4 / 3); // with mipmaps
                }
            for (const auto& [k, s] : S().snaps)
                if (s && s->fb && s->fb->isAllocated())
                    bytes += static_cast<size_t>(s->size.x * s->size.y * 4);
            int frosts = 0;
            for (const auto& [k, fr] : S().frosts)
                if (fr.fb && fr.fb->isAllocated()) {
                    ++frosts;
                    bytes += static_cast<size_t>(fr.fb->m_size.x * fr.fb->m_size.y * 4);
                }
            for (const auto& [k, fb] : S().bigCards)
                if (fb && fb->isAllocated())
                    bytes += static_cast<size_t>(fb->m_size.x * fb->m_size.y * 4);
            const auto& st  = S().st;
            std::string out = std::format("tilefb on={} frost={} budget={} hz={} cap={} keep_ms={} fbs={} valid={} snaps={} frosts={} bytes={} renders={} draws={} fails={} "
                                          "mip_fails={} stale={} direct={} freed={} evicted={} stripped={} nss={} snapshots={} frosts_made={} overlays={} big_canvas={} "
                                          "big_cards={} gl_errors={} tracks={} opening={} render_us_avg={:.1f} render_us_max={:.1f} timer={}\n",
                                          g->opt.tilePictures.get(), g->opt.tilePicturesFrost.get(), g->opt.tilePicturesBudget.get(), g->opt.tilePicturesHz.get(),
                                          g->opt.tilePicturesCap.get(), g->opt.tilePicturesKeepMs.get(), fbs, valid, S().snaps.size(), frosts, bytes, st.renders, st.draws,
                                          st.fails, st.mipFails, st.stale, st.direct, st.freed, st.evicted, st.stripped, st.nss, st.snaps, st.frosts, st.overlays, st.bigCanvas,
                                          st.bigCards, st.glErrors, S().tracks.size(), S().opening, st.renders ? st.renderUsSum / st.renders : 0.0, st.renderUsMax, S().expiry ? 1 : 0);
            for (const auto& [k, p] : S().pics)
                std::format_to(std::back_inserter(out), "  picture mon={} ws={} valid={} size={}x{} opening={} age_ms={:.0f}\n", p->mon, p->id, p->valid ? 1 : 0, p->size.x,
                               p->size.y, p->serial, msBetween(p->lastRender, Time::steadyNow()));
            return out;
        }
    }
}
