// Assets (§7.4, §8.3): theme and shell values, wallpaper textures for the tiles that do not show
// the live wallpaper layer, and the tile shadow texture.
//
// Nothing here runs on the toggle path. Files are read and images decoded on a plugin worker
// thread (std::jthread), cropped to the monitor's aspect (PreserveAspectCrop, centred) and scaled
// to a quarter of the monitor's pixel size; the main thread only uploads the finished pixels
// (createTexture needs the GL context). Sources are re-read at load, on config.reloaded, when a
// monitor is added, and when a cheap stat() check (every 3 s, main thread) sees a source change:
//   $XDG_STATE_HOME/omarchy/current/theme/colors.toml   background, green (or color2)
//   $XDG_STATE_HOME/omarchy/current/theme/shell.toml    [font] base-size, [spacing] scale, scale-with-font
//   $XDG_CONFIG_HOME/omarchy/shell.toml                 the user's overrides of the same
//   $XDG_STATE_HOME/omarchy/current/background          the general wallpaper (a symlink)
//   $XDG_CONFIG_HOME/omarchy/workspace-backgrounds.json { workspaces: { "<id>": { path } } }
//
// TODO(stage 2): full-size wallpaper textures for the target tile of a close with a switch
// (§9.4 cover). wallpaper(..., big = true) returns the quarter-size texture for now.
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

        // Main thread, never blocks: the wallpaper texture of workspace id for mon, or null.
        SP<Render::ITexture>        wallpaper(WsNum id, const PHLMONITOR& mon, bool big);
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

      private:
        void worker(std::stop_token st);
        void pickup();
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
        std::vector<STex>              m_textures;
        uint64_t                       m_uploads = 0;
    };
}
