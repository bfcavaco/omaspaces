#include "input.hpp"
#include "state.hpp"
#include "guard.hpp"
#include "actions.hpp"

OMASPACES_NS {
    // ---------------------------------------------------------------- handler stack (debug)

    // Read-only view of the stack's private lists for dump() (tests: "no key handler after the
    // close", "no owned key left"). Same explicit-instantiation access as the pre-blur count in
    // render.cpp ([temp.spec.general]/6).
    struct SHandlersTag {
        friend auto handlersMember(SHandlersTag);
    };
    template <auto MEMBER>
    struct SHandlersAccess {
        friend auto handlersMember(SHandlersTag) {
            return MEMBER;
        }
    };
    template struct SHandlersAccess<&CKeyboardEventHandlerStack::m_handlers>;

    struct SOwnedTag {
        friend auto ownedMember(SOwnedTag);
    };
    template <auto MEMBER>
    struct SOwnedAccess {
        friend auto ownedMember(SOwnedTag) {
            return MEMBER;
        }
    };
    template struct SOwnedAccess<&CKeyboardEventHandlerStack::m_ownedKeys>;

    namespace {
        using actions::EMove;

        enum class EKey : uint8_t {
            NONE,
            CLOSE,
            COMMIT,
            MOVE,
            SHIFT, // reorder: the selected tile one place (dx) or one row (dy), M3a
            REMOVE, // Delete: the selected workspace, M3b
            SHIFT_MON, // Shift+Alt+Left/Right: the selected tile to the neighbouring monitor
        };

        struct SKeyAction {
            EKey   what    = EKey::NONE;
            EMove  move    = EMove::RIGHT;
            bool   repeats = false; // arrows and Tab repeat while held
            int8_t dx = 0, dy = 0;  // SHIFT
        };

        const char* moveName(EMove m) {
            switch (m) {
                case EMove::LEFT: return "left";
                case EMove::RIGHT: return "right";
                case EMove::UP: return "up";
                case EMove::DOWN: return "down";
                case EMove::HOME: return "home";
                case EMove::END: return "end";
                case EMove::MON_LEFT: return "monitor_left";
                case EMove::MON_RIGHT: return "monitor_right";
            }
            return "?";
        }

        const char* actionName(const SKeyAction& a) {
            switch (a.what) {
                case EKey::NONE: return "none";
                case EKey::CLOSE: return "close";
                case EKey::COMMIT: return "commit";
                case EKey::MOVE: return moveName(a.move);
                case EKey::SHIFT: return a.dy < 0 ? "shift_up" : a.dy > 0 ? "shift_down" : a.dx < 0 ? "shift_left" : "shift_right";
                case EKey::REMOVE: return "remove";
                case EKey::SHIFT_MON: return a.dx < 0 ? "shift_monitor_left" : "shift_monitor_right";
            }
            return "?";
        }

        // §9.1, in the order of Service.qml's Keys.onPressed: Escape; Alt+Up; Alt+Left/Right;
        // Shift+arrows (reorder, M3a); arrows; Delete (remove, M3b; without modifiers); Home; End; Tab;
        // Backtab; Return, Enter, Space. Every other key is swallowed without action.
        SKeyAction actionFor(xkb_keysym_t sym, Input::ModifierMask mods) {
            const bool alt   = static_cast<bool>(mods & Input::HL_MODIFIER_ALT);
            const bool shift = static_cast<bool>(mods & Input::HL_MODIFIER_SHIFT);
            switch (sym) {
                case XKB_KEY_Escape: return {.what = EKey::CLOSE};
                case XKB_KEY_Up:
                case XKB_KEY_KP_Up:
                    if (alt)
                        return {.what = EKey::CLOSE}; // QML; normally the Alt+Up bind runs first
                    if (shift)
                        return {.what = EKey::SHIFT, .repeats = true, .dy = -1};
                    return {.what = EKey::MOVE, .move = EMove::UP, .repeats = true};
                case XKB_KEY_Down:
                case XKB_KEY_KP_Down:
                    if (shift)
                        return {.what = EKey::SHIFT, .repeats = true, .dy = 1};
                    return {.what = EKey::MOVE, .move = EMove::DOWN, .repeats = true};
                case XKB_KEY_Left:
                case XKB_KEY_KP_Left:
                case XKB_KEY_Right:
                case XKB_KEY_KP_Right: {
                    const bool right = sym == XKB_KEY_Right || sym == XKB_KEY_KP_Right;
                    if (alt && shift) // the selected tile to the neighbouring monitor (never repeats)
                        return {.what = EKey::SHIFT_MON, .dx = static_cast<int8_t>(right ? 1 : -1)};
                    if (alt)
                        return {.what = EKey::MOVE, .move = right ? EMove::MON_RIGHT : EMove::MON_LEFT, .repeats = true};
                    if (shift)
                        return {.what = EKey::SHIFT, .repeats = true, .dx = static_cast<int8_t>(right ? 1 : -1)};
                    return {.what = EKey::MOVE, .move = right ? EMove::RIGHT : EMove::LEFT, .repeats = true};
                }
                case XKB_KEY_Home:
                case XKB_KEY_KP_Home: return {.what = EKey::MOVE, .move = EMove::HOME};
                case XKB_KEY_End:
                case XKB_KEY_KP_End: return {.what = EKey::MOVE, .move = EMove::END};
                case XKB_KEY_Delete:
                case XKB_KEY_KP_Delete:
                    if (mods & (Input::HL_MODIFIER_SHIFT | Input::HL_MODIFIER_CTRL | Input::HL_MODIFIER_ALT | Input::HL_MODIFIER_META))
                        return {};
                    return {.what = EKey::REMOVE}; // never repeats: one press, one workspace
                case XKB_KEY_Tab: return {.what = EKey::MOVE, .move = EMove::RIGHT, .repeats = true};
                case XKB_KEY_ISO_Left_Tab: return {.what = EKey::MOVE, .move = EMove::LEFT, .repeats = true};
                case XKB_KEY_Return:
                case XKB_KEY_KP_Enter:
                case XKB_KEY_space: return {.what = EKey::COMMIT};
                default: return {};
            }
        }

        // Without an xkb state (or no single keysym for the key): evdev codes, "us" positions.
        xkb_keysym_t evdevSym(uint32_t code, bool shift) {
            switch (code) {
                case KEY_ESC: return XKB_KEY_Escape;
                case KEY_UP: return XKB_KEY_Up;
                case KEY_DOWN: return XKB_KEY_Down;
                case KEY_LEFT: return XKB_KEY_Left;
                case KEY_RIGHT: return XKB_KEY_Right;
                case KEY_HOME: return XKB_KEY_Home;
                case KEY_END: return XKB_KEY_End;
                case KEY_DELETE: return XKB_KEY_Delete;
                case KEY_TAB: return shift ? XKB_KEY_ISO_Left_Tab : XKB_KEY_Tab;
                case KEY_ENTER: return XKB_KEY_Return;
                case KEY_KPENTER: return XKB_KEY_KP_Enter;
                case KEY_SPACE: return XKB_KEY_space;
                default: return XKB_KEY_NoSymbol;
            }
        }

        struct SSym {
            xkb_keysym_t sym    = XKB_KEY_NoSymbol;
            bool         viaXkb = false;
        };

        // The keysym through the keyboard's own xkb state (its layout, options and modifiers).
        SSym symOf(uint32_t code, const SP<IKeyboard>& kb, Input::ModifierMask mods) {
            if (kb && kb->m_xkbState)
                if (const xkb_keysym_t s = xkb_state_key_get_one_sym(kb->m_xkbState, code + 8); s != XKB_KEY_NoSymbol)
                    return {s, true};
            return {evdevSym(code, static_cast<bool>(mods & Input::HL_MODIFIER_SHIFT)), false};
        }

        // ---------------------------------------------------------------- key repeat

        int repeatDelayMs(const SP<IKeyboard>& kb) {
            return kb && kb->m_repeatDelay > 0 ? kb->m_repeatDelay : 600;
        }

        int repeatIntervalMs(const SP<IKeyboard>& kb) {
            return kb && kb->m_repeatRate > 0 ? std::max(1, 1000 / kb->m_repeatRate) : 40;
        }

        void stopRepeat() {
            auto& in      = g->input;
            in.repeatCode = 0;
            in.repeatKb.reset();
            if (in.repeat)
                in.repeat->updateTimeout(std::nullopt);
        }

        void onRepeat(const SP<CEventLoopTimer>& self) {
            auto&      in = g->input;
            const auto kb = in.repeatKb.lock();
            if (!in.repeatCode || !kb || !in.held || !openish() || locked() || reorder::dragging()) {
                stopRepeat();
                return;
            }
            // As a client would: the key again, with the modifiers held now.
            const auto       mods = g_pInputManager->getModsFromAllKBs();
            const SKeyAction a    = actionFor(symOf(in.repeatCode, kb, mods).sym, mods);
            if ((a.what != EKey::MOVE && a.what != EKey::SHIFT) || !a.repeats) {
                stopRepeat();
                return;
            }
            ++in.repeats;
            tlog("repeat", "code={} action={}", in.repeatCode, actionName(a));
            if (a.what == EKey::SHIFT)
                reorder::shift(a.dx, a.dy); // ignored while the previous move settles, as QML shift()
            else
                actions::move(a.move, Time::steadyNow());
            self->updateTimeout(std::chrono::milliseconds(repeatIntervalMs(kb)));
        }

        void startRepeat(uint32_t code, const SP<IKeyboard>& kb) {
            auto& in = g->input;
            if (!in.repeat) {
                in.repeat = makeShared<CEventLoopTimer>(
                    std::nullopt,
                    [](SP<CEventLoopTimer> self, void*) {
                        if (g)
                            guarded("repeat", [&] { onRepeat(self); });
                    },
                    nullptr);
                hooks::addTimer(in.repeat);
            }
            in.repeatCode = code;
            in.repeatKb   = kb;
            in.repeat->updateTimeout(std::chrono::milliseconds(repeatDelayMs(kb)));
        }

        // ---------------------------------------------------------------- keys

        // Called by the stack for every press no bind used while we are on it, and for the
        // release of every key we own (also after the removal, while this object lives).
        void onKey(const IKeyboard::SKeyEvent& e, const SP<IKeyboard>& kb) {
            auto& in = g->input;
            if (e.state != WL_KEYBOARD_KEY_STATE_PRESSED) {
                ++in.releasesOwned;
                if (in.repeatCode == e.keycode)
                    stopRepeat();
                tlog("keyrel", "code={} held={} state={}", e.keycode, in.held ? 1 : 0, stateName(g->state));
                return; // swallowed: the client never saw its press
            }
            ++in.keysTaken;
            if (locked() || !openish()) { // owned but inert until the deferred removal
                tlog("keyact", "code={} action=inert state={} locked={}", e.keycode, stateName(g->state), locked() ? 1 : 0);
                return;
            }
            const auto       mods = g_pInputManager->getModsFromAllKBs();
            const SSym       s    = symOf(e.keycode, kb, mods);
            const SKeyAction a    = actionFor(s.sym, mods);
            char             name[64] = "NoSymbol";
            if (s.sym != XKB_KEY_NoSymbol)
                xkb_keysym_get_name(s.sym, name, sizeof(name));
            tlog("keyact", "code={} sym={} via={} mods={} action={} kb={}", e.keycode, name, s.viaXkb ? "xkb" : "evdev", static_cast<uint32_t>(mods), actionName(a),
                 kb ? kb->m_hlName : std::string{"-"});
            stopRepeat(); // a new press ends the previous key's repeat, as in clients
            if (reorder::dragging()) {
                // §9.6: while a tile is dragged, Escape cancels the drag (the overview stays open),
                // Alt+Up closes without a commit (normally its bind already did), the rest is swallowed.
                if (s.sym == XKB_KEY_Escape) {
                    ++in.keysActed;
                    reorder::cancel("escape");
                } else if (a.what == EKey::CLOSE) {
                    ++in.keysActed;
                    closeOverview(name);
                }
                return;
            }
            switch (a.what) {
                case EKey::NONE: return;
                case EKey::CLOSE:
                    ++in.keysActed;
                    closeOverview(name);
                    return;
                case EKey::COMMIT:
                    ++in.keysActed;
                    actions::commitSelection();
                    return;
                case EKey::MOVE:
                    ++in.keysActed;
                    actions::move(a.move, keyAnchor(Time::steadyNow()));
                    if (a.repeats && openish())
                        startRepeat(e.keycode, kb);
                    return;
                case EKey::REMOVE:
                    ++in.keysActed;
                    actions::removeSelection(keyAnchor(Time::steadyNow()));
                    return;
                case EKey::SHIFT_MON:
                    ++in.keysActed;
                    reorder::shiftMonitor(a.dx);
                    return;
                case EKey::SHIFT:
                    ++in.keysActed;
                    reorder::shift(a.dx, a.dy);
                    if (a.repeats && openish()) // held, it moves the tile again after each settle (QML gets Qt's auto-repeat)
                        startRepeat(e.keycode, kb);
                    return;
            }
        }

        class COverviewKeys final : public IKeyboardEventHandler {
          public:
            void onKeyboardKey(const IKeyboard::SKeyEvent& e, SP<IKeyboard> kb) override {
                if (g)
                    guarded("keys", [&] { onKey(e, kb); });
            }
        };

        // Bus input.keyboard.key (EventBus.hpp:135), before hotkeys and binds: stamps the key's own
        // time, the anchor of the timeline a bind toggle starts (§6.2). Never cancels anything.
        void onKeyBus(const IKeyboard::SKeyEvent& e) {
            if (e.state != WL_KEYBOARD_KEY_STATE_PRESSED)
                return;
            const auto now = Time::steadyNow();
            g->lastKey     = SKeyStamp{.at = keyTime(e.timeMs, now), .seen = now};
            ++g->input.keysStamped;
            tlog("key", "code={} time_ms={} at={} age_ms={:.3f}", e.keycode, e.timeMs, ns(g->lastKey->at), msBetween(g->lastKey->at, now));
            live::reassertSoon("key"); // before the binds run (O23); a no-op unless OPENING/OPEN
        }

        // ---------------------------------------------------------------- pointer

        Vector2D pointerPos() {
            return g_pInputManager->getMouseCoordsInternal();
        }

        bool takenErase(uint32_t b) {
            auto& in = g->input;
            for (int i = 0; i < in.nTaken; ++i)
                if (in.taken[i] == b) {
                    in.taken[i] = in.taken[--in.nTaken];
                    return true;
                }
            return false;
        }

        void takenAdd(uint32_t b) {
            auto& in = g->input;
            for (int i = 0; i < in.nTaken; ++i)
                if (in.taken[i] == b)
                    return;
            if (in.nTaken < static_cast<int>(in.taken.size()))
                in.taken[in.nTaken++] = b;
        }

        double clickSlop() {
            return space(8, g->assets.theme().k);
        }

        // Motion is cancelled while held: the pointer moves, clients get nothing. Hover as
        // Service.qml's pointerWatch: only in OPEN (not while the tiles move in), only real motion
        // (more than 2 px in x or y from the last position that counted), the tile under the
        // pointer becomes the selection, empty space hides it. QML only learns the position from
        // its first event, so that event never hovers; here the first position that counts is the
        // pointer's at the toggle (take()), so a single jump (an absolute pointer) hovers too, and
        // a synthetic event at the unchanged position does not.
        void onMove(Event::SCallbackInfo& info) {
            auto& in = g->input;
            if (!in.held || locked())
                return;
            info.cancelled = true;
            ++in.moves;
            const Vector2D p = pointerPos();
            if (in.press && !in.press->dragged && !in.press->refused && std::abs(p.x - in.press->pos.x) + std::abs(p.y - in.press->pos.y) > clickSlop()) {
                // Past the click threshold the tile is picked up (M3a). A tile reorder refuses
                // (a guest, a merged id) does not lift and the press stays a click (§9.6).
                switch (reorder::pressDragged(*in.press)) {
                    case reorder::EPickup::DRAGGED: in.press->dragged = true; break;
                    case reorder::EPickup::REFUSED: in.press->refused = true; break;
                    case reorder::EPickup::LATER: break; // the previous move's commit first: again at the next motion
                }
            }
            if (reorder::pointerMoved(p)) // a move under way: no hover (QML pointerWatch)
                return;
            if (g->state != EState::OPEN)
                return;
            const auto tile = tileAt(p);
            reorder::hoverCursor(tile.has_value());
            if (std::abs(p.x - in.anchor.x) <= 2 && std::abs(p.y - in.anchor.y) <= 2)
                return;
            in.anchor = p;
            ++in.hovers;
            const auto t = Time::steadyNow();
            if (tile)
                select(*tile, t);
            else if (g->sel.shown) {
                SSelection hidden = g->sel;
                hidden.shown      = false;
                select(hidden, t);
            }
        }

        void leaveAfterRelease();

        void onButton(const IPointer::SButtonEvent& e, Event::SCallbackInfo& info) {
            auto&      in      = g->input;
            const bool pressed = e.state == WL_POINTER_BUTTON_STATE_PRESSED;
            if (!pressed) {
                // A release goes where its press went, also after the close.
                if (!takenErase(e.button)) {
                    if (in.leaveHeld && in.held)
                        leaveAfterRelease(); // a press of before the open: the leave follows (leaveClients())
                    return;
                }
                info.cancelled = true;
                ++in.buttons;
                std::optional<SPress> press;
                if (in.press && in.press->button == e.button)
                    press = std::exchange(in.press, std::nullopt);
                if (!press || e.button != BTN_LEFT || !in.held || locked() || !openish()) {
                    tlog("button", "button={} state=released held={} action=none", e.button, in.held ? 1 : 0);
                    return;
                }
                const Vector2D p       = pointerPos();
                if (press->dragged && reorder::release(p)) { // the drop (M3a): never a click
                    tlog("button", "button={} state=released at={:.0f},{:.0f} dragged=1 action=drop", e.button, p.x, p.y);
                    return;
                }
                const auto     tile    = tileAt(p);
                const bool     overTop = press->overTop || input::overTopLayers(p);
                const bool     same    = tile && press->tile && tile->monitor == press->tile->monitor && tile->workspace == press->tile->workspace;
                const bool     click   = same && !press->dragged && !overTop;
                tlog("button", "button={} state=released at={:.0f},{:.0f} tile={} same={} dragged={} over_top={} action={}", e.button, p.x, p.y,
                     tile ? static_cast<int64_t>(tile->workspace) : -1, same ? 1 : 0, press->dragged ? 1 : 0, overTop ? 1 : 0, click ? "commit" : "none");
                if (click) {
                    ++in.clicks;
                    // As Service.qml's activate(): the clicked tile becomes the selection, then
                    // commits (no highlight left on another tile while it grows).
                    select(*press->tile, Time::steadyNow());
                    commit(*press->tile);
                }
                return;
            }
            if (locked())
                return;
            if (!in.held) {
                // CLOSING after a commit, keys already released (IN-02): the picture is not the
                // desktop yet, so a click (a double-click's second) reaches nobody, as under QML's
                // overlay. Not once someone else took the seat (a launcher mapped meanwhile).
                if (!in.closingGuard || !in.grab || g_pSeatManager->m_seatGrab != in.grab)
                    return;
                info.cancelled = true;
                ++in.buttons;
                takenAdd(e.button);
                tlog("button", "button={} state=pressed action=none closing=1 state={}", e.button, stateName(g->state));
                return;
            }
            info.cancelled = true;
            ++in.buttons;
            takenAdd(e.button);
            if (e.button == BTN_LEFT) {
                const Vector2D p = pointerPos();
                in.press         = SPress{.button = e.button, .pos = p, .tile = tileAt(p), .overTop = input::overTopLayers(p)};
                tlog("button", "button={} state=pressed at={:.0f},{:.0f} tile={} over_top={}", e.button, p.x, p.y,
                     in.press->tile ? static_cast<int64_t>(in.press->tile->workspace) : -1, in.press->overTop ? 1 : 0);
            } else
                tlog("button", "button={} state=pressed action=none", e.button);
        }

        void onAxis(Event::SCallbackInfo& info) {
            if (!g->input.held || locked())
                return;
            info.cancelled = true;
            ++g->input.axes;
        }

        // A focus left on a window of a hidden workspace (a switch while the grab refused the new
        // focus): the focused monitor's active workspace's last window gets it.
        void fixFocus() {
            const auto w = Desktop::focusState()->window();
            if (!w || !w->m_workspace || w->m_workspace->visible())
                return;
            const auto mon    = Desktop::focusState()->monitor();
            const auto ws     = mon ? mon->m_activeWorkspace : nullptr;
            const auto target = ws ? ws->getLastFocusedWindow() : nullptr;
            const auto num = [](const PHLWORKSPACE& x) -> int64_t {
                const auto id = x ? x->numberedID() : std::nullopt;
                return id ? static_cast<int64_t>(*id) : -1;
            };
            tlog("focusfix", "from_ws={} to_ws={} target={}", num(w->m_workspace), num(ws), target ? 1 : 0);
            ++g->input.focusFixes;
            if (target)
                Desktop::focusState()->fullWindowFocus(target, Desktop::FOCUS_REASON_OTHER);
            else
                Desktop::focusState()->rawWindowFocus(nullptr, Desktop::FOCUS_REASON_OTHER);
        }

        // ---------------------------------------------------------------- seat

        bool grabIsOurs() {
            const auto& in = g->input;
            return in.grab && g_pSeatManager->m_seatGrab == in.grab;
        }

        // An empty pointer grab of ours: no surface accepts the pointer (F22). setGrab() ends a
        // client's grab first (a grabbing popup is dismissed, its refocus runs as stock).
        void setOurGrab() {
            auto& in           = g->input;
            in.grab            = makeShared<CSeatGrab>();
            in.grab->m_pointer = true;
            g_pSeatManager->setGrab(in.grab);
            in.lastGrab = in.grab;
            ++g->hooks.grabsSet;
        }

        // Our grab out of the seat. With refocus the stock setGrab(nullptr), whose refocus()
        // moves the keyboard to the window under the pointer under follow_mouse 1 (only for the
        // lock screen now); without it the grab is just taken out (it has no end callback) and
        // the caller gives the focus back.
        void endOurGrab(bool refocus) {
            auto& in = g->input;
            if (grabIsOurs()) {
                if (refocus)
                    g_pSeatManager->setGrab(nullptr);
                else
                    g_pSeatManager->m_seatGrab.reset();
                ++g->hooks.grabsEnded;
            }
            in.grab.reset();
        }

        void leavePointer() {
            if (!g_pSeatManager->m_state.pointerFocus.lock())
                return;
            g_pSeatManager->setPointerFocus(nullptr, Vector2D{});
            ++g->input.ptrLeaves;
        }

        // O21, O22 at open: the focused client's keyboard and the pointer's client get a leave.
        // Seat level only: Hyprland's focused window does not change. A button that went down
        // before the open (Hyprland holds it) keeps the pointer's client until its release
        // (input.hpp): the leave then follows that release.
        void leaveClients() {
            auto& in = g->input;
            if (g_pSeatManager->m_state.keyboardFocus.lock()) {
                g_pSeatManager->setKeyboardFocus(nullptr);
                ++in.kbLeaves;
            }
            if (g_pInputManager->hasHeldButtons() && g_pSeatManager->m_state.pointerFocus.lock()) {
                if (!in.leaveHeld)
                    ++in.leavesHeld;
                in.leaveHeld = true;
                return;
            }
            leavePointer();
        }

        // A release of a button pressed before the open went through (to its client): the held
        // leave, once Hyprland has seen it, unless another such button is still down.
        void leaveAfterRelease() {
            auto& in = g->input;
            if (in.leaveLater)
                return;
            in.leaveLater = hooks::doLater([] {
                guarded("leave", [] {
                    if (!g)
                        return;
                    auto& in = g->input;
                    in.leaveLater.reset(); // it ran: nothing pending
                    if (!in.held || !in.leaveHeld || locked() || g_pInputManager->hasHeldButtons())
                        return;
                    in.leaveHeld = false;
                    leavePointer();
                    tlog("input", "pointer_leave=after_release ptr_leaves={}", in.ptrLeaves);
                });
            });
        }

        // The keyboard back on Hyprland's focused surface (we sent a leave at open, and a grab
        // may have held a focus change back). fix: fixFocus() first, which focuses through
        // Hyprland (only without a grab of ours). Never while locked.
        void restoreKeyboard(bool fix, const char* why) {
            if (locked())
                return;
            if (fix)
                fixFocus();
            const auto             w    = Desktop::focusState()->window();
            SP<CWLSurfaceResource> want = Desktop::focusState()->surface();
            if (w) {
                if (!w->mapped() || !w->m_workspace || !w->m_workspace->visible())
                    return;
                if (!want)
                    want = w->resource();
            }
            if (!want || g_pSeatManager->m_state.keyboardFocus.lock() == want)
                return;
            g_pSeatManager->setKeyboardFocus(want);
            ++g->input.kbRestores;
            tlog("input", "keyboard=restored why={} window={}", why, w ? 1 : 0);
        }

        // The pointer back on the surface under it, never moving the keyboard (pointer only).
        void refocusPointer() {
            if (locked())
                return;
            g_pInputManager->refocusPointer();
            ++g->input.ptrRefocuses;
        }

        // Remove the key handler (its owned keys stay owned: their releases still reach it).
        bool releaseKeys() {
            auto& in = g->input;
            in.releaseLater.reset();
            stopRepeat();
            in.press.reset(); // its release is still cancelled (taken), but commits nothing
            in.leaveHeld = false; // no leave to send any more: the pointer goes back below
            in.leaveLater.reset();
            if (!in.held)
                return false;
            in.held = false; // first: the focus changes below must not be cancelled by our own listeners
            if (in.keys) {
                g_pSeatManager->m_keyboardEventHandlers.remove(in.keys);
                ++g->hooks.handlerRemoves;
            }
            ++in.releases;
            return true;
        }
    }

    namespace input {
        void init() {
            auto& ev = Event::bus()->m_events.input;
            auto& L  = g->listeners;
            L.emplace_back(hooks::listener(ev.keyboard.key.listen([](const IKeyboard::SKeyEvent& e, Event::SCallbackInfo&) {
                if (g)
                    guarded("keytime", [&] { onKeyBus(e); });
            })));
            L.emplace_back(hooks::listener(ev.mouse.move.listen([](const Vector2D&, Event::SCallbackInfo& info) {
                if (g)
                    guarded("move", [&] { onMove(info); });
            })));
            L.emplace_back(hooks::listener(ev.mouse.button.listen([](const IPointer::SButtonEvent& e, Event::SCallbackInfo& info) {
                if (g)
                    guarded("button", [&] { onButton(e, info); });
            })));
            L.emplace_back(hooks::listener(ev.mouse.axis.listen([](const IPointer::SAxisEvent&, Event::SCallbackInfo& info) {
                if (g)
                    guarded("axis", [&] { onAxis(info); });
            })));
            g->input.keys = makeShared<COverviewKeys>();
        }

        void take() {
            auto& in = g->input;
            in.releaseLater.reset(); // a reversal cancels a pending release...
            ++in.releaseGen;         // ...also one already in the running idle batch (removeDoLater cannot reach it)
            in.anchor        = pointerPos(); // the 2 px hover rule counts from here
            const bool again = in.held;
            if (!in.held) {
                if (!in.keys)
                    in.keys = makeShared<COverviewKeys>();
                g_pSeatManager->m_keyboardEventHandlers.push(in.keys);
                ++g->hooks.handlerPushes;
                in.held = true;
                ++in.takes;
            }
            in.closingGuard = false; // a reversal: the grab is the open one again
            // Also on a reversal: a commit took the grab out before its switch (and a client's
            // popup grab may have replaced ours).
            if (!grabIsOurs())
                setOurGrab();
            g_pInputManager->unconstrainMouse(); // first: a locked pointer would keep its focus
            leaveClients();
            tlog("input", "take=1 again={} grab={} kbd_leaves={} ptr_leaves={}", again ? 1 : 0, grabIsOurs() ? 1 : 0, in.kbLeaves, in.ptrLeaves);
        }

        void dropPointerGrab() {
            endOurGrab(/*refocus=*/false);
        }

        void guardClosing() {
            auto& in = g->input;
            if (locked())
                return;
            if (!grabIsOurs())
                setOurGrab();
            in.closingGuard = true;
            tlog("input", "guard=1 grab={}", grabIsOurs() ? 1 : 0);
        }

        void releaseNow() {
            auto&      in    = g->input;
            const bool keys  = releaseKeys();
            const bool guard = std::exchange(in.closingGuard, false);
            const bool grab  = grabIsOurs();
            if (!keys && !guard && !in.grab)
                return;
            const bool shuttingDown = g_pCompositor && g_pCompositor->m_isShuttingDown;
            if (shuttingDown)
                endOurGrab(false); // no focus work in a half torn-down desktop
            else if (locked())
                endOurGrab(true); // the lock screen owns the focus: the stock refocus
            else {
                endOurGrab(false);
                restoreKeyboard(/*fix=*/true, "release");
                refocusPointer();
            }
            tlog("input", "take=0 keys={} guard={} grab={}", keys ? 1 : 0, guard ? 1 : 0, grab ? 1 : 0);
        }

        void releaseLater() {
            const uint64_t gen    = ++g->input.releaseGen;
            g->input.releaseLater = hooks::doLater([gen] {
                guarded("release", [gen] {
                    if (!g)
                        return;
                    g->input.releaseLater.reset(); // it ran: nothing pending
                    if (g->input.releaseGen != gen || openish()) {
                        tlog("input", "release=stale gen={} now={} state={}", gen, g->input.releaseGen, stateName(g->state));
                        return;
                    }
                    if (g->state == EState::CLOSING && g->input.closingGuard) {
                        // After a commit: the keys now, the guard grab at CLOSED.
                        if (releaseKeys()) {
                            restoreKeyboard(/*fix=*/false, "keys");
                            tlog("input", "take=0 keys=1 guard_kept=1");
                        }
                    } else
                        releaseNow();
                });
            });
        }

        void closedFocus() {
            auto& in = g->input;
            if (in.held) { // never expected at CLOSED: release everything
                releaseNow();
                return;
            }
            const bool guard = std::exchange(in.closingGuard, false);
            if (in.grab) {
                const bool shuttingDown = g_pCompositor && g_pCompositor->m_isShuttingDown;
                endOurGrab(!shuttingDown && locked());
            }
            if (g_pCompositor && g_pCompositor->m_isShuttingDown)
                return;
            restoreKeyboard(/*fix=*/true, guard ? "guard" : "closed");
            refocusPointer();
            if (guard)
                tlog("input", "guard=0");
        }

        void exit() noexcept {
            try {
                if (!g)
                    return;
                releaseNow();
                auto& in = g->input;
                in.releaseLater.reset();
                in.leaveLater.reset();
                hooks::removeTimer(in.repeat);
                // in.keys dies with the state: the stack then swallows the releases of keys we
                // still own (its weak reference is gone), so clients stay balanced.
            } catch (...) {}
        }

        bool overTopLayers(const Vector2D& global) {
            for (const auto& m : State::monitorState()->monitors()) {
                if (!m)
                    continue;
                for (size_t layer = 2; layer <= 3; ++layer)
                    for (const auto& ref : m->m_layerSurfaceLayers[layer]) {
                        const auto ls = ref.lock();
                        if (!ls || !ls->mapped() || !ls->m_geometry.containsPoint(global)) // global layout box first
                            continue;
                        // then the surface's input region (and its subsurfaces'), as Hyprland's
                        // own pointer focus does: the notifications layer covers a whole side of
                        // the output but takes input only on its cards
                        const auto surf = ls->resource();
                        if (!surf)
                            continue;
                        if (surf->at(global - ls->m_geometry.pos(), /*allowsInput=*/true).first)
                            return true;
                    }
            }
            return false;
        }

        std::string describe() {
            const auto& in       = g->input;
            const auto& stack    = g_pSeatManager->m_keyboardEventHandlers;
            const auto& handlers = stack.*handlersMember(SHandlersTag{});
            const auto& owned    = stack.*ownedMember(SOwnedTag{});
            int         ours = 0, ownedOurs = 0;
            for (const auto& h : handlers)
                if (h && in.keys && h.get() == in.keys.get())
                    ++ours;
            for (const auto& k : owned)
                if (k.handler && in.keys && k.handler.get() == in.keys.get())
                    ++ownedOurs;
            std::string out = std::format("input held={} takes={} releases={} stack_handlers={} ours_in_stack={} owned_keys={} owned_by_us={} seat_grab={} our_grab={} "
                                          "closing_guard={} release_pending={} keys_stamped={} keys_taken={} keys_acted={} repeats={} owned_releases={} moves={} buttons={} "
                                          "axes={} hovers={} clicks={} taken_buttons={} focus_fixes={} kbd_leaves={} ptr_leaves={} kbd_restores={} ptr_refocuses={} "
                                          "kbd_focus={} ptr_focus={} leave_held={} leaves_held={}\n",
                                          in.held ? 1 : 0, in.takes, in.releases, handlers.size(), ours, owned.size(), ownedOurs, g_pSeatManager->m_seatGrab ? 1 : 0,
                                          grabIsOurs() ? 1 : 0, in.closingGuard ? 1 : 0, in.releaseLater ? 1 : 0, in.keysStamped, in.keysTaken, in.keysActed, in.repeats,
                                          in.releasesOwned, in.moves, in.buttons, in.axes, in.hovers, in.clicks, in.nTaken, in.focusFixes, in.kbLeaves, in.ptrLeaves,
                                          in.kbRestores, in.ptrRefocuses, g_pSeatManager->m_state.keyboardFocus.lock() ? 1 : 0,
                                          g_pSeatManager->m_state.pointerFocus.lock() ? 1 : 0, in.leaveHeld ? 1 : 0, in.leavesHeld);
            for (const auto& m : State::monitorState()->monitors()) {
                if (!m)
                    continue;
                for (size_t layer = 2; layer <= 3; ++layer)
                    for (const auto& ref : m->m_layerSurfaceLayers[layer])
                        if (const auto ls = ref.lock(); ls && ls->mapped())
                            std::format_to(std::back_inserter(out), "  layer mon={} layer={} ns={} geometry={:.0f},{:.0f},{:.0f},{:.0f}\n", m->m_name, layer, ls->m_namespace,
                                           ls->m_geometry.x, ls->m_geometry.y, ls->m_geometry.w, ls->m_geometry.h);
            }
            return out;
        }
    }
}
