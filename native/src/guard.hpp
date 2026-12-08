// guarded(): the noexcept wrapper around every entry point (§10.2), logging, once-per-session
// notifications, the file-write rules (§10.13) and the debug_timing log (§11.1).
#pragma once

#include "common.hpp"

OMASPACES_NS {
    // An exception reached one of our entry points. Logs it, cancels the overview (deferred, as we
    // may be inside a render stage or a dispatch) and notifies once. The third fault marks the
    // plugin broken: toggle() then declines and Alt+Up falls back to QML. Never throws.
    void fault(const char* where, const char* what) noexcept;

    // Runs fn; nothing escapes into Hyprland or through Lua's C frames.
    template <typename F>
    bool guarded(const char* where, F&& fn) noexcept {
        try {
            std::forward<F>(fn)();
            return true;
        } catch (const std::exception& e) { fault(where, e.what()); } catch (...) {
            fault(where, "unknown exception");
        }
        return false;
    }

    // As guarded(), for a function with a (trivially copyable) result.
    template <typename R, typename F>
    R guardedOr(const char* where, R fallback, F&& fn) noexcept {
        try {
            return std::forward<F>(fn)();
        } catch (const std::exception& e) { fault(where, e.what()); } catch (...) {
            fault(where, "unknown exception");
        }
        return fallback;
    }

    // ---------------------------------------------------------------- Hyprland's log

    void logLine(Hyprutils::CLI::eLogLevel level, std::string_view text) noexcept;

    template <typename... A>
    void logErr(std::format_string<A...> fmt, A&&... args) noexcept {
        try {
            logLine(Log::ERR, std::format(fmt, std::forward<A>(args)...));
        } catch (...) {}
    }

    template <typename... A>
    void logInfo(std::format_string<A...> fmt, A&&... args) noexcept {
        try {
            logLine(Log::INFO, std::format(fmt, std::forward<A>(args)...));
        } catch (...) {}
    }

    // Logs text (warning level) the first time key is seen in this load of the plugin.
    void logOnce(const char* key, std::string_view text) noexcept;

    // A Hyprland notification (shown by the compositor itself), once per key per load.
    void notifyOnce(const char* key, const std::string& text) noexcept;

    // ---------------------------------------------------------------- files (§10.13)

    // $XDG_STATE_HOME/omaspaces (default ~/.local/state/omaspaces). When HARNESS_DIR is set the
    // plugin never writes outside it: if the state folder is not inside HARNESS_DIR, it becomes
    // $HARNESS_DIR/logs/omaspaces. Resolved once, in diagInit().
    const std::string& stateDir() noexcept;

    // Appends text to stateDir()/name (creating the folder). False if refused or failed.
    bool appendStateFile(const char* name, std::string_view text) noexcept;

    // Replaces a user file the plugin may rewrite (only workspace-backgrounds.json, on a reorder,
    // §9.6) atomically: a temporary file in the same folder, renamed over the original (a
    // symlink's target, not the link), the original's mode kept. Refused outside HARNESS_DIR when
    // that is set, so a test never writes the user's real file. False (err set) if refused or failed.
    bool replaceUserFile(const std::string& path, std::string_view text, std::string& err) noexcept;

    // ---------------------------------------------------------------- debug_timing log

    // The buffer to append to, or null when debug_timing is 0. Main thread only.
    std::string* timingBuffer() noexcept;
    // Called after each line: flushes a full buffer, arms the flush timer otherwise.
    void timingWritten() noexcept;
    void timingFlush() noexcept;

    // One event per line: "<CLOCK_MONOTONIC ns> <event> key=value ...", into
    // stateDir()/timing.log. Main thread only.
    template <typename... A>
    void tlog(const char* event, std::format_string<A...> fmt, A&&... args) noexcept {
        std::string* b = timingBuffer();
        if (!b)
            return;
        try {
            auto it = std::back_inserter(*b);
            std::format_to(it, "{} {} ", nowNs(), event);
            std::format_to(it, fmt, std::forward<A>(args)...);
            b->push_back('\n');
        } catch (...) {}
        timingWritten();
    }

    void diagInit() noexcept;
    void diagExit() noexcept;
}
