#include "compat.hpp"
#include "state.hpp"
#include "guard.hpp"
#include "render.hpp"

OMASPACES_NS {
    namespace {
        using CustomEvent = Event::CEventBus::CCustomEvent;

        void postSocket2(const char* event, const char* data) {
            if (auto& s2 = IPC::Socket2::sock())
                s2->postEvent(IPC::Socket2::SEvent{.event = event, .data = data});
        }

        void emitToggled(bool open) {
            if (!g->toggledEvent)
                return;
            if (const auto r = g->toggledEvent->emit({CustomEvent::ValidVariant{open}}); !r)
                logOnce("emit", std::format("emitting {} failed: {}", kEventName, r.error()));
        }

        // ------------------------------------------------------------ Lua
        // The functions never call luaL_error or luaL_check* (a longjmp across C++ frames), and
        // no C++ object with a destructor is alive while they call into Lua.

        // hl.plugin.omaspaces.toggle([open: boolean]) -> handled: boolean
        int luaToggle(lua_State* L) {
            std::optional<bool> want; // trivially destructible
            if (lua_gettop(L) >= 1 && lua_type(L, 1) == LUA_TBOOLEAN)
                want = lua_toboolean(L, 1) != 0;
            const bool handled = toggle(want, "lua");
            lua_pushboolean(L, handled ? 1 : 0);
            return 1;
        }

        // hl.plugin.omaspaces.follow() -> open: boolean. A workspace bind calls it after its
        // switch: while the overview is open the focused monitor's active tile becomes the
        // selection. A switch to the workspace already active changes nothing in Hyprland and
        // has no event (followActive's gap c), so Ctrl+Alt+2 on 2 would leave the selection where
        // the arrows put it. Function hooks are out (F2), so the bind tells us.
        int luaFollow(lua_State* L) {
            bool open = false;
            guarded("lua follow", [&] {
                if (!g || !openish())
                    return;
                open = true;
                if (const auto mon = Desktop::focusState()->monitor(); mon && mon->m_activeWorkspace)
                    followActive(mon->m_activeWorkspace);
            });
            lua_pushboolean(L, open ? 1 : 0);
            return 1;
        }

        struct SLuaMon { // plain data, gathered before any Lua call
            char     name[64]   = {};
            int64_t  active     = -1;
            int      n          = 0;
            uint32_t ws[kMaxTiles] = {};
        };

        // hl.plugin.omaspaces.state() -> { open, state, broken, build, monitors = { { name, active, workspaces } } }
        int luaState(lua_State* L) {
            static constexpr int kMaxMons = 16;
            SLuaMon              mons[kMaxMons];
            int                  nm       = 0;
            bool                 open     = false, broken = false;
            const char*          stateStr = "UNLOADED";
            guarded("lua state", [&] {
                if (!g)
                    return;
                open     = g->state != EState::CLOSED;
                broken   = g->broken;
                stateStr = stateName(g->state);
                for (const auto& m : State::monitorState()->monitors()) {
                    if (!m || nm >= kMaxMons)
                        continue;
                    SLuaMon& lm = mons[nm++];
                    std::snprintf(lm.name, sizeof(lm.name), "%s", m->m_name.c_str());
                    if (m->m_activeWorkspace)
                        if (const auto id = m->m_activeWorkspace->numberedID(); id)
                            lm.active = *id;
                    SBoard b;
                    buildBoard(m, b);
                    for (int i = 0; i < b.n && lm.n < kMaxTiles; ++i)
                        lm.ws[lm.n++] = b.tiles[i].id;
                }
            });
            lua_createtable(L, 0, 5);
            lua_pushboolean(L, open ? 1 : 0);
            lua_setfield(L, -2, "open");
            lua_pushstring(L, stateStr);
            lua_setfield(L, -2, "state");
            lua_pushboolean(L, broken ? 1 : 0);
            lua_setfield(L, -2, "broken");
            lua_pushstring(L, buildId());
            lua_setfield(L, -2, "build");
            lua_createtable(L, nm, 0);
            for (int i = 0; i < nm; ++i) {
                lua_createtable(L, 0, 3);
                lua_pushstring(L, mons[i].name);
                lua_setfield(L, -2, "name");
                lua_pushinteger(L, static_cast<lua_Integer>(mons[i].active));
                lua_setfield(L, -2, "active");
                lua_createtable(L, mons[i].n, 0);
                for (int j = 0; j < mons[i].n; ++j) {
                    lua_pushinteger(L, static_cast<lua_Integer>(mons[i].ws[j]));
                    lua_rawseti(L, -2, j + 1);
                }
                lua_setfield(L, -2, "workspaces");
                lua_rawseti(L, -2, i + 1);
            }
            lua_setfield(L, -2, "monitors");
            return 1;
        }

        // ------------------------------------------------------------ hyprctl

        std::string stateJson() {
            return std::format("{{\"open\":{},\"state\":\"{}\",\"broken\":{},\"serial\":{},\"build\":\"{}\",\"toggles\":{},\"draws\":{},\"nestedPreBlurs\":{}}}",
                               g->state != EState::CLOSED, stateName(g->state), g->broken, g->serial, buildId(), g->toggles, g->draws, g->nestedPreBlurs);
        }

        IPC::Socket1::SResponse onHyprctl(const IPC::Socket1::SRequest& req) {
            std::string out = "error\n";
            guarded("hyprctl", [&] {
                std::string_view arg;
                if (const auto sp = req.command.find(' '); sp != std::string::npos)
                    arg = std::string_view{req.command}.substr(sp + 1);
                while (!arg.empty() && arg.back() == ' ')
                    arg.remove_suffix(1);
                if (!g) {
                    out = "not loaded\n";
                    return;
                }
                if (arg == "toggle" || arg == "open" || arg == "close") {
                    const bool handled = toggle(arg == "toggle" ? std::nullopt : std::optional<bool>{arg == "open"}, "hyprctl");
                    out                = std::format("{{\"handled\":{},\"state\":\"{}\"}}\n", handled, stateName(g->state));
                } else if (arg == "state" || arg.empty())
                    out = stateJson() + "\n";
                else if (arg == "dump")
                    out = render::dump();
                else
                    out = "usage: hyprctl omaspaces toggle|open|close|state|dump\n";
            });
            return IPC::Socket1::SResponse(std::move(out));
        }
    }

    namespace compat {
        bool registerEvent() {
            g->toggledEvent = makeShared<CustomEvent>(kEventName, std::vector<CustomEvent::eType>{CustomEvent::TYPE_BOOL});
            if (!HyprlandAPI::addEvent(g->handle, g->toggledEvent)) {
                g->toggledEvent.reset();
                return false;
            }
            ++g->hooks.eventsAdded;
            return true;
        }

        void reregisterEvent() {
            if (!g->toggledEvent)
                return;
            // Take it off the bus without pluginEventRemoved: the new Lua state never had it, and
            // removeEvent would make the Lua side log "event not found" on every reload. Adding it
            // again emits pluginEventAdded, which registers it in the new Lua state.
            auto& events = Event::bus()->m_events.plugin;
            if (const auto it = events.find(kEventName); it != events.end() && it->second == g->toggledEvent) {
                events.erase(it);
                ++g->hooks.eventsRemoved;
            }
            if (!HyprlandAPI::addEvent(g->handle, g->toggledEvent)) {
                g->toggledEvent.reset(); // emits stop; unregisterAll skips the removal
                logErr("re-adding the bus event {} after a config reload failed", kEventName);
            } else
                ++g->hooks.eventsAdded;
        }

        void registerCommands() {
            g->luaToggle = HyprlandAPI::addLuaFunction(g->handle, kLuaNs, "toggle", luaToggle);
            g->luaState  = HyprlandAPI::addLuaFunction(g->handle, kLuaNs, "state", luaState);
            g->luaFollow = HyprlandAPI::addLuaFunction(g->handle, kLuaNs, "follow", luaFollow);
            g->hooks.luaAdded += (g->luaToggle ? 1 : 0) + (g->luaState ? 1 : 0) + (g->luaFollow ? 1 : 0);
            if (!g->luaToggle)
                throw std::runtime_error("addLuaFunction(omaspaces.toggle) failed");
            if (!g->luaState)
                logErr("addLuaFunction(omaspaces.state) failed");
            if (!g->luaFollow)
                logErr("addLuaFunction(omaspaces.follow) failed");
            g->hyprctl = HyprlandAPI::registerHyprCtlCommand(g->handle, IPC::Socket1::SCommand{.name = "omaspaces", .match = IPC::Socket1::COMMAND_MATCH_PREFIX, .handler = onHyprctl});
            if (!g->hyprctl)
                logErr("registerHyprCtlCommand(omaspaces) failed");
            else
                ++g->hooks.hyprctlAdded;
        }

        void unregisterAll() noexcept {
            try {
                if (g->toggledEvent) {
                    if (HyprlandAPI::removeEvent(g->handle, kEventName))
                        ++g->hooks.eventsRemoved;
                    g->toggledEvent.reset();
                }
            } catch (...) {}
            try {
                if (g->hyprctl) {
                    if (HyprlandAPI::unregisterHyprCtlCommand(g->handle, g->hyprctl))
                        ++g->hooks.hyprctlRemoved;
                    g->hyprctl.reset();
                }
            } catch (...) {}
            try {
                if (g->luaToggle && HyprlandAPI::removeLuaFunction(g->handle, kLuaNs, "toggle"))
                    ++g->hooks.luaRemoved;
                if (g->luaState && HyprlandAPI::removeLuaFunction(g->handle, kLuaNs, "state"))
                    ++g->hooks.luaRemoved;
                if (g->luaFollow && HyprlandAPI::removeLuaFunction(g->handle, kLuaNs, "follow"))
                    ++g->hooks.luaRemoved;
                g->luaToggle = g->luaState = g->luaFollow = false;
            } catch (...) {}
        }

        void announceOpened() {
            g->announced = true;
            postSocket2("openlayer", kQmlLayer);
            postSocket2("omaspaces", "opened");
            emitToggled(true);
        }

        void announceClosed() {
            g->announced = false;
            postSocket2("closelayer", kQmlLayer);
            postSocket2("omaspaces", "closed");
            emitToggled(false);
        }

        bool qmlOverlayMapped() {
            for (const auto& m : State::monitorState()->monitors()) {
                if (!m)
                    continue;
                for (const auto& layer : m->m_layerSurfaceLayers)
                    for (const auto& ref : layer) {
                        const auto ls = ref.lock();
                        if (ls && ls->mapped() && ls->m_namespace == kQmlLayer)
                            return true;
                    }
            }
            return false;
        }

        void onLayerOpened(const PHLLS& ls) {
            if (!g || !ls)
                return;
            const bool grabLost = g->input.grab && g_pSeatManager->m_seatGrab != g->input.grab;
            tlog("layeropened", "ns={} kbd={} layer={} state={} held={} grab_lost={}", ls->m_namespace, static_cast<int>(ls->m_keyboardInteractivity), ls->m_layer,
                 stateName(g->state), g->input.held ? 1 : 0, grabLost ? 1 : 0);
            if (g->state == EState::CLOSED)
                return;
            if (ls->m_namespace == kQmlLayer) {
                cancelNow(false, "qml overlay opened");
                return;
            }
            // IN-01: a launcher, menu or prompt taking the keyboard (its map already ended our
            // grab: CLayerSurface::onMap calls setGrab(nullptr)). Input is no longer ours, so the
            // overview goes; re-taking the grab would steal the keyboard from the layer.
            if (openish() && g->input.held && (ls->m_keyboardInteractivity != 0 || grabLost))
                cancelNow(false, "keyboard layer opened");
        }
    }
}
