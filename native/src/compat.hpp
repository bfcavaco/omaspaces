// Compatibility and IPC (§9.5): Socket2 events, the custom bus event, the Lua functions, the
// hyprctl command and the QML overlay detection.
//
//   Lua      hl.plugin.omaspaces.toggle([open]) -> handled (boolean)
//            hl.plugin.omaspaces.state() -> { open, state, broken, build, monitors = { { name, active, workspaces } } }
//   hyprctl  hyprctl omaspaces toggle|open|close|state|dump
//   Socket2  openlayer>>bfcavaco-omaspaces / closelayer>>bfcavaco-omaspaces (as the QML overlay),
//            omaspaces>>opened / omaspaces>>closed
//   bus      omaspaces.toggled (bool); registering it is also the one-instance check
#pragma once

#include "common.hpp"

OMASPACES_NS {
    namespace compat {
        // The custom bus event first: false if it already exists (another build is loaded).
        bool registerEvent();
        // config.reloaded: Hyprland 0.57.2's Lua side does not carry plugin events into the new Lua
        // state (hl.on("omaspaces.toggled") then never fires, and removing the event at unload logs
        // "failed to unregister plugin event for lua ...: event not found"). Re-adding it after every
        // reload fixes both. A config file's own hl.on for it still runs before the re-add.
        void reregisterEvent();
        // Lua functions and the hyprctl command. Throws on failure.
        void registerCommands();
        // Unload: event, hyprctl command, Lua functions. Never throws.
        void unregisterAll() noexcept;

        void announceOpened(); // leaving CLOSED (not for a resumed open)
        void announceClosed(); // the CLOSED cleanup

        // The QML overview's layer (namespace bfcavaco-omaspaces) is mapped on some monitor.
        bool qmlOverlayMapped();
        // Bus layer.opened: the QML overlay opening while native is open cancels native.
        void onLayerOpened(const PHLLS& ls);
    }
}
