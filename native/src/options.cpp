#include "options.hpp"
#include "guard.hpp"

OMASPACES_NS {
    namespace {
        using Config::Values::CFloatValue;
        using Config::Values::CIntValue;
        using Config::Values::CStringValue;

        void addInt(HANDLE h, SOpt<CIntValue, int64_t>& o, const char* name, const char* desc, int64_t def, int64_t min, int64_t max) {
            o.def    = def;
            o.handle = makeShared<CIntValue>(name, desc, def, Config::Values::SIntValueOptions{.min = min, .max = max});
            o.ok     = HyprlandAPI::addConfigValueV2(h, o.handle);
            if (!o.ok)
                logErr("option {} was not registered; using the default {}", name, def);
        }

        void addFloat(HANDLE h, SOpt<CFloatValue, float>& o, const char* name, const char* desc, float def) {
            o.def    = def;
            o.handle = makeShared<CFloatValue>(name, desc, def);
            o.ok     = HyprlandAPI::addConfigValueV2(h, o.handle);
            if (!o.ok)
                logErr("option {} was not registered; using the default {}", name, def);
        }

        void addString(HANDLE h, SOpt<CStringValue, std::string>& o, const char* name, const char* desc, const char* def) {
            o.def    = def;
            o.handle = makeShared<CStringValue>(name, desc, std::string{def});
            o.ok     = HyprlandAPI::addConfigValueV2(h, o.handle);
            if (!o.ok)
                logErr("option {} was not registered; using the default {}", name, def);
        }
    }

    void optionsRegister(HANDLE h, SOptions& o) {
        addInt(h, o.openMs, "plugin:omaspaces:open_ms", "Overview open (shrink) duration in ms", 300, 0, 60000);
        addInt(h, o.closeMs, "plugin:omaspaces:close_ms", "Overview close (grow) duration in ms", 220, 0, 60000);
        addString(h, o.openBezier, "plugin:omaspaces:open_bezier", "Open curve x1,y1,x2,y2 (0.3,0,0.15,1 is the QML 1.7.5 open)", "0.23,1,0.32,1");
        addString(h, o.closeBezier, "plugin:omaspaces:close_bezier", "Close and reversal curve x1,y1,x2,y2", "0.23,1,0.32,1");
        addFloat(h, o.scrimAlpha, "plugin:omaspaces:scrim_alpha", "Alpha of the background colour over the desktop", 0.72F);
        addInt(h, o.backdropBlur, "plugin:omaspaces:backdrop_blur", "0 off, 1 live blur, 2 xray (reuse the cached pre-blur)", 1, 0, 2);
        addInt(h, o.liveHidden, "plugin:omaspaces:live_hidden", "Wake and pump the hidden tile workspaces", 1, 0, 1);
        addInt(h, o.smallTileHz, "plugin:omaspaces:small_tile_hz", "0 = full rate; else frame callbacks for small tiles at this rate", 0, 0, 240);
        addInt(h, o.prewarmOnAlt, "plugin:omaspaces:prewarm_on_alt", "Wake the hidden boards on a lone Alt press (experiment)", 0, 0, 1);
        addInt(h, o.keepVideoAwake, "plugin:omaspaces:keep_video_awake", "Keep video windows unsuspended while closed (experiment)", 0, 0, 1);
        addInt(h, o.renderMarginMs, "plugin:omaspaces:render_margin_ms", "Render margin of the presentation prediction; -1 = from render times", -1, -1, 50);
        addString(h, o.damage, "plugin:omaspaces:damage", "full (M1) or commit (M2)", "full");
        addInt(h, o.tilePictures, "plugin:omaspaces:tile_pictures", "M2 tile pictures (cached, mipmapped); 0 = the direct path (M1)", 1, 0, 1);
        addInt(h, o.tilePicturesFrost, "plugin:omaspaces:tile_pictures_frost", "Frost the cards of small tiles with the tile's own wallpaper (QML's look)", 1, 0, 1);
        addInt(h, o.tilePicturesBudget, "plugin:omaspaces:tile_pictures_budget", "Tile picture renders per monitor-frame while open (0 = unlimited)", 2, 0, 64);
        addInt(h, o.tilePicturesHz, "plugin:omaspaces:tile_pictures_hz", "Renders per second of a busy tile that is not selected (0 = every frame)", 30, 0, 240);
        addInt(h, o.tilePicturesCap, "plugin:omaspaces:tile_pictures_cap", "Pictures kept per monitor beyond the visible tiles", 12, 0, 64);
        addInt(h, o.tilePicturesKeepMs, "plugin:omaspaces:tile_pictures_keep_ms", "Pictures kept this long after a close (ms)", 30000, 0, 600000);
        addInt(h, o.hideNoShare, "plugin:omaspaces:hide_no_screen_share", "Black boxes for no_screen_share windows and layers in the tiles (D16; 0 = shown)", 0, 0, 1);
        addFloat(h, o.debugHoldE, "plugin:omaspaces:debug_hold_e", "Tests: draw OPEN at this zoom e (-1 off)", -1.F);
        addInt(h, o.debugGpu, "plugin:omaspaces:debug_gpu", "Tests: glFinish-timed monitor pass in the timing log", 0, 0, 1);
        addInt(h, o.debugTiming, "plugin:omaspaces:debug_timing", "Write the timing log (tests)", 0, 0, 1);
        addInt(h, o.debugReorderFailStep, "plugin:omaspaces:debug_reorder_fail_step", "Tests: the Nth rename of each reorder fails (0 = never)", 0, 0, 64);
    }

    std::optional<int64_t> hyprInt(const std::string& name) {
        const auto* mgr = Config::mgr().get();
        if (!mgr)
            return std::nullopt;
        const auto r = Config::mgr()->getConfigValue(name);
        if (!r.dataptr || !*r.dataptr || !r.type)
            return std::nullopt;
        if (*r.type == typeid(Config::INTEGER))
            return *reinterpret_cast<const Config::INTEGER*>(*r.dataptr);
        if (*r.type == typeid(Config::BOOL))
            return *reinterpret_cast<const Config::BOOL*>(*r.dataptr) ? 1 : 0;
        logOnce(name.c_str(), std::format("option {} has an unexpected type; using the default", name));
        return std::nullopt;
    }

    bool animationsEnabled() {
        return hyprInt("animations:enabled").value_or(1) != 0;
    }

    int decorationRounding() {
        return static_cast<int>(std::clamp<int64_t>(hyprInt("decoration:rounding").value_or(0), 0, 200));
    }

    int64_t directScanout() {
        return hyprInt("render:direct_scanout").value_or(0);
    }
}
