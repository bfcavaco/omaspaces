#include "input.hpp"
#include "state.hpp"
#include "guard.hpp"

OMASPACES_NS {
    namespace {
        // Bus input.keyboard.key (EventBus.hpp:135), before hotkeys and binds: stamps the key's own
        // time, the anchor of the timeline a bind toggle starts (§6.2). Never cancels anything.
        void onKeyBus(const IKeyboard::SKeyEvent& e) {
            if (e.state != WL_KEYBOARD_KEY_STATE_PRESSED)
                return;
            const auto now = Time::steadyNow();
            g->lastKey     = SKeyStamp{.at = keyTime(e.timeMs, now), .seen = now};
            ++g->input.keysStamped;
            tlog("key", "code={} time_ms={} at={} age_ms={:.3f}", e.keycode, e.timeMs, ns(g->lastKey->at), msBetween(g->lastKey->at, now));
            // STAGE 2: maybePrewarm(e) (prewarm_on_alt, off by default).
        }
    }

    namespace input {
        void init() {
            g->listeners.emplace_back(Event::bus()->m_events.input.keyboard.key.listen([](const IKeyboard::SKeyEvent& e, Event::SCallbackInfo&) {
                if (g)
                    guarded("keytime", [&] { onKeyBus(e); });
            }));
        }

        void take() {
            // A reversal cancels a pending release.
            g->input.releaseLater.reset();
            if (g->input.held)
                return;
            // STAGE 2 (A.6): push the keyboard handler (g_pSeatManager->m_keyboardEventHandlers),
            // set the empty pointer grab (CSeatGrab with m_pointer = true), unconstrainMouse().
            g->input.held = true;
            tlog("input", "take=1");
        }

        void releaseNow() {
            g->input.releaseLater.reset();
            if (!g->input.held)
                return;
            // STAGE 2 (A.6): stop key repeat, remove the keyboard handler, drop the pointer grab
            // (if it is still the seat's grab).
            g->input.held = false;
            tlog("input", "take=0");
        }

        void releaseLater() {
            g->input.releaseLater = g_pEventLoopManager->doLaterLock([] {
                guarded("release", [] {
                    if (g)
                        releaseNow();
                });
            });
        }

        void exit() noexcept {
            try {
                if (!g)
                    return;
                releaseNow();
                g->input.releaseLater.reset();
            } catch (...) {}
        }
    }
}
