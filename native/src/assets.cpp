#include "assets.hpp"
#include "state.hpp"
#include "guard.hpp"

#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

OMASPACES_NS {
    namespace {
        // ------------------------------------------------------------ small file helpers (worker thread)

        bool readFile(const std::string& path, std::string& out, size_t maxBytes = 1 << 20) {
            out.clear();
            const int fd = ::open(path.c_str(), O_RDONLY | O_CLOEXEC);
            if (fd < 0)
                return false;
            char buf[8192];
            while (out.size() < maxBytes) {
                const ssize_t n = ::read(fd, buf, sizeof(buf));
                if (n < 0 && errno == EINTR)
                    continue;
                if (n <= 0)
                    break;
                out.append(buf, static_cast<size_t>(n));
            }
            ::close(fd);
            return true;
        }

        int64_t mtimeOf(const std::string& path) { // follows symlinks; -1 if missing
            struct stat st{};
            if (::stat(path.c_str(), &st) != 0)
                return -1;
            return static_cast<int64_t>(st.st_mtim.tv_sec) * 1000000000LL + st.st_mtim.tv_nsec;
        }

        std::string_view trim(std::string_view s) {
            while (!s.empty() && (s.front() == ' ' || s.front() == '\t' || s.front() == '\r'))
                s.remove_prefix(1);
            while (!s.empty() && (s.back() == ' ' || s.back() == '\t' || s.back() == '\r'))
                s.remove_suffix(1);
            return s;
        }

        // The subset of TOML the theme and shell files use: [section], key = "string" | number | bool.
        void parseTomlLite(std::string_view text, std::unordered_map<std::string, std::string>& kv) {
            std::string section;
            while (!text.empty()) {
                const auto       nl   = text.find('\n');
                std::string_view line = trim(text.substr(0, nl));
                text                  = nl == std::string_view::npos ? std::string_view{} : text.substr(nl + 1);
                if (line.empty() || line.front() == '#')
                    continue;
                if (line.front() == '[') {
                    const auto close = line.find(']');
                    section          = close == std::string_view::npos ? std::string{} : std::string{trim(line.substr(1, close - 1))};
                    continue;
                }
                const auto eq = line.find('=');
                if (eq == std::string_view::npos)
                    continue;
                const std::string_view key = trim(line.substr(0, eq));
                std::string_view       val = trim(line.substr(eq + 1));
                if (!val.empty() && val.front() == '"') {
                    const auto close = val.find('"', 1);
                    val              = close == std::string_view::npos ? val.substr(1) : val.substr(1, close - 1);
                } else if (const auto hash = val.find('#'); hash != std::string_view::npos)
                    val = trim(val.substr(0, hash));
                kv[section.empty() ? std::string{key} : section + "." + std::string{key}] = std::string{val};
            }
        }

        std::optional<CHyprColor> parseHex(std::string_view s) {
            if (!s.empty() && s.front() == '#')
                s.remove_prefix(1);
            if (s.size() != 6 && s.size() != 8)
                return std::nullopt;
            uint32_t v = 0;
            for (char c : s) {
                int d = 0;
                if (c >= '0' && c <= '9')
                    d = c - '0';
                else if (c >= 'a' && c <= 'f')
                    d = c - 'a' + 10;
                else if (c >= 'A' && c <= 'F')
                    d = c - 'A' + 10;
                else
                    return std::nullopt;
                v = v * 16 + static_cast<uint32_t>(d);
            }
            const uint32_t rgb = s.size() == 8 ? v >> 8 : v;
            const float    a   = s.size() == 8 ? static_cast<float>(v & 0xff) / 255.F : 1.F;
            return CHyprColor{static_cast<float>((rgb >> 16) & 0xff) / 255.F, static_cast<float>((rgb >> 8) & 0xff) / 255.F, static_cast<float>(rgb & 0xff) / 255.F, a};
        }

        std::optional<double> parseNumber(const std::unordered_map<std::string, std::string>& kv, const std::string& key) {
            const auto it = kv.find(key);
            if (it == kv.end())
                return std::nullopt;
            try {
                size_t       used = 0;
                const double v    = std::stod(it->second, &used);
                if (used == 0 || !std::isfinite(v))
                    return std::nullopt;
                return v;
            } catch (...) { return std::nullopt; }
        }

        // workspace-backgrounds.json: { "workspaces": { "<id>": { "path": "...", ... } } } (bfcavaco.background).
        struct SJsonScan {
            std::string_view                        s;
            size_t                                  i     = 0;
            int                                     depth = 0;
            std::unordered_map<WsNum, std::string>* out   = nullptr;
            std::vector<std::string>                keys  = {};

            void                                    skipWs() {
                while (i < s.size() && (s[i] == ' ' || s[i] == '\t' || s[i] == '\n' || s[i] == '\r'))
                    ++i;
            }
            bool lit(std::string_view w) {
                if (s.substr(i, w.size()) != w)
                    return false;
                i += w.size();
                return true;
            }
            bool string(std::string& o) {
                if (i >= s.size() || s[i] != '"')
                    return false;
                ++i;
                while (i < s.size()) {
                    const char c = s[i++];
                    if (c == '"')
                        return true;
                    if (c != '\\') {
                        o += c;
                        continue;
                    }
                    if (i >= s.size())
                        return false;
                    switch (const char e = s[i++]) {
                        case '"': o += '"'; break;
                        case '\\': o += '\\'; break;
                        case '/': o += '/'; break;
                        case 'b': o += '\b'; break;
                        case 'f': o += '\f'; break;
                        case 'n': o += '\n'; break;
                        case 'r': o += '\r'; break;
                        case 't': o += '\t'; break;
                        case 'u': {
                            if (i + 4 > s.size())
                                return false;
                            unsigned cp = 0;
                            for (int k = 0; k < 4; ++k) {
                                const char h = s[i++];
                                cp *= 16;
                                if (h >= '0' && h <= '9')
                                    cp += static_cast<unsigned>(h - '0');
                                else if (h >= 'a' && h <= 'f')
                                    cp += static_cast<unsigned>(h - 'a' + 10);
                                else if (h >= 'A' && h <= 'F')
                                    cp += static_cast<unsigned>(h - 'A' + 10);
                                else
                                    return false;
                            }
                            if (cp < 0x80)
                                o += static_cast<char>(cp);
                            else if (cp < 0x800) {
                                o += static_cast<char>(0xC0 | (cp >> 6));
                                o += static_cast<char>(0x80 | (cp & 0x3F));
                            } else {
                                o += static_cast<char>(0xE0 | (cp >> 12));
                                o += static_cast<char>(0x80 | ((cp >> 6) & 0x3F));
                                o += static_cast<char>(0x80 | (cp & 0x3F));
                            }
                            break;
                        }
                        default: (void)e; return false;
                    }
                }
                return false;
            }
            bool number() {
                const size_t st = i;
                while (i < s.size() && (std::isdigit(static_cast<unsigned char>(s[i])) || s[i] == '-' || s[i] == '+' || s[i] == '.' || s[i] == 'e' || s[i] == 'E'))
                    ++i;
                return i > st;
            }
            void record(const std::string& id, const std::string& path) {
                if (!out || id.empty() || id.size() > 9 || path.empty() || path.front() != '/')
                    return;
                uint64_t v = 0;
                for (char c : id) {
                    if (c < '0' || c > '9')
                        return;
                    v = v * 10 + static_cast<uint64_t>(c - '0');
                }
                if (v > 0)
                    (*out)[static_cast<WsNum>(v)] = path;
            }
            bool value() {
                if (++depth > 32)
                    return false;
                skipWs();
                bool r = false;
                if (i >= s.size())
                    r = false;
                else if (s[i] == '{')
                    r = object();
                else if (s[i] == '[')
                    r = array();
                else if (s[i] == '"') {
                    std::string v;
                    r = string(v);
                    if (r && keys.size() == 3 && keys[0] == "workspaces" && keys[2] == "path")
                        record(keys[1], v);
                } else if (lit("true") || lit("false") || lit("null"))
                    r = true;
                else
                    r = number();
                --depth;
                return r;
            }
            bool object() {
                ++i;
                skipWs();
                if (i < s.size() && s[i] == '}') {
                    ++i;
                    return true;
                }
                while (true) {
                    skipWs();
                    std::string k;
                    if (!string(k))
                        return false;
                    skipWs();
                    if (i >= s.size() || s[i] != ':')
                        return false;
                    ++i;
                    keys.push_back(std::move(k));
                    const bool ok = value();
                    keys.pop_back();
                    if (!ok)
                        return false;
                    skipWs();
                    if (i < s.size() && s[i] == ',') {
                        ++i;
                        continue;
                    }
                    if (i < s.size() && s[i] == '}') {
                        ++i;
                        return true;
                    }
                    return false;
                }
            }
            bool array() {
                ++i;
                skipWs();
                if (i < s.size() && s[i] == ']') {
                    ++i;
                    return true;
                }
                while (true) {
                    keys.emplace_back("[]");
                    const bool ok = value();
                    keys.pop_back();
                    if (!ok)
                        return false;
                    skipWs();
                    if (i < s.size() && s[i] == ',') {
                        ++i;
                        continue;
                    }
                    if (i < s.size() && s[i] == ']') {
                        ++i;
                        return true;
                    }
                    return false;
                }
            }
        };

        // ------------------------------------------------------------ pixels (worker thread)

        // PreserveAspectCrop, centred, into a tw x th ARGB32 surface.
        cairo_surface_t* cropScaled(cairo_surface_t* src, double sw, double sh, int tw, int th) {
            cairo_surface_t* dst = cairo_image_surface_create(CAIRO_FORMAT_ARGB32, tw, th);
            if (cairo_surface_status(dst) != CAIRO_STATUS_SUCCESS) {
                cairo_surface_destroy(dst);
                return nullptr;
            }
            cairo_t*     cr = cairo_create(dst);
            const double s  = std::max(tw / sw, th / sh);
            cairo_translate(cr, (tw - sw * s) / 2, (th - sh * s) / 2);
            cairo_scale(cr, s, s);
            cairo_set_source_surface(cr, src, 0, 0);
            cairo_pattern_set_filter(cairo_get_source(cr), CAIRO_FILTER_GOOD);
            cairo_paint(cr);
            cairo_destroy(cr);
            cairo_surface_flush(dst);
            return dst;
        }

        // The monitor's pixel size after its transform (a rotated output is portrait, RR-03), divided by div.
        std::pair<int, int> pixelSizeOf(const PHLMONITOR& m, int div) {
            return {std::max(1, static_cast<int>(std::lround(m->m_transformedSize.x / div))), std::max(1, static_cast<int>(std::lround(m->m_transformedSize.y / div)))};
        }

        void boxBlur(std::vector<float>& a, std::vector<float>& tmp, int w, int h, int r) {
            const float inv = 1.F / static_cast<float>(2 * r + 1);
            for (int y = 0; y < h; ++y) { // horizontal, a -> tmp
                float acc = 0;
                for (int x = -r; x <= r; ++x)
                    acc += a[y * w + std::clamp(x, 0, w - 1)];
                for (int x = 0; x < w; ++x) {
                    tmp[y * w + x] = acc * inv;
                    acc += a[y * w + std::clamp(x + r + 1, 0, w - 1)] - a[y * w + std::clamp(x - r, 0, w - 1)];
                }
            }
            for (int x = 0; x < w; ++x) { // vertical, tmp -> a
                float acc = 0;
                for (int y = -r; y <= r; ++y)
                    acc += tmp[std::clamp(y, 0, h - 1) * w + x];
                for (int y = 0; y < h; ++y) {
                    a[y * w + x] = acc * inv;
                    acc += tmp[std::clamp(y + r + 1, 0, h - 1) * w + x] - tmp[std::clamp(y - r, 0, h - 1) * w + x];
                }
            }
        }

        // The tile shadow: a black rounded rectangle blurred by ~48 px (three box passes), with a
        // 48 px pad. Drawn stretched over the tile grown by the pad (render.cpp).
        cairo_surface_t* makeShadow() {
            constexpr int TW = 426, TH = 240, P = 48, RAD = 11, BLUR = 16;
            constexpr int W = TW + 2 * P, H = TH + 2 * P;
            cairo_surface_t* s = cairo_image_surface_create(CAIRO_FORMAT_ARGB32, W, H);
            if (cairo_surface_status(s) != CAIRO_STATUS_SUCCESS) {
                cairo_surface_destroy(s);
                return nullptr;
            }
            cairo_t* cr = cairo_create(s);
            cairo_new_sub_path(cr);
            cairo_arc(cr, P + TW - RAD, P + RAD, RAD, -M_PI / 2, 0);
            cairo_arc(cr, P + TW - RAD, P + TH - RAD, RAD, 0, M_PI / 2);
            cairo_arc(cr, P + RAD, P + TH - RAD, RAD, M_PI / 2, M_PI);
            cairo_arc(cr, P + RAD, P + RAD, RAD, M_PI, 3 * M_PI / 2);
            cairo_close_path(cr);
            cairo_set_source_rgba(cr, 0, 0, 0, 1);
            cairo_fill(cr);
            cairo_destroy(cr);
            cairo_surface_flush(s);

            unsigned char*     data   = cairo_image_surface_get_data(s);
            const int          stride = cairo_image_surface_get_stride(s);
            std::vector<float> a(static_cast<size_t>(W) * H), tmp(a.size());
            for (int y = 0; y < H; ++y)
                for (int x = 0; x < W; ++x)
                    a[y * W + x] = data[y * stride + x * 4 + 3] / 255.F; // ARGB32 little endian: B G R A
            for (int pass = 0; pass < 3; ++pass)
                boxBlur(a, tmp, W, H, BLUR);
            for (int y = 0; y < H; ++y)
                for (int x = 0; x < W; ++x) {
                    unsigned char* p = data + y * stride + x * 4;
                    p[0] = p[1] = p[2] = 0; // premultiplied black
                    p[3]                = static_cast<unsigned char>(std::clamp(std::lround(a[y * W + x] * 255.F), 0L, 255L));
                }
            cairo_surface_mark_dirty(s);
            return s;
        }

        std::string envOr(const char* name, const std::string& fallback) {
            const char* v = getenv(name);
            return v && *v ? std::string{v} : fallback;
        }
    }

    // ---------------------------------------------------------------- main thread

    CAssets::~CAssets() {
        stop();
    }

    void CAssets::start() {
        m_pickupTimer = makeShared<CEventLoopTimer>(std::nullopt, [this](SP<CEventLoopTimer>, void*) { guarded("assets pickup", [this] { pickup(); }); }, nullptr);
        m_watchTimer  = makeShared<CEventLoopTimer>(std::chrono::seconds(3), [this](SP<CEventLoopTimer> self, void*) {
            guarded("assets watch", [&] {
                checkSources();
                self->updateTimeout(std::chrono::seconds(3));
            });
        }, nullptr);
        hooks::addTimer(m_pickupTimer);
        hooks::addTimer(m_watchTimer);
        // Nothing may escape a thread (std::terminate would take Hyprland down): an exception
        // outside the decoding (which catches its own) restarts the loop.
        m_thread = std::jthread([this](std::stop_token st) {
            while (!st.stop_requested()) {
                try {
                    worker(st);
                    return;
                } catch (...) {
                    try {
                        std::lock_guard lk(m_mutex);
                        m_busy = false;
                    } catch (...) { return; }
                }
            }
        });
        m_fullThread = std::jthread([this](std::stop_token st) {
            while (!st.stop_requested()) {
                try {
                    fullWorker(st);
                    return;
                } catch (...) {
                    try {
                        std::lock_guard lk(m_mutex);
                        m_fullBusy = false;
                    } catch (...) { return; }
                }
            }
        });
        checkSources(); // records the signature and sends the first request
    }

    void CAssets::stop() noexcept {
        try { // both stop requests first, so the two waits overlap
            if (m_thread.joinable())
                m_thread.request_stop();
            if (m_fullThread.joinable())
                m_fullThread.request_stop();
            m_cv.notify_all();
            m_fullCv.notify_all();
            if (m_thread.joinable())
                m_thread.join();
            if (m_fullThread.joinable())
                m_fullThread.join();
        } catch (...) {}
        hooks::removeTimer(m_pickupTimer);
        hooks::removeTimer(m_watchTimer);
        try {
            std::lock_guard lk(m_mutex);
            if (m_result)
                freeResult(*m_result);
            m_result.reset();
            m_job.reset();
            m_deferred = nullptr;
            for (auto& d : m_fullDone)
                if (d.surface)
                    cairo_surface_destroy(d.surface);
            m_fullDone.clear();
            m_fullJobs.clear();
            m_fullWanted.clear();
        } catch (...) {}
    }

    void CAssets::releaseTextures() noexcept {
        try {
            m_textures.clear();
            m_full.clear();
            m_shadow.reset();
        } catch (...) {}
    }

    void CAssets::request(const char* why) {
        // One job at a time: a request while one is in flight (queued, decoding, or decoded but not
        // applied) waits for that one, so the next job knows which textures are already uploaded.
        {
            std::lock_guard lk(m_mutex);
            if (m_busy || m_job || m_result) {
                m_deferred = why;
                if (m_pickupTimer)
                    m_pickupTimer->updateTimeout(std::chrono::milliseconds(50));
                return;
            }
        }
        SJob job;
        const std::string home = envOr("HOME", "/");
        job.configHome         = envOr("XDG_CONFIG_HOME", home + "/.config");
        job.stateHome          = envOr("XDG_STATE_HOME", home + "/.local/state");
        for (const auto& m : State::monitorState()->monitors()) {
            if (!m)
                continue;
            const auto sz = pixelSizeOf(m, 4);
            if (std::ranges::find(job.sizes, sz) == job.sizes.end())
                job.sizes.push_back(sz);
        }
        for (const auto& t : m_textures)
            if (t.path >= 0 && t.path < static_cast<int>(m_paths.size()))
                job.have.push_back({m_paths[t.path], t.mtime, t.w, t.h});
        job.needShadow = !m_shadow;
        {
            std::lock_guard lk(m_mutex);
            job.seq = ++m_seq;
            m_job   = std::move(job);
        }
        m_cv.notify_all();
        tlog("assets", "request={} why={}", m_seq, why);
        if (m_pickupTimer)
            m_pickupTimer->updateTimeout(std::chrono::milliseconds(50));
    }

    void CAssets::pickup() {
        std::optional<SResult> r;
        bool                   busy = false, fullBusy = false;
        {
            std::lock_guard lk(m_mutex);
            r.swap(m_result);
            busy     = m_busy || m_job.has_value();
            fullBusy = m_fullBusy || !m_fullJobs.empty() || !m_fullDone.empty();
        }
        if (r)
            apply(*r);
        pickupFull();
        if (busy || fullBusy) {
            // A full-size decode is for the next frames (a cover): picked up within one 60 Hz frame.
            if (m_pickupTimer)
                m_pickupTimer->updateTimeout(std::chrono::milliseconds(fullBusy ? 16 : 50));
        } else if (m_deferred) {
            const char* why = m_deferred;
            m_deferred      = nullptr;
            request(why);
        }
    }

    void CAssets::pickupFull() {
        std::vector<SFullDone> done;
        {
            std::lock_guard lk(m_mutex);
            done.swap(m_fullDone);
        }
        for (auto& d : done) {
            const auto want = m_fullWanted.find(d.mon);
            const bool current = want != m_fullWanted.end() && want->second == d.key;
            if (!d.error.empty())
                logOnce(d.error.c_str(), d.error);
            if (current && d.surface) { // createTexture needs the GL context: main thread only
                if (auto tex = g_pHyprRenderer->createTexture(d.surface)) {
                    m_full[d.mon] = SFullTex{d.key, d.id, std::move(tex)}; // the old one of this monitor goes
                    ++m_fullUploads;
                }
            }
            if (d.surface) {
                cairo_surface_destroy(d.surface);
                d.surface = nullptr;
            }
            if (current) // uploaded, or failed: not asked for again until the file or the size changes
                tlog("assets", "full mon={} uploaded={} size={}x{} error={}", d.mon, m_full.contains(d.mon) && m_full[d.mon].key == d.key ? 1 : 0, d.key.w, d.key.h,
                     d.error.empty() ? 0 : 1);
            if (current && m_full.contains(d.mon) && m_full[d.mon].key == d.key)
                m_fullWanted.erase(want);
        }
        if (!done.empty() && g && g->state != EState::CLOSED)
            damageAll();
    }

    void CAssets::wantFull(const PHLMONITOR& mon, WsNum id) {
        if (!mon)
            return;
        int pi = m_defaultPath;
        if (const auto it = m_wsPath.find(id); it != m_wsPath.end())
            pi = it->second;
        if (pi < 0 || pi >= static_cast<int>(m_paths.size()))
            return;
        const auto [w, h] = pixelSizeOf(mon, 1);
        SFullKey   key{m_paths[pi], m_mtimes[pi], w, h};
        if (const auto it = m_full.find(mon->m_id); it != m_full.end() && it->second.key == key) {
            it->second.id = id;
            return; // there
        }
        if (const auto it = m_fullWanted.find(mon->m_id); it != m_fullWanted.end() && it->second == key)
            return; // on its way (or failed: asked again when the file or the size changes)
        m_fullWanted[mon->m_id] = key;
        {
            std::lock_guard lk(m_mutex);
            m_fullJobs[mon->m_id] = {std::move(key), id}; // replaces an older request of this monitor
        }
        m_fullCv.notify_all();
        tlog("assets", "full mon={} ws={} want={}x{}", mon->m_id, id, w, h);
        if (m_pickupTimer)
            m_pickupTimer->updateTimeout(std::chrono::milliseconds(16));
    }

    void CAssets::dropMonitor(MONITORID id) {
        m_full.erase(id);
        m_fullWanted.erase(id);
        std::lock_guard lk(m_mutex);
        m_fullJobs.erase(id);
    }

    void CAssets::remapWorkspaces(const std::vector<std::pair<WsNum, WsNum>>& mapping) {
        if (!mapping.empty()) {
            std::unordered_map<WsNum, int> next;
            for (const auto& [id, pi] : m_wsPath) {
                WsNum to = id;
                for (const auto& [a, b] : mapping)
                    if (a == id)
                        to = b;
                next[to] = pi;
            }
            m_wsPath = std::move(next);
            for (auto& [mon, f] : m_full)
                for (const auto& [a, b] : mapping)
                    if (f.id == a) {
                        f.id = b;
                        break;
                    }
        }
        {
            std::lock_guard lk(m_mutex);
            m_pinnedSeq = m_seq; // every request made so far
        }
        request("reorder");
        tlog("assets", "remap pairs={} pinned={}", mapping.size(), m_pinnedSeq);
    }

    void CAssets::apply(SResult& r) {
        for (const auto& e : r.errors)
            logOnce(e.c_str(), e);
        if (r.theme.loaded)
            m_theme = r.theme;

        std::vector<STex> next;
        next.reserve(r.keep.size() + r.pixels.size());
        for (const auto& k : r.keep) { // already on the GPU: move them over
            const std::string& path = r.paths[k.path];
            for (auto& t : m_textures)
                if (t.tex && t.path >= 0 && t.path < static_cast<int>(m_paths.size()) && m_paths[t.path] == path && t.mtime == k.mtime && t.w == k.w && t.h == k.h) {
                    next.push_back(STex{k.path, k.mtime, k.w, k.h, std::move(t.tex)});
                    break;
                }
        }
        for (auto& p : r.pixels) { // createTexture needs the GL context: main thread only
            if (p.surface) {
                auto tex = g_pHyprRenderer->createTexture(p.surface);
                cairo_surface_destroy(p.surface);
                p.surface = nullptr;
                if (tex) {
                    next.push_back(STex{p.path, p.mtime, p.w, p.h, std::move(tex)});
                    ++m_uploads;
                }
            }
        }
        if (r.shadow) {
            m_shadow = g_pHyprRenderer->createTexture(r.shadow);
            cairo_surface_destroy(r.shadow);
            r.shadow = nullptr;
        }
        if (r.seq <= m_pinnedSeq) {
            // Requested before a reorder rewrote workspace-backgrounds.json: its ids may be the old
            // ones. Each workspace keeps the file it has now; a new read follows.
            std::unordered_map<WsNum, int> ws;
            for (const auto& [id, pi] : m_wsPath)
                if (pi >= 0 && pi < static_cast<int>(m_paths.size()))
                    if (const auto it = std::ranges::find(r.paths, m_paths[pi]); it != r.paths.end())
                        ws[id] = static_cast<int>(it - r.paths.begin());
            r.wsPath   = std::move(ws);
            m_deferred = "reorder";
        }
        m_textures    = std::move(next);
        m_paths       = std::move(r.paths);
        m_mtimes      = std::move(r.mtimes);
        m_wsPath      = std::move(r.wsPath);
        m_defaultPath = r.defaultPath;
        tlog("assets", "applied={} textures={} uploads={} paths={} k={:.4f}", r.seq, m_textures.size(), m_uploads, m_paths.size(), m_theme.k);
        if (g && g->state != EState::CLOSED)
            damageAll();
    }

    void CAssets::checkSources() {
        const std::string home   = envOr("HOME", "/");
        const std::string config = envOr("XDG_CONFIG_HOME", home + "/.config");
        const std::string state  = envOr("XDG_STATE_HOME", home + "/.local/state");
        std::string       sig;
        for (const std::string& p : {state + "/omarchy/current/theme/colors.toml", state + "/omarchy/current/theme/shell.toml", config + "/omarchy/shell.toml",
                                     state + "/omarchy/current/background", config + "/omarchy/workspace-backgrounds.json"}) {
            sig += std::to_string(mtimeOf(p));
            sig += ';';
        }
        if (char link[4096]; true) {
            const ssize_t n = ::readlink((state + "/omarchy/current/background").c_str(), link, sizeof(link) - 1);
            if (n > 0)
                sig.append(link, static_cast<size_t>(n));
        }
        for (const auto& m : State::monitorState()->monitors()) // a new monitor size needs textures too
            if (m)
                sig += std::format(";{}x{}", m->m_transformedSize.x, m->m_transformedSize.y);
        if (sig == m_sourceSig)
            return;
        m_sourceSig = std::move(sig);
        request("sources");
    }

    SP<Render::ITexture> CAssets::wallpaper(WsNum id, const PHLMONITOR& mon, bool full) {
        int pi = m_defaultPath;
        if (const auto it = m_wsPath.find(id); it != m_wsPath.end())
            pi = it->second;
        if (pi < 0 || pi >= static_cast<int>(m_paths.size()))
            return nullptr;
        if (full)
            if (const auto it = m_full.find(mon->m_id); it != m_full.end() && it->second.tex) {
                const auto [fw, fh] = pixelSizeOf(mon, 1);
                if (it->second.key == SFullKey{m_paths[pi], m_mtimes[pi], fw, fh})
                    return it->second.tex;
            }
        const auto [w, h] = pixelSizeOf(mon, 4);
        const STex* any   = nullptr;
        for (const auto& t : m_textures) {
            if (t.path != pi || !t.tex)
                continue;
            if (t.w == w && t.h == h)
                return t.tex;
            any = &t;
        }
        return any ? any->tex : nullptr;
    }

    std::string CAssets::describe() const {
        std::string out = std::format("assets theme_loaded={} k={:.4f} bg={:08x} green={:08x} shadow={} textures={} uploads={} default={}\n", m_theme.loaded ? 1 : 0, m_theme.k,
                                      m_theme.bg.getAsHex(), m_theme.green.getAsHex(), m_shadow ? 1 : 0, m_textures.size(), m_uploads,
                                      m_defaultPath >= 0 ? m_paths[m_defaultPath] : std::string{"-"});
        for (const auto& [id, pi] : m_wsPath)
            std::format_to(std::back_inserter(out), "  wallpaper ws={} path={}\n", id, pi >= 0 && pi < static_cast<int>(m_paths.size()) ? m_paths[pi] : std::string{"?"});
        for (const auto& t : m_textures)
            std::format_to(std::back_inserter(out), "  texture path={} size={}x{}\n", t.path >= 0 && t.path < static_cast<int>(m_paths.size()) ? m_paths[t.path] : std::string{"?"}, t.w,
                           t.h);
        std::format_to(std::back_inserter(out), "  full textures={} uploads={} wanted={}\n", m_full.size(), m_fullUploads, m_fullWanted.size());
        for (const auto& [mon, f] : m_full)
            std::format_to(std::back_inserter(out), "  full mon={} ws={} path={} size={}x{}\n", mon, f.id, f.key.path, f.key.w, f.key.h);
        return out;
    }

    void CAssets::freeResult(SResult& r) noexcept {
        for (auto& p : r.pixels)
            if (p.surface) {
                cairo_surface_destroy(p.surface);
                p.surface = nullptr;
            }
        if (r.shadow) {
            cairo_surface_destroy(r.shadow);
            r.shadow = nullptr;
        }
    }

    // ---------------------------------------------------------------- worker thread

    void CAssets::worker(std::stop_token st) {
        while (!st.stop_requested()) {
            SJob job;
            {
                std::unique_lock lk(m_mutex);
                if (!m_cv.wait(lk, st, [this] { return m_job.has_value(); }))
                    return; // stop requested
                job = std::move(*m_job);
                m_job.reset();
                m_busy = true;
            }

            SResult r;
            r.seq = job.seq;
            try {
                // Theme colours and the shell's spacing scale.
                std::string                                  text;
                std::unordered_map<std::string, std::string> kv;
                const std::string                            themeDir = job.stateHome + "/omarchy/current/theme";
                if (readFile(themeDir + "/colors.toml", text)) {
                    parseTomlLite(text, kv);
                    if (const auto it = kv.find("background"); it != kv.end())
                        if (const auto c = parseHex(it->second))
                            r.theme.bg = *c;
                    auto it = kv.find("green");
                    if (it == kv.end())
                        it = kv.find("color2");
                    if (it != kv.end())
                        if (const auto c = parseHex(it->second))
                            r.theme.green = *c;
                } else
                    r.errors.push_back(std::format("theme colours not found in {}; using tokyo-night", themeDir));
                kv.clear();
                for (const std::string& f : {themeDir + "/shell.toml", job.configHome + "/omarchy/shell.toml"}) // the user's file wins
                    if (readFile(f, text))
                        parseTomlLite(text, kv);
                const double base  = parseNumber(kv, "font.base-size").value_or(12);
                const double scale = parseNumber(kv, "spacing.scale").value_or(1);
                const auto   swf   = kv.find("spacing.scale-with-font");
                const bool   withFont = swf == kv.end() || swf->second != "false";
                r.theme.k      = std::clamp(scale * (withFont ? std::max(1.0 / 12, base / 12) : 1.0), 0.25, 4.0);
                r.theme.loaded = true;

                // Wallpapers: the general one and each workspace's own.
                std::error_code ec;
                const auto      bg = std::filesystem::canonical(job.stateHome + "/omarchy/current/background", ec);
                const auto addPath = [&r](const std::string& p) -> int {
                    for (size_t i = 0; i < r.paths.size(); ++i)
                        if (r.paths[i] == p)
                            return static_cast<int>(i);
                    const int64_t mt = mtimeOf(p);
                    if (mt < 0)
                        return -1;
                    r.paths.push_back(p);
                    r.mtimes.push_back(mt);
                    return static_cast<int>(r.paths.size() - 1);
                };
                if (!ec)
                    r.defaultPath = addPath(bg.string());
                if (r.defaultPath < 0)
                    r.errors.push_back(std::format("no wallpaper at {}/omarchy/current/background", job.stateHome));
                std::unordered_map<WsNum, std::string> wsPaths;
                if (readFile(job.configHome + "/omarchy/workspace-backgrounds.json", text)) {
                    SJsonScan scan{.s = text, .out = &wsPaths};
                    if (!scan.value())
                        r.errors.push_back("workspace-backgrounds.json could not be parsed");
                }
                for (const auto& [id, p] : wsPaths)
                    if (const int pi = addPath(p); pi >= 0)
                        r.wsPath[id] = pi;

                // Decode what the main thread does not have yet: each image once, then one crop per size.
                for (size_t pi = 0; pi < r.paths.size() && !st.stop_requested(); ++pi) {
                    std::vector<std::pair<int, int>> missing;
                    for (const auto& sz : job.sizes) {
                        const bool have = std::ranges::any_of(job.have, [&](const SJob::SHave& h) {
                            return h.path == r.paths[pi] && h.mtime == r.mtimes[pi] && h.w == sz.first && h.h == sz.second;
                        });
                        if (have)
                            r.keep.push_back(SPix{static_cast<int>(pi), r.mtimes[pi], sz.first, sz.second, nullptr});
                        else
                            missing.push_back(sz);
                    }
                    if (missing.empty())
                        continue;
                    Hyprgraphics::CImage img(r.paths[pi]);
                    if (st.stop_requested()) // RR-05: a stop waits for one decode, not for the crops too
                        break;
                    const auto cs = img.success() ? img.cairoSurface() : nullptr;
                    if (!cs || !cs->cairo()) {
                        r.errors.push_back(std::format("cannot decode {}: {}", r.paths[pi], img.getError()));
                        continue;
                    }
                    const Vector2D isz = cs->size();
                    if (isz.x < 1 || isz.y < 1)
                        continue;
                    for (const auto& sz : missing) {
                        if (st.stop_requested())
                            break;
                        if (cairo_surface_t* s = cropScaled(cs->cairo(), isz.x, isz.y, sz.first, sz.second))
                            r.pixels.push_back(SPix{static_cast<int>(pi), r.mtimes[pi], sz.first, sz.second, s});
                    }
                }
                if (job.needShadow && !st.stop_requested())
                    r.shadow = makeShadow();
            } catch (const std::exception& e) { r.errors.push_back(std::format("assets worker: {}", e.what())); } catch (...) {
                r.errors.push_back("assets worker: unknown exception");
            }

            std::lock_guard lk(m_mutex);
            m_busy = false;
            if (st.stop_requested()) {
                freeResult(r);
                return;
            }
            if (m_result) // an older result nobody picked up yet
                freeResult(*m_result);
            m_result = std::move(r);
        }
    }
    void CAssets::fullWorker(std::stop_token st) {
        while (!st.stop_requested()) {
            SFullDone d;
            {
                std::unique_lock lk(m_mutex);
                if (!m_fullCv.wait(lk, st, [this] { return !m_fullJobs.empty(); }))
                    return; // stop requested
                const auto it = m_fullJobs.begin();
                d.mon         = it->first;
                d.key         = std::move(it->second.first);
                d.id          = it->second.second;
                m_fullJobs.erase(it);
                m_fullBusy = true;
            }
            try {
                Hyprgraphics::CImage img(d.key.path);
                if (!st.stop_requested()) { // RR-05: no crop after a stop
                    const auto cs = img.success() ? img.cairoSurface() : nullptr;
                    if (!cs || !cs->cairo())
                        d.error = std::format("cannot decode {}: {}", d.key.path, img.getError());
                    else if (const Vector2D isz = cs->size(); isz.x >= 1 && isz.y >= 1)
                        d.surface = cropScaled(cs->cairo(), isz.x, isz.y, d.key.w, d.key.h);
                }
            } catch (const std::exception& e) { d.error = std::format("assets full-size worker: {}", e.what()); } catch (...) {
                d.error = "assets full-size worker: unknown exception";
            }
            std::lock_guard lk(m_mutex);
            m_fullBusy = false;
            if (st.stop_requested()) {
                if (d.surface)
                    cairo_surface_destroy(d.surface);
                return;
            }
            m_fullDone.push_back(std::move(d));
        }
    }
}
