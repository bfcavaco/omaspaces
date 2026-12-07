// Renderer access without hooks (A.1): protected renderer members through member pointers,
// the nested-call scope (no re-entry, no pre-blur), tile hints and the no-cull element.
#pragma once

#include "common.hpp"
#include "state.hpp"

OMASPACES_NS {
    // [class.protected]: a derived class may form &Derived::member for a protected member of its
    // base; the pointer's type is "member of IHyprRenderer", so it applies to g_pHyprRenderer.
    // Never instantiated. The staleness gates of load.sh guarantee the headers match the binary.
    struct SRendererAccess : Render::IHyprRenderer {
        using FnAllClients = void (Render::IHyprRenderer::*)(Render::CRenderContext&, PHLMONITOR, PHLWORKSPACE, const Time::steady_tp&, Render::eSceneMode,
                                                             const Vector2D&, const float&);
        using FnLayer      = void (Render::IHyprRenderer::*)(Render::CRenderContext&, PHLLS, PHLMONITOR, const Time::steady_tp&, bool, bool, bool);
        static FnAllClients allClients() {
            return &SRendererAccess::renderAllClientsForWorkspace; // Renderer.hpp:294
        }
        static FnLayer layer() {
            return &SRendererAccess::renderLayer; // Renderer.hpp:298
        }
    };

    // Turns Hyprland's occlusion culling off for this pass: the elements of a hinted workspace
    // report unscaled boxes and opaque regions, so the culler would drop visible things. We cull
    // ourselves instead (model.cpp). Lives for one frame only.
    class CNoSimplifyElement : public IPassElement {
      public:
        std::vector<UP<IPassElement>> draw(Render::CRenderContext&) override {
            return {};
        }
        bool needsLiveBlur(Render::CRenderContext&) override {
            return false;
        }
        bool needsPrecomputeBlur(Render::CRenderContext&) override {
            return false;
        }
        const char* passName() override {
            return "COmaspacesNoSimplify";
        }
        ePassElementType type() override {
            return EK_CUSTOM;
        }
        bool disableSimplification(Render::CRenderContext&) override {
            return true;
        }
    };

    // Around every nested renderer call: our stage listener ignores what the call re-emits, and the
    // call cannot queue a pre-blur (both dirty flags read, then cleared; restored after, the
    // monitor's last), so Hyprland's pre-blur of the desktop stays the only one (§7.6, O19).
    class CNestedScope {
      public:
        CNestedScope(Render::CRenderContext& ctx, const PHLMONITOR& mon) : m_mon(mon), m_sr(ctx.sceneResources()) {
            ++g->inside;
            m_monDirty = mon->m_blurFBDirty;
            m_srDirty  = m_sr && m_sr->blurDirty();
            if (m_sr)
                m_sr->setBlurDirty(false);
            mon->m_blurFBDirty = false;
        }
        ~CNestedScope() {
            if (m_sr)
                m_sr->setBlurDirty(m_srDirty);
            m_mon->m_blurFBDirty = m_monDirty;
            --g->inside;
        }
        CNestedScope(const CNestedScope&)            = delete;
        CNestedScope& operator=(const CNestedScope&) = delete;

      private:
        PHLMONITOR                  m_mon;
        SP<Render::CSceneResources> m_sr;
        bool                        m_monDirty = false, m_srDirty = false;
    };

    // Appends the identity hint when it goes out of scope, also during unwinding (§7.2 item 8).
    class CIdentityAfter {
      public:
        explicit CIdentityAfter(Render::CRenderContext& ctx) : m_ctx(ctx) {}
        ~CIdentityAfter() {
            try {
                Render::IHyprRenderer::addPassElement(m_ctx, makeUnique<CRendererHintsPassElement>(CRendererHintsPassElement::SData{Render::SRenderModifData{}}));
            } catch (...) { g->broken = true; }
        }
        CIdentityAfter(const CIdentityAfter&)            = delete;
        CIdentityAfter& operator=(const CIdentityAfter&) = delete;

      private:
        Render::CRenderContext& m_ctx;
    };

    // TRANSLATE T then SCALE S (a point p maps to (p + T) * S) for one tile's layers; identity after.
    class CTileHint {
      public:
        CTileHint(Render::CRenderContext& ctx, const Vector2D& T, float S) : m_after(ctx) {
            Render::SRenderModifData m;
            m.modifs = {{Render::SRenderModifData::RMOD_TYPE_TRANSLATE, T}, {Render::SRenderModifData::RMOD_TYPE_SCALE, S}};
            Render::IHyprRenderer::addPassElement(ctx, makeUnique<CRendererHintsPassElement>(CRendererHintsPassElement::SData{m}));
        }

      private:
        CIdentityAfter m_after;
    };

    // Debug only (debug_timing): the number of pre-blur elements queued in the pass so far, to
    // prove that nested calls queue none (O19). Reads the pass's private element list through the
    // explicit-instantiation access rule ([temp.spec.general]/6); read-only.
    int countPreBlurs(Render::CRenderContext& ctx);
}
