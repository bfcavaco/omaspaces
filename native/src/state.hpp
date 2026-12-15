// The single heap state object (§10.2) and the state machine (§6, A.3).
#pragma once

#include "common.hpp"
#include "anim.hpp"
#include "options.hpp"
#include "model.hpp"
#include "assets.hpp"
#include "live.hpp"
#include "input.hpp"
#include "hooks.hpp"
#include "reorder.hpp"
#include "tilefb.hpp"

OMASPACES_NS {
    enum class EState : uint8_t {
        CLOSED,
        OPENING,
        OPEN,
        CLOSING,
        CANCELLED,
    };
    const char* stateName(EState s);

    struct SKeyStamp {
        Time::steady_tp at{};   // the key's own time (SKeyEvent::timeMs), clamped
        Time::steady_tp seen{}; // when our bus listener saw it
    };

    // A layer surface whose blur rule we turned off for a moment (render.cpp): the content of the
    // rule's setprop slot before, put back as it was.
    struct SBlurSaved {
        PHLLSREF            ls;
        std::optional<bool> setProp;
    };

    // Per monitor, keyed by MONITORID; dropped on monitor.preRemoved/removed.
    struct SMonFrame {
        std::optional<Time::steady_tp> lastPresented, lastPump;
        Time::steady_tp                t{};   // predicted presentation time of the frame being rendered
        Time::steady_tp                now{}; // when its RENDER_BEGIN ran
        bool                           drawn = false, main = false;
        int                            postsWithoutDraw = 0;
        uint64_t                       renders = 0;
        SAnim                          grey; // 0 in colour, 1 dimmed (the monitors without the selection)
        SBoard                         board;
        SFramePlan                     plan;
        std::array<STilePlan, kMaxTiles> scratch; // planFrame's working set (no allocation per frame)
        std::vector<SBlurSaved>        deskBlurOff; // RENDER_BEGIN to POST_WINDOWS: the desktop's layers 0 and 1 under the scrim, unblurred
        int                            deskOffs = 0; // how many in this render (debug)
        bool                           preBlurStale = false; // its pre-blur may hold them unblurred: made again at full screen
        tilefb::SDecision              pictures; // this render's tile picture decisions (tilefb.hpp)
        CHyprSignalListener            presented;
    };

    struct SDiag {
        std::string         stateDir;
        bool                stateDirOk = false;
        std::string         timing; // pending debug_timing lines
        int                 timingFd     = -1;
        bool                timingFailed = false;
        int64_t             timingBytes  = 0; // size of timing.log (capped)
        SP<CEventLoopTimer> flushTimer;
        int                 faults = 0;
        bool                inFault = false;
        std::set<std::string> once; // logOnce / notifyOnce keys
        bool                cleanExitWritten = false;
        std::string         sig = "?"; // HYPRLAND_INSTANCE_SIGNATURE at load (gone by the unload at a shutdown)
    };

    struct SState {
        HANDLE                                    handle = nullptr;

        // §6.1
        EState                                    state  = EState::CLOSED;
        uint64_t                                  serial = 0;
        SAnim                                     zoom;   // e: 0 = in its tile, 1 = full screen; one timeline for all monitors
        SAnim                                     others; // non-big tiles (M1: their shadows and frames only)
        SAnim                                     decor;  // the big tile's shadow and frame: in at OPEN, out at CLOSING
        // One zoom timeline per tile, keyed by monitor and workspace id: QML's Behavior on scale
        // per delegate (Service.qml:1559-1566). Whenever a tile's target changes (selected or
        // not, active or not, big or not) it is retargeted from the value it has, so no tile
        // ever snaps and a tile selected again continues from where it is (reconcileZoom).
        // Missing = 1. Cleared at each open.
        std::map<std::pair<MONITORID, WsNum>, SAnim> tileZoom;
        SSelection                                sel;
        // The selection moved since this open (D18): from then on the active tile zooms when
        // selected, as the others do. At the open the selection is the active tile, at 1.
        bool                                      navigated = false;
        std::map<MONITORID, WsNum>                big;      // origin (opening) or target (closing) per monitor
        std::set<MONITORID>                       switched; // monitors a commit switched (texture instead of live wallpaper)
        std::optional<Time::steady_tp>            coverUntil;
        std::optional<SKeyStamp>                  lastKey;
        int                                       inside          = 0; // > 0 inside our nested renderer calls
        bool                                      broken          = false;
        bool                                      unloading       = false; // cleanup() started: toggle() declines (no re-entry from its closed announce)
        bool                                      drawnSinceOpen  = false;
        int                                       framesSinceOpen = 0;
        bool                                      closedPending   = false;
        bool                                      announced       = false; // Socket2 openlayer posted, closelayer not yet
        Time::steady_tp                           closedAt{};
        std::string                               brokenWhy;

        Hyprutils::Animation::CBezierCurve        openCurve, closeCurve;
        std::string                               openCurveSrc, closeCurveSrc;
        bool                                      animsOn  = true;
        int                                       rounding = 0; // decoration:rounding

        UP<SEventLoopDoLaterLock>                 closedLater;
        SP<CEventLoopTimer>                       watchdog;
        std::vector<CHyprSignalListener>          listeners;
        std::unordered_map<MONITORID, SMonFrame>  frames;
        std::vector<PHLWINDOWREF>                 quieted; // windows whose no_wobble we set for their fade-out (render.hpp)

        SOptions                                  opt;
        CAssets                                   assets;
        SLiveState                                live;
        SInputState                               input;
        SReorder                                  reorder; // M3a (reorder.hpp)
        tilefb::SState                            tilefb;  // M2 tile pictures (tilefb.hpp)
        SDiag                                     diag;
        SHooks                                    hooks;

        // compat
        SP<Event::CEventBus::CCustomEvent>        toggledEvent;
        SP<IPC::Socket1::SCommand>                hyprctl;
        bool                                      luaToggle = false, luaState = false, luaFollow = false;

        // counters (dump, tests)
        uint64_t                                  toggles = 0, draws = 0, nestedPreBlurs = 0, culledTiles = 0;
        uint64_t                                  cursorRedraws = 0; // software cursors recorded again over a LAST_MOMENT draw (RR-04)
        uint64_t                                  blurOffs = 0;      // layer surfaces drawn with their blur rule off (render.cpp)
        bool                                      deskUnblurred = false; // since the open: a pre-blur may hold unblurred layers (render.cpp)
    };

    // The only static of the plugin: created in PLUGIN_INIT, deleted in PLUGIN_EXIT.
    extern SState* g;

    // ---------------------------------------------------------------- transitions (§6.3)

    // Lua, hyprctl; main thread. want: nullopt toggles, true opens, false closes. Returns
    // "handled": false when native declines and the bind should open QML instead.
    bool toggle(std::optional<bool> want, const char* source) noexcept;

    // OPENING/OPEN -> CLOSING towards big (targets), anchored at t0.
    void beginClose(Time::steady_tp t0);

    // Escape (and a commit with nothing to commit): OPENING/OPEN -> CLOSING towards the active
    // workspaces, anchored at the key.
    void closeOverview(const char* why);

    // Enter, Space, a click on tile s: switch now (§9.3), then close towards it.
    void commit(const SSelection& s);

    // Move the selection (arrows, Tab, hover), animating the zoom and the greys from t. A
    // selection that is no longer shown (the pointer over empty space) shrinks back.
    void select(const SSelection& s, Time::steady_tp t);

    // Bus workspace.active while OPENING or OPEN: a switch that is not ours (a bind, a client's
    // activation) on the focused monitor moves the selection to the new active tile, shown, as
    // QML's open picks it. Our own commit switches in CLOSING, so it never comes here.
    void followActive(const PHLWORKSPACE& ws);

    // Bus workspace.active while not CLOSED, any monitor: the tile that became active and the one
    // that stopped being active get their zoom target again (an active tile is never zoomed).
    void onActiveChanged(const PHLWORKSPACE& ws);

    // The zoom of tile (mon, ws) at t: its timeline, 1 without one.
    float tileZoomAt(MONITORID mon, WsNum ws, Time::steady_tp t);

    // Every tile whose zoom target changed (selected or not, active or not, big or not) is
    // retargeted at t from the zoom it has (QML's Behavior on scale, per delegate).
    void reconcileZoom(Time::steady_tp t);

    // Monitor added or removed while not CLOSED (§10.5): the new monitor gets its origin tile and
    // grey; without the selection's monitor, the selection moves to the focused (or first) monitor;
    // with no usable monitor left, CANCELLED.
    void onMonitorAdded(const PHLMONITOR& mon);
    void onMonitorRemoved(const PHLMONITOR& mon);

    // RENDER_BEGIN, at the frame's predicted presentation time: due transitions.
    void tick(Time::steady_tp t);

    // Lock, QML overlay opened, no monitors, watchdog, fault, unload: CLOSED without animation.
    // inlineCtx = false inside a render stage or a dispatch (the cleanup is deferred).
    void cancelNow(bool inlineCtx, const char* why);

    // The watchdog fired or faults piled up: cancel, notify once; toggle() declines from now on.
    void markBroken(const char* why);

    // The CLOSED cleanup (§6.3), inline or from the tracked doLater.
    void closedSideEffects();

    // Re-read the curves and the Hyprland options the frames use (load, config.reloaded, open).
    void refreshSettings();

    // ---------------------------------------------------------------- queries

    bool                       locked();
    bool                       openish(); // OPENING or OPEN
    float                      openMs();
    float                      closeMs();
    float                      frameMs(); // one refresh of the fastest monitor
    void                       damageAll();
    std::map<MONITORID, WsNum> activePerMonitor();
    SSelection                 focusedActive();
    SMonFrame&                 frameOf(const PHLMONITOR& mon);
    PHLMONITOR                 monitorById(MONITORID id);
}
