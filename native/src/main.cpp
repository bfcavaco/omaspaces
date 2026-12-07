// Entry points (§5.4, §10): API hash and dladdr checks, registration, and the unload order of
// §10.10. Every entry point is noexcept or throws only out of PLUGIN_INIT, which Hyprland catches
// (it logs "crashed in init" and unloads the plugin).
#include "state.hpp"
#include "guard.hpp"
#include "compat.hpp"
#include "render.hpp"

#include <dlfcn.h>

#ifndef OMASPACES_BUILD_ID
#define OMASPACES_BUILD_ID "dev"
#endif

OMASPACES_NS {
    const char* buildId() noexcept {
        return OMASPACES_BUILD_ID;
    }

    namespace {
        // F20: Hyprland's singletons must be Hyprland's, not private copies in this .so (that is
        // what -fvisibility=hidden would do; symgate.sh checks the file, this checks the process).
        bool globalsAreHyprlands(std::string& why) {
            Dl_info hl{}, rend{}, seat{}, self{};
            if (!dladdr(reinterpret_cast<const void*>(&__hyprland_api_get_hash), &hl) || !dladdr(reinterpret_cast<const void*>(&g_pHyprRenderer), &rend) ||
                !dladdr(reinterpret_cast<const void*>(&g_pSeatManager), &seat) || !dladdr(reinterpret_cast<const void*>(&globalsAreHyprlands), &self)) {
                why = "dladdr failed";
                return false;
            }
            if (hl.dli_fbase == self.dli_fbase) {
                why = "__hyprland_api_get_hash resolved inside the plugin";
                return false;
            }
            if (rend.dli_fbase != hl.dli_fbase || seat.dli_fbase != hl.dli_fbase) {
                why = std::format("Hyprland's globals did not bind to Hyprland (g_pHyprRenderer in {}, g_pSeatManager in {})", rend.dli_fname ? rend.dli_fname : "?",
                                  seat.dli_fname ? seat.dli_fname : "?");
                return false;
            }
            std::error_code ec;
            const auto      exe = std::filesystem::read_symlink("/proc/self/exe", ec);
            if (ec || exe != "/usr/bin/Hyprland") {
                why = std::format("the compositor is not /usr/bin/Hyprland ({})", ec ? ec.message() : exe.string());
                return false;
            }
            return true;
        }

        void writeCleanExit() {
            if (g->diag.cleanExitWritten)
                return;
            const char* sig = getenv("HYPRLAND_INSTANCE_SIGNATURE");
            if (appendStateFile("clean-exit", std::format("{} {}\n", OMASPACES_BUILD_ID, sig && *sig ? sig : "?")))
                g->diag.cleanExitWritten = true;
        }

        void init() {
            diagInit();
            optionsRegister(g->handle, g->opt);
            // One instance: the custom event exists while a build of ours is loaded (§5.4).
            if (!compat::registerEvent())
                throw std::runtime_error("another Omaspaces native build is loaded (the bus event omaspaces.toggled exists)");
            compat::registerCommands();
            refreshSettings();

            auto& ev = Event::bus()->m_events;
            auto& L  = g->listeners;
            L.emplace_back(ev.render.stage.listen([](const Event::SRenderStageEvent& e) { render::onStage(e); }));
            L.emplace_back(g_pSessionLockManager->m_events.lock.listen([] { // synchronous: keys must reach the lock surface
                if (g)
                    guarded("lock", [] { cancelNow(true, "session locked"); });
            }));
            L.emplace_back(ev.layer.opened.listen([](const PHLLS& ls) {
                if (g)
                    guarded("layer opened", [&] { compat::onLayerOpened(ls); });
            }));
            L.emplace_back(ev.monitor.added.listen([](const PHLMONITOR& m) {
                if (g)
                    guarded("monitor added", [&] {
                        render::attachMonitor(m);
                        onMonitorAdded(m);
                        g->assets.request("monitor added");
                    });
            }));
            L.emplace_back(ev.monitor.preRemoved.listen([](const PHLMONITOR& m) {
                if (g)
                    guarded("monitor preRemoved", [&] { render::detachMonitor(m); });
            }));
            L.emplace_back(ev.monitor.removed.listen([](const PHLMONITOR& m) {
                if (g)
                    guarded("monitor removed", [&] { render::detachMonitor(m); });
            }));
            // Hyprland re-runs updateSuspendedStates inside these (F26); live::reassert answers in the same call.
            L.emplace_back(ev.workspace.active.listen([](const PHLWORKSPACE&) {
                if (g)
                    guarded("reassert", [] { live::reassert("workspace.active"); });
            }));
            L.emplace_back(ev.workspace.specialActive.listen([](const PHLWORKSPACE&, const PHLMONITOR&) {
                if (g)
                    guarded("reassert", [] { live::reassert("workspace.specialActive"); });
            }));
            L.emplace_back(ev.workspace.moveToMonitor.listen([](const PHLWORKSPACE&, const PHLMONITOR&) {
                if (g)
                    guarded("reassert", [] { live::reassert("workspace.moveToMonitor"); });
            }));
            L.emplace_back(ev.window.moveToWorkspace.listen([](const PHLWINDOW&, const PHLWORKSPACE&) {
                if (g)
                    guarded("reassert", [] { live::reassert("window.moveToWorkspace"); });
            }));
            L.emplace_back(ev.config.reloaded.listen([] {
                if (g)
                    guarded("config reloaded", [] {
                        compat::reregisterEvent();
                        refreshSettings();
                        g->assets.request("config reloaded");
                    });
            }));
            L.emplace_back(ev.exit.listen([] {
                if (g)
                    guarded("exit", [] { writeCleanExit(); });
            }));
            input::init();

            for (const auto& m : State::monitorState()->monitors())
                render::attachMonitor(m);
            g->assets.start();
            logInfo("Omaspaces native {} loaded (state folder {})", OMASPACES_BUILD_ID, stateDir());
            tlog("load", "build={} monitors={}", OMASPACES_BUILD_ID, State::monitorState()->monitors().size());
        }

        // §10.10, idempotent, never throws.
        void cleanup() noexcept {
            if (!g)
                return;
            tlog("unload", "state={} announced={} closed_pending={}", stateName(g->state), g->announced ? 1 : 0, g->closedPending ? 1 : 0);
            input::exit(); // 1. key handler, pointer grab, key repeat timer
            try {          // 2. listeners: no more calls into this .so
                g->listeners.clear();
                for (auto& [id, f] : g->frames)
                    f.presented.reset();
            } catch (...) {}
            try { // 3. timers
                if (g->watchdog) {
                    g_pEventLoopManager->removeTimer(g->watchdog);
                    g->watchdog.reset();
                }
            } catch (...) {}
            g->assets.stop(); // 4. join the decoder thread (and remove its timers)
            try {             // 5. tracked doLaters
                g->closedLater.reset();
                g->input.releaseLater.reset();
                g->live.reassertLater.reset();
            } catch (...) {}
            try { // 6. hand the desktop back, unless Hyprland is shutting down
                const bool shuttingDown = g_pCompositor && g_pCompositor->m_isShuttingDown;
                const bool touched      = g->state != EState::CLOSED || g->closedPending || g->announced;
                if (!shuttingDown && touched) {
                    live::handBack();
                    Pointer::Cursor::overrideController->unsetOverride(Pointer::Cursor::CURSOR_OVERRIDE_SPECIAL_ACTION);
                    if (g->announced)
                        compat::announceClosed();
                    damageAll();
                }
                g->state         = EState::CLOSED;
                g->closedPending = false;
            } catch (...) {}
            compat::unregisterAll();      // 7. event, hyprctl command, Lua functions
            g->assets.releaseTextures();  // 8. textures, on the main thread
            try {                         // 9. clean-exit marker (load.sh's crash-loop guard)
                writeCleanExit();
            } catch (...) {}
            diagExit();
            try { // 10. the state
                delete g;
            } catch (...) {}
            g = nullptr;
        }
    }
}

APICALL EXPORT std::string PLUGIN_API_VERSION() {
    return HYPRLAND_API_VERSION;
}

APICALL EXPORT PLUGIN_DESCRIPTION_INFO PLUGIN_INIT(HANDLE handle) {
    using namespace omaspaces;
    // Hyprland does not compare these for us: the running compositor against our headers.
    if (std::string_view{__hyprland_api_get_hash()} != std::string_view{__hyprland_api_get_client_hash()}) {
        HyprlandAPI::addNotification(handle, "[Omaspaces native] built for another Hyprland version: not loaded", CHyprColor{1.F, 0.3F, 0.3F, 1.F}, 8000);
        throw std::runtime_error("[omaspaces] API hash mismatch: rebuild");
    }
    if (std::string why; !globalsAreHyprlands(why))
        throw std::runtime_error("[omaspaces] " + why);
    if (g)
        throw std::runtime_error("[omaspaces] state already exists");
    g         = new SState();
    g->handle = handle;
    try {
        init();
    } catch (const std::exception& e) {
        logErr("PLUGIN_INIT failed: {}", e.what());
        cleanup();
        throw;
    } catch (...) {
        cleanup();
        throw;
    }
    return {kPluginName, "Omaspaces native: live workspace overview, build " OMASPACES_BUILD_ID, "bfcavaco", "0.1.0"};
}

APICALL EXPORT void PLUGIN_EXIT() {
    omaspaces::cleanup();
}
