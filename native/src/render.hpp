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

        // The closing-window error (T7): while our tiles draw a blurred layer-1 surface (the
        // Omasense cards), every frame of a window's fade-out (unmapped, not yet destroyed) asks
        // its wobble transformer whether it may wobble (after the render stages, before the next
        // animation tick; the exact caller is not known), and shouldEnable() asks the fullscreen
        // controller, which dropped that window's handler at the unmap: "window foot doesn't
        // have FS handler assinged" in Hyprland's log, 8 times per frame (measured in the
        // live-light scene: none with blur off, with wobble off or without the nested layer 1,
        // none with the overview closed). The window's no_wobble property is set for the fade, so
        // shouldEnable() returns before that question. Only at the setprop level, never over a
        // value someone else set there; taken back if the window maps again (an X11 window can)
        // and at unload.
        //
        // Bus window.close (inside unmapWindow) while the overview is drawn (not CLOSED).
        void onWindowClose(const PHLWINDOW& w);
        // Bus window.open: a window we quieted maps again; its property goes back.
        void onWindowOpen(const PHLWINDOW& w);
        // At open: the windows already fading out (closed just before) are quieted too.
        void quietClosingWindows();
        // Unload: every property we set goes back.
        void releaseQuieted() noexcept;
    }
}
