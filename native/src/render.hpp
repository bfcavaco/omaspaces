// The stage listener and the per-monitor draw list (§7.1-7.2, A.4).
#pragma once

#include "common.hpp"

OMASPACES_NS {
    struct SMonFrame;

    namespace render {
        // Bus render.stage: BEGIN (prediction, transitions), POST_WINDOWS (draw; LAST_MOMENT is
        // the fallback), POST (pump, damage, watchdog count). Ignores what our nested calls re-emit.
        void onStage(const Event::SRenderStageEvent& ev);

        // Frame data and the presented listener of a monitor (init, monitor.added).
        void attachMonitor(const PHLMONITOR& mon);
        // monitor.preRemoved / removed: drop its frame data.
        void detachMonitor(const PHLMONITOR& mon);

        // hyprctl omaspaces dump: state and each monitor's last plan, one line per tile.
        std::string dump();
    }
}
