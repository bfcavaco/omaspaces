#include "guard.hpp"
#include "state.hpp"

#include <cstring>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

OMASPACES_NS {
    namespace {
        constexpr size_t  kTimingFlushBytes = 48 * 1024;
        constexpr int64_t kTimingMaxBytes   = 128LL * 1024 * 1024; // the log stops there (about 30 min open)

        // Is path inside dir (both made absolute and normalised, symlinks of existing parts resolved)?
        bool inside(const std::filesystem::path& path, const std::filesystem::path& dir) {
            std::error_code ec;
            const auto      p = std::filesystem::weakly_canonical(path, ec);
            if (ec)
                return false;
            const auto d = std::filesystem::weakly_canonical(dir, ec);
            if (ec)
                return false;
            auto pi = p.begin();
            for (auto di = d.begin(); di != d.end(); ++di, ++pi) {
                if (di->empty()) // trailing separator
                    continue;
                if (pi == p.end() || *pi != *di)
                    return false;
            }
            return true;
        }

        std::string resolveStateDir(bool& ok) {
            ok                 = false;
            const char* xdg    = getenv("XDG_STATE_HOME");
            const char* home   = getenv("HOME");
            const char* hdir   = getenv("HARNESS_DIR");
            std::string base   = xdg && *xdg ? std::string{xdg} : (home && *home ? std::string{home} + "/.local/state" : std::string{});
            std::string dir    = base.empty() ? std::string{} : base + "/omaspaces";
            const bool  isHarn = hdir && *hdir && hdir[0] == '/';
            if (isHarn && (dir.empty() || !inside(dir, hdir)))
                dir = std::string{hdir} + "/logs/omaspaces";
            if (dir.empty() || dir[0] != '/')
                return {};
            ok = true;
            return dir;
        }

        bool ensureDir(const std::string& dir) {
            std::error_code ec;
            std::filesystem::create_directories(dir, ec);
            return !ec;
        }

        bool writeAll(int fd, std::string_view s) {
            while (!s.empty()) {
                const ssize_t n = ::write(fd, s.data(), s.size());
                if (n < 0) {
                    if (errno == EINTR)
                        continue;
                    return false;
                }
                s.remove_prefix(static_cast<size_t>(n));
            }
            return true;
        }
    }

    void logLine(Hyprutils::CLI::eLogLevel level, std::string_view text) noexcept {
        try {
            LOG(level, "[omaspaces] {}", text);
        } catch (...) {}
    }

    void logOnce(const char* key, std::string_view text) noexcept {
        try {
            if (g && !g->diag.once.insert(std::string{"log:"} + key).second)
                return;
            logLine(Log::WARN, text);
        } catch (...) {}
    }

    void notifyOnce(const char* key, const std::string& text) noexcept {
        try {
            if (!g || !g->diag.once.insert(std::string{"notify:"} + key).second)
                return;
            logLine(Log::ERR, text);
            HyprlandAPI::addNotification(g->handle, "[Omaspaces native] " + text, CHyprColor{1.F, 0.45F, 0.3F, 1.F}, 8000);
        } catch (...) {}
    }

    void fault(const char* where, const char* what) noexcept {
        try {
            logLine(Log::ERR, std::format("exception in {}: {}", where ? where : "?", what ? what : "?"));
            if (!g || g->diag.inFault)
                return;
            g->diag.inFault = true;
            ++g->diag.faults;
            tlog("fault", "where={} faults={}", where ? where : "?", g->diag.faults);
            try {
                if (g->diag.faults >= 3)
                    markBroken("repeated exceptions");
                else
                    cancelNow(false, "exception");
            } catch (...) {}
            try { // LT-02 backstop: input still taken at CLOSED is given back (deferred: we may be inside the handler stack's dispatch)
                if (g->state == EState::CLOSED && (g->input.held || g->input.closingGuard) && !g->input.releaseLater) {
                    tlog("fault", "release=backstop held={} guard={}", g->input.held ? 1 : 0, g->input.closingGuard ? 1 : 0);
                    input::releaseLater();
                }
            } catch (...) {}
            notifyOnce("fault", std::format("an error in {} closed the overview; see the Hyprland log", where ? where : "?"));
            g->diag.inFault = false;
        } catch (...) {
            if (g)
                g->diag.inFault = false;
        }
    }

    const std::string& stateDir() noexcept {
        static const std::string empty;
        return g ? g->diag.stateDir : empty;
    }

    bool appendStateFile(const char* name, std::string_view text) noexcept {
        try {
            if (!g || !g->diag.stateDirOk || !ensureDir(g->diag.stateDir))
                return false;
            const std::string path = g->diag.stateDir + "/" + name;
            if (const char* hdir = getenv("HARNESS_DIR"); hdir && *hdir && !inside(path, hdir)) {
                logOnce("write-refused", std::format("refusing to write {} outside HARNESS_DIR", path));
                return false;
            }
            const int fd = ::open(path.c_str(), O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, 0644);
            if (fd < 0)
                return false;
            const bool ok = writeAll(fd, text);
            ::close(fd);
            return ok;
        } catch (...) { return false; }
    }

    bool replaceUserFile(const std::string& path, std::string_view text, std::string& err) noexcept {
        try {
            // The file itself, not a symlink to it: a rename over a link would replace the link.
            std::error_code ec;
            std::filesystem::path real = std::filesystem::path(path);
            if (std::filesystem::is_symlink(real, ec))
                real = std::filesystem::canonical(real, ec);
            if (ec || real.empty() || !real.is_absolute()) {
                err = "cannot resolve " + path;
                return false;
            }
            if (const char* hdir = getenv("HARNESS_DIR"); hdir && *hdir && !inside(real, hdir)) {
                err = "refusing to write " + real.string() + " outside HARNESS_DIR";
                logOnce("write-refused-user", err);
                return false;
            }
            struct stat st{};
            const bool  had  = ::stat(real.c_str(), &st) == 0;
            const auto  tmp  = real.string() + std::format(".omaspaces-{}.tmp", ::getpid());
            const int   fd   = ::open(tmp.c_str(), O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, had ? (st.st_mode & 07777) : 0644);
            if (fd < 0) {
                err = std::format("cannot create {}: {}", tmp, strerror(errno));
                return false;
            }
            bool ok = writeAll(fd, text);
            if (ok && had)
                (void)::fchmod(fd, st.st_mode & 07777); // the umask must not narrow it
            // No fsync: it cost 8.8 ms on the compositor's thread in the harness (a missed frame
            // at every commit). A rename over an existing file makes ext4 (auto_da_alloc) and btrfs
            // write the new data out before the rename is committed, so after a crash the file is
            // the old text or the new one, never empty.
            ok = ::close(fd) == 0 && ok;
            if (!ok || ::rename(tmp.c_str(), real.c_str()) != 0) {
                err = std::format("cannot write {}: {}", real.string(), strerror(errno));
                ::unlink(tmp.c_str());
                return false;
            }
            return true;
        } catch (const std::exception& e) {
            err = e.what();
            return false;
        } catch (...) {
            err = "unknown error";
            return false;
        }
    }

    std::string* timingBuffer() noexcept {
        if (!g || g->diag.timingFailed || g->opt.debugTiming.get() == 0)
            return nullptr;
        return &g->diag.timing;
    }

    void timingFlush() noexcept {
        try {
            if (!g || g->diag.timing.empty())
                return;
            auto& d = g->diag;
            if (d.timingFd < 0 && !d.timingFailed) {
                const std::string path = d.stateDir + "/timing.log";
                const char*       hdir = getenv("HARNESS_DIR");
                if (!d.stateDirOk || !ensureDir(d.stateDir) || (hdir && *hdir && !inside(path, hdir))) {
                    d.timingFailed = true;
                    logOnce("timing-refused", std::format("debug_timing: cannot write {}", path));
                } else {
                    d.timingFd = ::open(path.c_str(), O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, 0644);
                    if (d.timingFd < 0) {
                        d.timingFailed = true;
                        logOnce("timing-open", std::format("debug_timing: cannot open {}", path));
                    } else {
                        struct stat st{};
                        d.timingBytes = ::fstat(d.timingFd, &st) == 0 ? st.st_size : 0;
                        logInfo("debug_timing log: {}", path);
                    }
                }
            }
            if (d.timingFd >= 0 && d.timingBytes + static_cast<int64_t>(d.timing.size()) > kTimingMaxBytes) {
                d.timingFailed = true;
                logOnce("timing-full", std::format("debug_timing: {} reached {} MB; the timing log stops", d.stateDir + "/timing.log",
                                                   kTimingMaxBytes >> 20));
            } else if (d.timingFd >= 0) {
                if (!writeAll(d.timingFd, d.timing)) {
                    d.timingFailed = true;
                    logOnce("timing-write", "debug_timing: write failed; the timing log stops");
                } else
                    d.timingBytes += static_cast<int64_t>(d.timing.size());
            }
            d.timing.clear();
        } catch (...) {}
    }

    void timingWritten() noexcept {
        try {
            if (!g)
                return;
            if (g->diag.timing.size() >= kTimingFlushBytes) {
                timingFlush();
                return;
            }
            if (g->diag.flushTimer && !g->diag.flushTimer->armed())
                g->diag.flushTimer->updateTimeout(std::chrono::milliseconds(250));
        } catch (...) {}
    }

    void diagInit() noexcept {
        try {
            g->diag.stateDir = resolveStateDir(g->diag.stateDirOk);
            g->diag.timing.reserve(kTimingFlushBytes + 4096);
            g->diag.flushTimer = makeShared<CEventLoopTimer>(std::nullopt, [](SP<CEventLoopTimer>, void*) { timingFlush(); }, nullptr);
            hooks::addTimer(g->diag.flushTimer);
        } catch (...) {}
    }

    void diagExit() noexcept {
        try {
            if (!g)
                return;
            hooks::removeTimer(g->diag.flushTimer);
            timingFlush();
            if (g->diag.timingFd >= 0) {
                ::close(g->diag.timingFd);
                g->diag.timingFd = -1;
            }
        } catch (...) {}
    }
}
