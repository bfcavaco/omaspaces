// Assets (§7.4, §8.3): theme and shell values, wallpaper textures for the tiles that do not show
// the live wallpaper layer, and the tile shadow texture.
//
// Nothing here runs on the toggle path. Files are read and images decoded on plugin worker
// threads (std::jthread), cropped to the monitor's aspect (PreserveAspectCrop, centred) and scaled;
// the main thread only uploads the finished pixels (createTexture needs the GL context). Sizes are
// the monitor's pixel size after its transform (m_transformedSize: a rotated output gets portrait
// crops, RR-03).
//
// Quarter-size textures (a quarter of the width and height) for every wallpaper in use, for the
// tiles. Sources are re-read at load, on config.reloaded, when a monitor is added, and when a
// cheap stat() check (every 3 s, main thread) sees a source change:
//   $XDG_STATE_HOME/omarchy/current/theme/colors.toml   background, green (or color2)
//   $XDG_STATE_HOME/omarchy/current/theme/shell.toml    [font] base-size, [spacing] scale, scale-with-font
//   $XDG_CONFIG_HOME/omarchy/shell.toml                 the user's overrides of the same
//   $XDG_STATE_HOME/omarchy/current/background          the general wallpaper (a symlink)
//   $XDG_CONFIG_HOME/omarchy/workspace-backgrounds.json { workspaces: { "<id>": { path } } }
//
// Full-size textures (the monitor's whole pixel size) for the tile that grows to full screen with
// a switch and for the cover after it (§9.4), as QML's fullWallpaper: of the likely target (the
// selection when it is not the active tile; the commit's target). A second worker decodes them,
// latest request per monitor wins. Navigation does not pay for them on the main thread (Round
// A5): a decoded image waits until the selection has stayed on its tile for kFullSettleMs while
// the overview is open (a commit uploads it at once, on the next pickup; after a close without a
// commit it is not uploaded at all), and the last kFullKeep textures and kFullPixKeep decoded
// images per monitor are kept while open, so a tile selected again needs neither a decode nor
// an upload. At CLOSED the decoded images go (releaseIdle); the textures go when the monitor
// goes, or at unload. Memory bound per monitor: kFullKeep full-size textures (2560x1440 is
// 14.7 MB each, 5120x2880 59 MB) at all times, plus kFullPixKeep decoded images and one decode
// in flight while open. Until it is uploaded, the quarter-size texture stands in.
//
// A stop (unload, exit) waits for the image being decoded, if any: it is checked after the decode
// and between the crops, so the stall is one image's decode at most (RR-05).
#pragma once

#include "common.hpp"

OMASPACES_NS {
    struct STheme {
        CHyprColor bg{0x1a / 255.F, 0x1b / 255.F, 0x26 / 255.F, 1.F};    // tokyo-night background
        CHyprColor green{0x9e / 255.F, 0xce / 255.F, 0x6a / 255.F, 1.F}; // tokyo-night green
        double     k = 1.0;                                              // Style.space scale
        bool       loaded = false;
    };

    class CAssets {
      public:
        CAssets() = default;
        ~CAssets();
        CAssets(const CAssets&)            = delete;
        CAssets& operator=(const CAssets&) = delete;

        // Main thread. start(): worker thread, timers, first request. stop(): stop and join the
        // worker, remove the timers, free pending pixels (textures stay until releaseTextures()).
        void start();
        void stop() noexcept;
        void releaseTextures() noexcept;

        // Main thread: re-read the sources and decode what is missing.
        void request(const char* why);

        // Main thread, never blocks: the wallpaper texture of workspace id for mon, or null. full:
        // the tile is at least half the output wide; the full-size texture when it is there.
        SP<Render::ITexture>        wallpaper(WsNum id, const PHLMONITOR& mon, bool full);

        // Main thread: the full-size wallpaper of workspace id for mon (the likely target): decoded
        // unless it is there or on its way, uploaded once the request has stood for
        // kFullSettleMs, or on the next pickup when now (a commit). Never blocks. A request that
        // is now or held (a reorder's renumbered active tile, §9.6) is not displaced by a later
        // plain one of the same monitor (a selection's): it is what the close will show.
        void wantFull(const PHLMONITOR& mon, WsNum id, bool now = false, bool hold = false);
        // Main thread: whether wallpaper(id, mon, true) would give the full-size texture (dump, tests).
        bool hasFull(WsNum id, const PHLMONITOR& mon) const;

        static constexpr int kFullKeep = 3, kFullPixKeep = 2;
        static constexpr int kFullSettleMs = 100;
        // Main thread, at CLOSED: every pending request and decoded image goes (nothing will show
        // them); the textures stay (kFullKeep per monitor).
        void releaseIdle();
        // monitor.preRemoved / removed: its full-size texture and pending decode go.
        void dropMonitor(MONITORID id);

        // A reorder renumbered workspaces (pairs old id -> new id, §9.6): each workspace keeps its
        // wallpaper under its new id, as workspace-backgrounds.json now says. A source read that
        // was requested before (it may have read the file before the rewrite) is applied with the
        // ids kept as they are now, and a new read follows. An empty mapping only does the latter
        // (a rollback rewrote the file back).
        void remapWorkspaces(const std::vector<std::pair<WsNum, WsNum>>& mapping);
        const SP<Render::ITexture>& shadow() const {
            return m_shadow;
        }
        const STheme& theme() const {
            return m_theme;
        }
        std::string describe() const;

        struct SPix { // decoded pixels on their way to the main thread
            int              path = -1;
            int64_t          mtime = 0;
            int              w = 0, h = 0;
            cairo_surface_t* surface = nullptr;
        };
        struct SJob {
            uint64_t                         seq = 0;
            std::string                      configHome, stateHome;
            std::vector<std::pair<int, int>> sizes; // quarter pixel sizes of the monitors
            struct SHave {
                std::string path;
                int64_t     mtime = 0;
                int         w = 0, h = 0;
            };
            std::vector<SHave> have; // textures the main thread already has
            bool               needShadow = false;
        };
        struct SResult {
            uint64_t                         seq = 0;
            STheme                           theme;
            std::vector<std::string>         paths; // every wallpaper path in use
            std::vector<int64_t>             mtimes;
            std::unordered_map<WsNum, int>   wsPath;           // workspace id -> index in paths
            int                              defaultPath = -1; // index of the general wallpaper
            std::vector<SPix>                pixels;           // fresh decodes
            std::vector<SPix>                keep;             // already on the GPU (surface = null)
            cairo_surface_t*                 shadow = nullptr;
            std::vector<std::string>         errors;
        };

        struct SFullKey { // a full-size texture: which file, which version, which size
            std::string path;
            int64_t     mtime = 0;
            int         w = 0, h = 0;
            bool        operator==(const SFullKey&) const = default;
        };
        struct SFullDone { // a full-size decode on its way to the main thread
            MONITORID        mon = MONITOR_INVALID;
            WsNum            id  = 0; // the workspace it was asked for (dump)
            SFullKey         key;
            cairo_surface_t* surface = nullptr;
            std::string      error;
        };

      private:
        void worker(std::stop_token st);
        void fullWorker(std::stop_token st);
        void pickup();
        // Uploads what may go up now; returns the ms until the next deferred upload, or -1.
        int  pickupFull();
        void checkSources();
        void apply(SResult& r);
        static void freeResult(SResult& r) noexcept;

        struct STex {
            int                  path = -1; // index in m_paths
            int64_t              mtime = 0;
            int                  w = 0, h = 0;
            SP<Render::ITexture> tex;
        };

        std::jthread                   m_thread;
        mutable std::mutex             m_mutex;
        std::condition_variable_any    m_cv;
        std::optional<SJob>            m_job;    // guarded by m_mutex
        std::optional<SResult>         m_result; // guarded by m_mutex
        bool                           m_busy = false; // guarded by m_mutex
        uint64_t                       m_seq  = 0;
        const char*                    m_deferred = nullptr; // a request that came while one was in flight

        SP<CEventLoopTimer>            m_pickupTimer, m_watchTimer;
        std::string                    m_sourceSig;
        STheme                         m_theme;
        SP<Render::ITexture>           m_shadow;
        std::vector<std::string>       m_paths;
        std::vector<int64_t>           m_mtimes;
        std::unordered_map<WsNum, int> m_wsPath;
        int                            m_defaultPath = -1;
        uint64_t                       m_pinnedSeq   = 0; // results up to this request keep the current ids (remapWorkspaces)
        std::vector<STex>              m_textures;
        uint64_t                       m_uploads = 0;

        // full-size textures
        struct SFullTex {
            SFullKey             key;
            WsNum                id = 0;
            SP<Render::ITexture> tex;
        };
        struct SFullPixel { // decoded, its upload deferred (main thread)
            SFullKey         key;
            WsNum            id      = 0;
            cairo_surface_t* surface = nullptr;
        };
        struct SFullWant { // requested and not uploaded yet (main thread)
            SFullKey        key;
            WsNum           id = 0;
            Time::steady_tp since{}, uploadAt{};
            bool            failed = false; // not asked for again until the file or the size changes
            bool            now    = false; // a commit's: uploaded on the next pickup, in any state
            bool            hold   = false; // a renumbered active's: not displaced by a plain request
        };
        static void freePixels(std::deque<SFullPixel>& d) noexcept;
        std::jthread                                          m_fullThread;
        std::condition_variable_any                           m_fullCv;
        std::map<MONITORID, std::pair<SFullKey, WsNum>>       m_fullJobs;         // guarded by m_mutex: the latest request per monitor
        std::vector<SFullDone>                                m_fullDone;         // guarded by m_mutex
        bool                                                  m_fullBusy = false; // guarded by m_mutex
        std::unordered_map<MONITORID, SFullWant>              m_fullWanted;       // main thread
        // main thread: requests made before the first asset read applied (no paths yet), asked
        // again by apply() (review rvbmerge: they were dropped and never asked again)
        std::unordered_map<MONITORID, std::pair<WsNum, bool>> m_fullPending;
        std::unordered_map<MONITORID, std::deque<SFullTex>>   m_full;             // main thread, most recently wanted first
        std::unordered_map<MONITORID, std::deque<SFullPixel>> m_fullPix;          // main thread, newest first
        uint64_t                                              m_fullUploads = 0, m_fullDecodes = 0, m_fullReused = 0;
    };
}
