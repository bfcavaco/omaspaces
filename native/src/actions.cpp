#include "actions.hpp"
#include "state.hpp"
#include "guard.hpp"

OMASPACES_NS {
    namespace actions {
        bool switchTo(MONITORID mon, WsNum ws) {
            // STAGE 2 (§9.3): focusMonitor + warp the pointer to the monitor's centre if mon is not
            // focused; changeWorkspace(ws) or changeWorkspace(std::to_string(ws)) for one that does
            // not exist yet; then warp the old and new workspace's m_renderOffset and m_alpha.
            tlog("switch", "mon={} ws={} stub=1", mon, ws);
            return false;
        }

        void warpRunningSlides() {
            for (const auto& ref : State::workspaceState()->workspaces()) {
                const auto ws = ref.lock();
                if (!ws)
                    continue;
                if (ws->m_renderOffset && ws->m_renderOffset->isBeingAnimated())
                    ws->m_renderOffset->warp();
                if (ws->m_alpha && ws->m_alpha->isBeingAnimated())
                    ws->m_alpha->warp();
            }
        }

        int wsAnimMs() {
            // STAGE 2: read the workspaces animation leaf (speed and curve); 300 ms is Omarchy's.
            return 300;
        }
    }
}
