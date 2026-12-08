// Typed option handles (§5.6): plugin:omaspaces:<name>, registered with addConfigValueV2 and read
// through the handle. Hyprland's own options are read with getConfigValue and a type check, never
// with CConfigValue (its operator* asserts on a type mismatch and aborts the compositor, F27).
//
// Set them from Lua, before or after the load:
//   hl.config({ plugin = { omaspaces = { debug_timing = 1, open_ms = 300 } } })
#pragma once

#include "common.hpp"

OMASPACES_NS {
    template <typename V, typename T>
    struct SOpt {
        SP<V> handle;
        T     def{};
        bool  ok = false; // registered: only then is handle->value() safe (an unbound value asserts)
        T     get() const {
            return ok && handle ? static_cast<T>(handle->value()) : def;
        }
    };

    struct SOptions {
        SOpt<Config::Values::CIntValue, int64_t>       openMs, closeMs, backdropBlur, liveHidden, smallTileHz, prewarmOnAlt, keepVideoAwake, renderMarginMs,
            debugTiming, debugReorderFailStep, tilePictures, tilePicturesFrost, tilePicturesBudget, tilePicturesHz, tilePicturesCap, tilePicturesKeepMs, debugGpu,
            hideNoShare;
        SOpt<Config::Values::CFloatValue, float>       scrimAlpha, debugHoldE;
        SOpt<Config::Values::CStringValue, std::string> openBezier, closeBezier, damage;
    };

    // Creates and registers every option. Options that fail to register keep their defaults.
    void optionsRegister(HANDLE handle, SOptions& o);

    // ---------------------------------------------------------------- Hyprland's options

    // Integer or boolean option, type-checked; nullopt if missing or of another type.
    std::optional<int64_t> hyprInt(const std::string& name);
    bool                   animationsEnabled();  // animations:enabled (default true)
    int                    decorationRounding(); // decoration:rounding (default 0)
    int64_t                directScanout();      // render:direct_scanout (default 0)
}
