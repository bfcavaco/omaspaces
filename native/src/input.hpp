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
// tile, never more than space(8) away from the press) commits it, never over layers 2 and 3
// (their input regions: a layer's empty, click-through parts do not count).
// A release is cancelled exactly when its press was, also after the close.
//
// Focus at open (§9.2, O21, O22): the client under the pointer gets wl_pointer.leave and the
// focused client gets wl_keyboard.leave (seat level only: Hyprland's focused window, the bar's
// title and hyprctl activewindow do not change). A lone-Alt client then never sees the Alt of the
// opening chord released, so its menu does not toggle, and no hover stays lit in a tile.
// A button pressed before the open and still down holds the pointer's leave back until its
// release, as Hyprland holds a focus change back while buttons are held: the leave would release
// the button for that client, and the real release, after a close, would then reach a client
// with no button down (Hyprland's "sendButton release on a non-pressed button"). Its release is
// not ours (it goes to that client); the leave follows it.
// At the release our grab is taken out of the seat without setGrab(nullptr): its refocus() would
// hand the keyboard to the window under the pointer under follow_mouse 1. The keyboard goes back
// to Hyprland's focused surface (fixFocus() first, for a switch the grab held back), and the
// pointer to the surface under it with refocusPointer(), which never moves the keyboard. While
// the session is locked the stock setGrab(nullptr) runs instead: the lock screen owns the focus.
//
// A commit keeps an empty grab after its switch (the closing guard) until CLOSED: the second
// click of a double-click on a tile, or any click while the tile grows, reaches nobody (IN-02).
// The keys are released early in CLOSING, so typing goes to the target at once.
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
        bool                      refused = false; // went that far on a tile reorder refuses (a guest, a merged id): still a click (§9.6)
    };

    struct SInputState {
        bool                      held = false; // OPENING/OPEN (and CLOSING until the deferred release)
        bool                      closingGuard = false; // a commit's empty grab after its switch, until CLOSED
        UP<SEventLoopDoLaterLock> releaseLater; // a pending deferred release (a reversal drops it)
        uint64_t                  releaseGen = 0; // bumped by take() and releaseLater(): only the latest release runs
        uint64_t                  takes = 0, releases = 0;
        uint64_t                  keysStamped = 0, keysTaken = 0, keysActed = 0, repeats = 0, releasesOwned = 0;
        uint64_t                  moves = 0, buttons = 0, axes = 0, hovers = 0, clicks = 0, focusFixes = 0;
        uint64_t                  kbLeaves = 0, ptrLeaves = 0, kbRestores = 0, ptrRefocuses = 0;
        bool                      leaveHeld = false; // the pointer's leave waits for buttons pressed before the open
        UP<SEventLoopDoLaterLock> removeLater;       // Delete's removal, queued by its press
        UP<SEventLoopDoLaterLock> leaveLater;        // that leave, queued by their release
        uint64_t                  leavesHeld = 0;    // opens that held the leave back

        SP<IKeyboardEventHandler> keys; // lives as long as the plugin: owned releases still reach it
        SP<CSeatGrab>             grab; // the empty pointer grab while held (and the closing guard)
        WP<CSeatGrab>             lastGrab; // the last grab we installed (unload record: nobody may hold it then)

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

        // OPENING: push the key handler, the keyboard and pointer leaves, unconstrainMouse(), the
        // empty pointer grab. Not from inside the handler stack's dispatch (binds run before it,
        // so the Alt+Up bind is fine). A pending deferred release is cancelled, also one already
        // in the running idle batch (the generation check).
        void take();

        // Remove the key handler and the pointer grab now and give the focus back (lock listener,
        // cancel, unload, deferred release).
        void releaseNow();

        // Release from a tracked doLater: never change the handler stack inside its own dispatch.
        // In CLOSING after a commit only the keys go; the closing guard stays until CLOSED.
        void releaseLater();

        // A commit, before its switch: take our grab out of the seat without a refocus, so the
        // switch can focus the target's window (a grab refuses focus to every surface it does
        // not hold) and nothing focuses the window under the pointer first.
        void dropPointerGrab();

        // A commit, after its switch: an empty grab again (the keyboard focus has moved; an
        // empty grab does not move it), kept until CLOSED.
        void guardClosing();

        // The CLOSED cleanup: the end of the closing guard, the keyboard re-synced with
        // Hyprland's focus, the pointer back on the surface under it.
        void closedFocus();

        // Unload: releaseNow(), drop the pending release and leave, remove the repeat timer.
        void exit() noexcept;

        // Is a global position over the input region of a mapped layer-2 or layer-3 surface (bar,
        // dock, notification cards)? The click-through parts of a layer do not count.
        bool overTopLayers(const Vector2D& global);

        // One line for dump().
        std::string describe();
    }
}
