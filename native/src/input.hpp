// Input (§9.1-9.2, A.6). The bus key listener that stamps every key press (the time anchor of
// §6.2) is implemented. Taking and releasing input are compiling stubs in stage 1, already
// called from the state machine: stage 2 adds the seat keyboard handler (COverviewKeys), the
// empty pointer grab, unconstrainMouse, key repeat and the mouse listeners.
#pragma once

#include "common.hpp"

OMASPACES_NS {
    struct SInputState {
        bool                      held = false; // OPENING/OPEN: key handler pushed, pointer grab set
        UP<SEventLoopDoLaterLock> releaseLater; // a pending deferred release (a reversal drops it)
        uint64_t                  keysStamped = 0;
    };

    namespace input {
        // Registers the bus input.keyboard.key listener (stamps key presses; never cancels).
        void init();

        // OPENING: push the key handler, set the empty pointer grab, unconstrainMouse(). Not from
        // inside the handler stack's dispatch (binds run before it, so the Alt+Up bind is fine).
        // A pending deferred release is cancelled.
        void take();

        // Remove the key handler and the pointer grab now (lock listener, unload, deferred release).
        void releaseNow();

        // Release from a tracked doLater: never change the handler stack inside its own dispatch.
        void releaseLater();

        // Unload: releaseNow() and drop the pending release.
        void exit() noexcept;
    }
}
