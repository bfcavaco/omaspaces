// Shared basics: the namespace macro and a few small types every module uses.
#pragma once

#include "hypr.hpp"

// Everything of ours lives in namespace omaspaces with hidden visibility, so no symbol of ours
// reaches .dynsym (symgate.sh checks it) and nothing can interpose on it. GCC applies the
// attribute per namespace body, not per namespace, so EVERY file opens the namespace with this
// macro and never with a plain "namespace omaspaces". (No -fvisibility=hidden: that would also
// make Hyprland's globals private copies, F20.)
#define OMASPACES_NS namespace omaspaces __attribute__((visibility("hidden")))

OMASPACES_NS {
    // Hyprland's numbered workspace id (HLWorkspace.hpp:32).
    using WsNum = Workspace::WorkspaceIDContainer;

    inline constexpr const char* kPluginName  = "omaspaces-native";
    inline constexpr const char* kLuaNs       = "omaspaces";
    inline constexpr const char* kEventName   = "omaspaces.toggled";
    inline constexpr const char* kQmlLayer    = "bfcavaco-omaspaces"; // the QML overlay's layer namespace
    inline constexpr int         kSlots       = 10;                   // workspaces per block (QML root.slots)
    inline constexpr int         kBaseTiles   = 5;                    // always shown per block (QML)
    inline constexpr int         kMaxTiles    = 40;                   // per monitor board

    // The build id (first 12 hex digits of the build hash). Only main.cpp is compiled with
    // -DOMASPACES_BUILD_ID, so the other objects stay cached across builds.
    const char* buildId() noexcept;

    // CLOCK_MONOTONIC nanoseconds (steady_clock is CLOCK_MONOTONIC on Linux).
    inline int64_t ns(Time::steady_tp t) {
        return std::chrono::duration_cast<std::chrono::nanoseconds>(t.time_since_epoch()).count();
    }
    inline int64_t nowNs() {
        return ns(std::chrono::steady_clock::now());
    }
    inline float msBetween(Time::steady_tp a, Time::steady_tp b) { // b - a in ms
        return std::chrono::duration<float, std::milli>(b - a).count();
    }
}
