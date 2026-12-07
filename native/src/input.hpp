// Input (§9.1-9.2, A.6).
//
// Keyboard: a handler on the seat's keyboard handler stack (g_pSeatManager->m_keyboardEventHandlers),
// pushed when input is taken (OPENING) and removed when it is released. Hyprland calls that stack
// after its hotkeys and binds and before the client (F21), so every bind keeps working and the
// handler gets exactly the presses no bind used; it then owns each of them until its release, so
// the client sees neither and its key state stays balanced. The handler object lives as long as
// the plugin, so the releases of keys it owns still reach it after it was removed from the stack
// (the stack keeps a weak reference per owned key); once the plugin is gone they are swallowed.
// Keysyms come from the keyboard the handler is given (its xkb state); evdev codes are the
// fallback. Held arrows and Tab repeat with a CEventLoopTimer at the keyboard's repeat settings
// (swallowed keys get no repeat from anyone).
//
// Pointer: an empty seat grab while input is held (no surface accepts the pointer, so titlebars.so
// cannot act on a click through a tile), unconstrainMouse() at open; the bus input.mouse.* events
// are cancelled while held: motion selects the tile under the pointer after more than 2 px (in x
// or y, as Service.qml), empty space hides the selection, a click (press and release on the same
// tile, never more than space(8) away from the press) commits it, never over layers 2 and 3.
// A release is cancelled exactly when its press was, also after the close.
//
// The bus input.keyboard.key listener only stamps key times (the anchor of §6.2); it never cancels.
#pragma once

#include "common.hpp"
#include "model.hpp"

OMASPACES_NS {
    struct SPress {
        uint32_t                  button = 0;
        Vector2D                  pos;             // global, where the button went down
        std::optional<SSelection> tile;            // the tile under it then
        bool                      overTop = false; // over a layer-2/3 surface (bar, dock, notifications)
        bool                      dragged = false; // went further than space(8) (Manhattan, as QML)
    };

    struct SInputState {
        bool                      held = false; // OPENING/OPEN (and CLOSING until the deferred release)
        UP<SEventLoopDoLaterLock> releaseLater; // a pending deferred release (a reversal drops it)
        uint64_t                  takes = 0, releases = 0;
        uint64_t                  keysStamped = 0, keysTaken = 0, keysActed = 0, repeats = 0, releasesOwned = 0;
        uint64_t                  moves = 0, buttons = 0, axes = 0, hovers = 0, clicks = 0, focusFixes = 0;

        SP<IKeyboardEventHandler> keys; // lives as long as the plugin: owned releases still reach it
        SP<CSeatGrab>             grab; // the empty pointer grab while held

        // key repeat of the last held arrow or Tab
        SP<CEventLoopTimer> repeat;
        uint32_t            repeatCode = 0; // evdev code, 0 = none
        WP<IKeyboard>       repeatKb;

        // pointer
        Vector2D                anchor;           // last position that counted as a move (the 2 px rule); set at take()
        std::array<uint32_t, 8> taken{};          // buttons whose press we cancelled
        int                     nTaken = 0;
        std::optional<SPress>   press;            // the left button press while held
    };

    namespace input {
        // Bus listeners (key stamps, mouse move/button/axis) and the key handler object.
        void init();

        // OPENING: push the key handler, set the empty pointer grab, unconstrainMouse(). Not from
        // inside the handler stack's dispatch (binds run before it, so the Alt+Up bind is fine).
        // A pending deferred release is cancelled.
        void take();

        // Remove the key handler and the pointer grab now (lock listener, unload, deferred release).
        void releaseNow();

        // Release from a tracked doLater: never change the handler stack inside its own dispatch.
        void releaseLater();

        // A commit: drop only the pointer grab now, before the switch, so the keyboard focus can
        // follow the workspace change (a grab refuses focus to every surface it does not hold).
        void dropPointerGrab();

        // Unload: releaseNow(), drop the pending release, remove the repeat timer.
        void exit() noexcept;

        // Is a global position over a mapped layer-2 or layer-3 surface (bar, dock, notifications)?
        bool overTopLayers(const Vector2D& global);

        // One line for dump().
        std::string describe();
    }
}
