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

        // The closing-window error (T7) is Hyprland's own: unmapWindow() starts a 0.01 px move of
        // the window (Window.cpp, "it has to be animated"; a fullscreen window also shrinks back)
        // and onUnmap() drops its workspace. Each animation tick until the client destroys the
        // surface hands that move to CWindowEffectsController::onPositionUpdate(), and the wobble
        // transformer it makes asks CWobbleTransformer::shouldEnable() 8 times (onPositionUpdate,
        // record(), the window's damage through transformBoxForDamage() and active(), the wobble's
        // tick listener; up to 11 while a larger move keeps it going). shouldEnable() asks the
        // fullscreen controller, which has no handler for a window without a workspace: "window
        // foot doesn't have FS handler assinged" in Hyprland's log. Measured in nested runs with
        // log markers (no debugger): none with wobble disabled or a no_wobble rule; the same lines
        // with the overview closed and without the plugin whenever a tick falls between a
        // client's unmap and its destroy (some of T8's teardown closes; a client that waits 100 ms
        // logs about 400). T7 measured 8-16 per close while our tiles draw a blurred layer-1
        // surface (the Omasense cards: since Round A only the big tile, while OPENING and
        // CLOSING), so the window's no_wobble property is set for the fade and shouldEnable()
        // returns before that question; kept for every state but CLOSED, whatever the tiles draw;
        // at CLOSED it is left to Hyprland. Only at the setprop level, never over a value someone
        // else set there; taken back if the window maps again (an X11 window can) and at unload.
        // Not this: the same line at a new window's first commit, before it has a workspace,
        // which Hyprland logs after some config loads with or without the plugin (an early rule
        // read with a fullscreen matcher; T7 winopen).
        //
        // Bus window.close (inside unmapWindow) while the overview is drawn (not CLOSED).
        void onWindowClose(const PHLWINDOW& w);
        // Bus window.open: a window we quieted maps again; its property goes back.
        void onWindowOpen(const PHLWINDOW& w);
        // At open: the windows already fading out (closed just before) are quieted too.
        void quietClosingWindows();
        // Unload: every property we set goes back.
        void releaseQuieted() noexcept;

        // Unload, monitor removal, CLOSED: every blur rule we turned off goes back (render.cpp: they are
        // back by the end of each render already; this is the backstop).
        void releaseBlurOffs() noexcept;
        // At CLOSED and at unload: if the desktop's layers were drawn without blur during the
        // overview, every monitor's pre-blur is marked dirty, so the next render makes it again
        // from the blurred layers (none stays from the overview).
        void blurBack() noexcept;
    }
}
