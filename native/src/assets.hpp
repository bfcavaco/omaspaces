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
// a switch and for the cover after it (§9.4), as QML's fullWallpaper: one per monitor, of the
// likely target (the selection when it is not the active tile; the commit's target). A second
// worker decodes them, latest request per monitor wins; the texture stays until another workspace
// of that monitor is wanted, the monitor goes, or unload. Memory bound: one full-size texture per
// monitor (5120x2880 is 59 MB), plus one decoded image in flight per monitor while it is replaced.
// Until it is uploaded, the quarter-size texture stands in.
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

        // Main thread: decode the full-size wallpaper of workspace id for mon (the likely target),
        // unless it is there or on its way. Never blocks.
        void wantFull(const PHLMONITOR& mon, WsNum id);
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
        void pickupFull();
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
        std::jthread                              m_fullThread;
        std::condition_variable_any               m_fullCv;
        std::map<MONITORID, std::pair<SFullKey, WsNum>> m_fullJobs; // guarded by m_mutex: the latest request per monitor
        std::vector<SFullDone>                    m_fullDone;         // guarded by m_mutex
        bool                                      m_fullBusy = false; // guarded by m_mutex
        std::unordered_map<MONITORID, SFullKey>   m_fullWanted;       // requested and not uploaded yet (main thread)
        std::unordered_map<MONITORID, SFullTex>   m_full;             // at most one per monitor
        uint64_t                                  m_fullUploads = 0;
    };
}
