// M2 tile pictures (design §7.7): every small tile is rendered into its own picture at four
// times its rest size, stored at twice that size with mipmaps and drawn as one rounded,
// trilinear-filtered quad. A picture is rendered again only when its stamp (what it shows)
// changes, within a budget per monitor-frame; zoom and motion are quad transforms. The big tile
// keeps the direct path's elements while it zooms, through a positioned canvas drawn back with
// the tile's rounding. plugin:omaspaces:tile_pictures = 0 restores the direct path (M1).
#pragma once

#include "common.hpp"
#include "model.hpp"

OMASPACES_NS {
    struct SMonFrame;

    namespace tilefb {
        // One stored picture. Keyed by the board's monitor and the CWorkspace object (not its id:
        // a reorder renames workspaces in place, §9.6, and the picture follows the object).
        struct SPic {
            SP<Render::IFramebuffer> fb;          // stored picture (2x the rest tile), mipmapped
            PHLWORKSPACEREF          ws;          // the workspace it shows; expired -> dropped
            MONITORID                mon = MONITOR_INVALID;
            WsNum                    id  = 0;     // the id it was last drawn under (dump only)
            Vector2D                 size;        // stored pixels
            uint64_t                 stamp  = 0;  // what it shows (stampOf)
            uint64_t                 serial = 0;  // the opening it was rendered in (g->serial)
            bool                     valid  = false;
            Time::steady_tp          lastRender{}, lastUse{};
        };

        // Commit counter of one wl_surface (a window's tree or a live wallpaper layer).
        struct STrack {
            CHyprSignalListener commit, destroy;
            uint64_t            n    = 0;
            bool                dead = false; // set by destroy, pruned at the next decide()
        };

        // The blurred wallpaper of one wallpaper texture (the frost of cards in small tiles):
        // the texture blurred at monitor size by Hyprland's own blur, kept small.
        struct SFrost {
            SP<Render::IFramebuffer> fb;
            WP<Render::ITexture>     src;
            Time::steady_tp          lastUse{};
        };

        // Per monitor: its layer-1 surfaces (Omasense cards) rendered once per opening, without
        // blur, at the pictures' scale, with alpha (QML's per-opening widget snapshot).
        struct SSnap {
            SP<Render::IFramebuffer> fb;
            Vector2D                 size;
            uint64_t                 serial = 0, set = 0, gen = 0;
            bool                     valid = false, blurred = false; // blurred: some card has a blur rule (frost it)
        };

        struct SStats {
            uint64_t renders = 0, draws = 0, fails = 0, mipFails = 0, stale = 0, direct = 0, freed = 0, stripped = 0, nss = 0, snaps = 0, frosts = 0, overlays = 0,
                     bigCanvas = 0, evicted = 0, bigCards = 0, glErrors = 0;
            double   renderUsSum = 0, renderUsMax = 0;
        };

        struct SState {
            std::map<std::pair<MONITORID, const void*>, SP<SPic>> pics;
            std::unordered_map<CWLSurfaceResource*, STrack>       tracks;
            std::unordered_map<const void*, SFrost>               frosts; // by wallpaper texture
            std::unordered_map<MONITORID, SP<SSnap>>              snaps;
            std::unordered_map<MONITORID, SP<Render::IFramebuffer>> bigCards; // the big tile's live cards (ARGB, monitor-sized)
            std::unordered_map<MONITORID, double>                 gpuT0;
            std::unordered_map<MONITORID, int>                    failRun; // consecutive failures; 3 turn the monitor off until a reload
            SP<CEventLoopTimer>                                   expiry;
            uint64_t                                              configGen = 0;
            uint64_t                                              opening   = 0; // g->serial of the last opening from CLOSED (state.cpp enter)
            SStats                                                st;
        };

        // Per monitor-frame decisions, made before the tiles are drawn (drawMonitor).
        enum EMode : uint8_t {
            DIRECT = 0, // the direct path (M1)
            PIC    = 1, // draw the stored picture
            RENDER = 2, // render it, then draw it
            WARM   = 3, // render it, draw nothing (a tile covered by the big tile while OPENING)
        };
        struct SDecision {
            std::unordered_map<WsNum, EMode>    mode;
            std::unordered_map<WsNum, uint64_t> stamp;
            std::vector<int>                    warm; // board indices (f.scratch) to render while covered
            bool                                snap = false; // take the layer-1 snapshot this frame
            float                               Sfb  = 0;
            Vector2D                            stored; // the stored pictures' size (render: twice that)
        };

        // The canvas content of one tile at scale s, top-left at the canvas origin (render.cpp).
        using FnCollect = std::function<void(Render::CRenderContext&, const STilePlan&, float s)>;

        // Whether the picture path is on for this render (option, backend, transform, failures).
        bool enabled(Render::CRenderContext& ctx, const PHLMONITOR& mon);
        // The scale of the pictures' render (4x the rest tile), 0 when off.
        float refScale(const PHLMONITOR& mon, const SFramePlan& p);
        // Decides every tile of the plan: direct, stored picture, render (budget), warm.
        void decide(Render::CRenderContext& ctx, const PHLMONITOR& mon, SMonFrame& f, SDecision& out);
        // The layer-1 snapshot of this opening (out.snap): its element goes first in the pass.
        void addSnapshot(Render::CRenderContext& ctx, const PHLMONITOR& mon, const SDecision& d, const std::function<void(Render::CRenderContext&, float s)>& collectL1);
        // Inside a picture canvas: the frosted cards from the snapshot. False: no snapshot (the
        // caller adds the live layer 1 without blur).
        bool addCards(Render::CRenderContext& ctx, const PHLMONITOR& mon, const STilePlan& tp, float s);
        // The tile's picture element (rendering it first for RENDER and WARM). False: draw direct.
        bool drawPicture(Render::CRenderContext& ctx, const PHLMONITOR& mon, const STilePlan& tp, const SDecision& d, EMode mode, const FnCollect& collect);
        // The big tile while it zooms: direct-path elements through a positioned canvas, drawn
        // back rounded. False: draw direct.
        bool drawBig(Render::CRenderContext& ctx, const PHLMONITOR& mon, const STilePlan& tp, const std::function<void(Render::CRenderContext&)>& collect);
        // Inside the big tile's canvas: its live layer 1 (collect adds it, blur off) rendered
        // into an ARGB buffer and drawn back with the cards frosted from the tile's own
        // wallpaper, as in its picture (design §7.8): Hyprland's live blur at the tile's scale
        // reached past the tile into the scrim and the neighbours. False: the caller adds them.
        bool addBigCards(Render::CRenderContext& ctx, const PHLMONITOR& mon, const STilePlan& tp, const std::function<void(Render::CRenderContext&)>& collect);
        // The big tile near its slot: its picture over the canvas at alpha a (the OPEN hand-over).
        bool drawOverlay(Render::CRenderContext& ctx, const PHLMONITOR& mon, const STilePlan& tp, float a);
        // The overlay's alpha for the big tile at zoom e (1 at the slot, 0 from kOverlayE on).
        float overlayAlpha(float e);
        // Whether the big tile's cards keep their full live blur (frosted pictures, design §6.5).
        bool bigFullBlur();

        void onConfigReloaded();
        void armExpiry();                 // after a close: expire pictures idle for keep_ms
        void dropMonitor(MONITORID id);   // monitor removal
        void releaseAll() noexcept;       // unload (EGL made current first)
        // Debug-only GPU timing: glFinish + timestamps around the monitor pass (debug_gpu).
        void gpuMark(const PHLMONITOR& mon, bool begin);
        std::string dump();
    }
}
