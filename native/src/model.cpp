#include "model.hpp"
#include "state.hpp"
#include "reorder.hpp"
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>
#include <map>

OMASPACES_NS {
    namespace {
        int blockOf(int64_t id) {
            return static_cast<int>((id - 1) / kSlots);
        }

        // Omarchy's connector -> block records ($XDG_STATE_HOME/omarchy/monitors/workspaces,
        // "<block>\t<connector>\t<description>" per line), read as the bar's Workspaces.qml reads
        // them. Re-read only when the file's identity, size or mtime changes (one stat per call).
        struct SBlockFile {
            bool                       seen  = false;
            dev_t                      dev   = 0;
            ino_t                      ino   = 0;
            off_t                      size  = -1;
            timespec                   mtime = {};
            std::map<std::string, int> blocks;
        };

        const std::map<std::string, int>& monitorBlocks() {
            static SBlockFile f;
            const char*       x    = getenv("XDG_STATE_HOME");
            const char*       home = getenv("HOME");
            const std::string path = (x && *x ? std::string{x} : std::string{home && *home ? home : "/"} + "/.local/state") + "/omarchy/monitors/workspaces";
            struct stat       st{};
            if (::stat(path.c_str(), &st) != 0 || !S_ISREG(st.st_mode) || st.st_size > (1 << 16)) {
                f = SBlockFile{};
                return f.blocks;
            }
            if (f.seen && f.dev == st.st_dev && f.ino == st.st_ino && f.size == st.st_size && f.mtime.tv_sec == st.st_mtim.tv_sec && f.mtime.tv_nsec == st.st_mtim.tv_nsec)
                return f.blocks;
            f       = SBlockFile{.seen = true, .dev = st.st_dev, .ino = st.st_ino, .size = st.st_size, .mtime = st.st_mtim};
            const int fd = ::open(path.c_str(), O_RDONLY | O_CLOEXEC);
            if (fd < 0)
                return f.blocks;
            std::string text;
            char        buf[4096];
            for (ssize_t n; (n = ::read(fd, buf, sizeof(buf))) != 0 && text.size() <= (1 << 16);) {
                if (n < 0) {
                    if (errno == EINTR)
                        continue;
                    break;
                }
                text.append(buf, static_cast<size_t>(n));
            }
            ::close(fd);
            size_t pos = 0;
            while (pos < text.size()) {
                size_t eol = text.find('\n', pos);
                if (eol == std::string::npos)
                    eol = text.size();
                const std::string_view line{text.data() + pos, eol - pos};
                pos               = eol + 1;
                const size_t t1   = line.find('\t');
                const size_t t2   = t1 == std::string_view::npos ? t1 : line.find('\t', t1 + 1);
                if (t1 == 0 || t1 == std::string_view::npos || t1 > 6 || t2 == std::string_view::npos || t2 == t1 + 1)
                    continue; // as the bar: at least three fields and a connector
                int  v  = 0;
                bool ok = true;
                for (char c : line.substr(0, t1)) {
                    if (c < '0' || c > '9') {
                        ok = false;
                        break;
                    }
                    v = v * 10 + (c - '0');
                }
                if (ok)
                    f.blocks[std::string{line.substr(t1 + 1, t2 - t1 - 1)}] = v;
            }
            return f.blocks;
        }

        CBox lerpBox(const CBox& a, const CBox& b, double e) {
            return CBox{a.x + (b.x - a.x) * e, a.y + (b.y - a.y) * e, a.w + (b.w - a.w) * e, a.h + (b.h - a.h) * e};
        }

        CBox scaledAbout(const CBox& b, double z) {
            if (z == 1)
                return b;
            const double w = b.w * z, h = b.h * z;
            return CBox{b.x - (w - b.w) / 2, b.y - (h - b.h) / 2, w, h};
        }

        bool contains(const CBox& outer, const CBox& inner) {
            return inner.x >= outer.x && inner.y >= outer.y && inner.x + inner.w <= outer.x + outer.w && inner.y + inner.h <= outer.y + outer.h;
        }

        CBox unite(const CBox& a, const CBox& b) {
            const double x0 = std::min(a.x, b.x), y0 = std::min(a.y, b.y);
            const double x1 = std::max(a.x + a.w, b.x + b.w), y1 = std::max(a.y + a.h, b.y + b.h);
            return CBox{x0, y0, x1 - x0, y1 - y0};
        }

        // Everything a tile paints: its box, its shadow, its frame.
        CBox extentOf(const STilePlan& tp) {
            CBox ext = tp.box;
            if (tp.frameA > 0)
                ext = unite(ext, CBox{tp.box.x - kFrameWidth, tp.box.y - kFrameWidth, tp.box.w + 2 * kFrameWidth, tp.box.h + 2 * kFrameWidth});
            if (tp.shadowA > 0)
                ext = unite(ext, CBox{tp.box.x - kShadowPad, tp.box.y - kShadowPad + kShadowOffset, tp.box.w + 2 * kShadowPad, tp.box.h + 2 * kShadowPad});
            return ext;
        }
    }

    int space(double px, double k) {
        return std::max(1, static_cast<int>(std::lround(px * k)));
    }

    // Service.qml layoutFor(): the same numbers, the grid centred on the whole monitor.
    SLayout layoutFor(int n, double W, double H, double k) {
        SLayout L;
        L.n               = n;
        L.gap             = space(28, k);
        const double maxW = W * 0.88, maxH = H * 0.78;
        const double aspect = H > 0 ? W / H : 16.0 / 9.0;
        L.cols            = std::max(1, std::min(n, 5));
        L.rows            = std::max(1, (n + L.cols - 1) / L.cols);
        double tileW      = std::min<double>(space(460, k), (maxW - L.gap * (L.cols - 1)) / L.cols);
        const double fitByHeight = ((maxH - L.gap * (L.rows - 1)) / L.rows) * aspect;
        tileW             = std::floor(std::max<double>(space(140, k), std::min(tileW, fitByHeight)));
        L.tileW           = tileW;
        L.tileH           = std::round(tileW / aspect);
        const double gridW = L.cols * L.tileW + (L.cols - 1) * L.gap;
        const double gridH = L.rows * L.tileH + (L.rows - 1) * L.gap;
        L.x0              = std::round((W - gridW) / 2); // Qt anchors.centerIn aligns to whole pixels
        L.y0              = std::round((H - gridH) / 2);
        return L;
    }

    CBox tileBox(const SLayout& L, int index) {
        const int col = index % L.cols; // TODO(M4): mirrored for right-to-left languages
        const int row = index / L.cols;
        return CBox{L.x0 + col * (L.tileW + L.gap), L.y0 + row * (L.tileH + L.gap), L.tileW, L.tileH};
    }

    // Service.qml workspaceIdsFor(), with one change (D9): an existing workspace is a tile only on
    // the board of the monitor it lives on.
    void buildBoard(const PHLMONITOR& mon, SBoard& out) {
        out.n        = 0;
        out.active   = -1;
        out.blockEnd = 0;

        struct SWs {
            WsNum                  id   = 0;
            const PHLWORKSPACEREF* ref  = nullptr;
            bool                   here = false;
        };
        std::array<SWs, 128> all;
        int                  na = 0;
        for (const auto& ref : State::workspaceState()->workspaces()) {
            if (na >= static_cast<int>(all.size()))
                break;
            const auto id = ref->numberedID();
            if (!id || *id == 0)
                continue;
            all[na++] = SWs{*id, &ref, ref->m_monitor.get() == mon.get()};
        }
        const auto find = [&](WsNum id) -> const SWs* {
            for (int i = 0; i < na; ++i)
                if (all[i].id == id)
                    return &all[i];
            return nullptr;
        };

        std::optional<WsNum> activeId;
        if (mon->m_activeWorkspace)
            activeId = mon->m_activeWorkspace->numberedID();
        if (activeId && *activeId == 0)
            activeId.reset();
        // The bar's block (Workspaces.qml): Omarchy's record for this connector, else the block of
        // the workspace the monitor shows.
        int block = activeId ? blockOf(*activeId) : 0;
        if (const auto& rec = monitorBlocks(); rec.contains(mon->m_name))
            block = rec.at(mon->m_name);
        const int64_t base  = static_cast<int64_t>(block) * kSlots;

        std::array<WsNum, kMaxTiles> ids{};
        int                          ni = 0;
        for (int k = 1; k <= kBaseTiles && ni < kMaxTiles; ++k) {
            const auto id = static_cast<WsNum>(base + k);
            if (const SWs* w = find(id); w && !w->here)
                continue; // lives on another monitor: a tile on that monitor's board only (D9)
            ids[ni++] = id;
        }
        const int blockStart = ni;
        for (int i = 0; i < na && ni < kMaxTiles; ++i)
            if (all[i].here && blockOf(all[i].id) == block && all[i].id > base + kBaseTiles)
                ids[ni++] = all[i].id;
        std::sort(ids.begin() + blockStart, ids.begin() + ni);
        const int guestStart = ni;
        for (int i = 0; i < na && ni < kMaxTiles; ++i)
            if (all[i].here && blockOf(all[i].id) != block)
                ids[ni++] = all[i].id;
        std::sort(ids.begin() + guestStart, ids.begin() + ni);

        for (int i = 0; i < ni; ++i) {
            auto& t = out.tiles[i];
            t.id    = ids[i];
            if (const SWs* w = find(ids[i]); w && w->here)
                t.ws = *w->ref;
            else
                t.ws.reset();
            if (activeId && ids[i] == *activeId)
                out.active = i;
        }
        for (int i = ni; i < out.n; ++i) // drop stale references beyond the new count
            out.tiles[i].ws.reset();
        out.n        = ni;
        out.blockEnd = guestStart;
    }

    void planFrame(const PHLMONITOR& mon, SMonFrame& f, Time::steady_tp t) {
        auto& p        = f.plan;
        p.order.clear();
        p.empty        = true;
        p.scrimCovered = false;
        p.culled       = 0;
        p.tiles        = 0;
        buildBoard(mon, f.board);
        const SBoard& b = f.board;
        const double  W = mon->m_size.x, H = mon->m_size.y;
        if (b.n == 0 || W <= 0 || H <= 0)
            return;

        const double k  = g->assets.theme().k;
        const float  R  = static_cast<float>(std::max(g->rounding, space(10, k)));
        p.layout        = layoutFor(b.n, W, H, k);
        p.tiles         = b.n;
        p.R             = R;
        const float hold = g->opt.debugHoldE.get(); // tests (T12): OPEN drawn at a fixed zoom, the origin as the big tile
        const bool  held = hold >= 0.F && g->state == EState::OPEN;
        const float e    = std::clamp(held ? hold : g->zoom.value(t), 0.F, 1.F);
        p.e             = e;
        // Less than half a pixel from the full output, the big tile is the full output: scale
        // exactly 1, so the last frames of a close match the plain desktop (at a scale just
        // below 1 the windows lose their last pixel row and column).
        const float eBig = (1.F - e) * static_cast<float>(std::max(W, H) * mon->m_scale) < 0.5F ? 1.F : e;
        const float decor = std::clamp(g->decor.value(t), 0.F, 1.F), others = std::clamp(g->others.value(t), 0.F, 1.F);
        const float grey  = std::clamp(f.grey.value(t), 0.F, 1.F);
        const auto  bigIt = g->big.find(mon->m_id);
        // §6.3: the selection is found again by its workspace id, otherwise (its workspace went
        // away) by its last index, clamped; the selection then names that tile.
        if (g->sel.monitor == mon->m_id && g->state != EState::CLOSED) {
            int found = -1;
            for (int i = 0; i < b.n && found < 0; ++i)
                if (b.tiles[i].id == g->sel.workspace)
                    found = i;
            if (found < 0) {
                found            = std::clamp(g->sel.lastIndex, 0, b.n - 1);
                g->sel.workspace = b.tiles[found].id;
                reconcileZoom(t); // the tile it names now zooms in, from where it is
            }
            g->sel.lastIndex = found;
        }
        const bool  selHere  = g->sel.shown && g->sel.monitor == mon->m_id;
        const bool  switched = g->switched.contains(mon->m_id);
        const CBox  full{0, 0, W, H};
        // QML's big is the origin only while it reveals and the target only while it enters
        // (Service.qml:1512, :1519). At rest (OPEN) the origin is a tile like the others: drawn
        // in index order, its picture at 0.9 (:1647), zoomable once it is no longer active (a
        // switch while open); only its shadow and frame still fade in (decor, 160 ms).
        const bool  settled  = g->state == EState::OPEN && !held;

        std::array<STilePlan, kMaxTiles>& tiles = f.scratch;
        int                               bigIdx = -1, zoomIdx = -1;
        for (int i = 0; i < b.n; ++i) {
            STilePlan& tp     = tiles[i];
            tp                = STilePlan{};
            tp.id             = b.tiles[i].id;
            tp.ws             = b.tiles[i].ws;
            tp.index          = i;
            tp.active         = i == b.active;
            const bool bigRole = bigIt != g->big.end() && tp.id == bigIt->second;
            tp.big            = bigRole && !settled;
            tp.selected       = selHere && tp.id == g->sel.workspace;
            // Every tile has its own zoom timeline (state.cpp reconcileZoom): 1 unless it is the
            // selection or still shrinking back from it.
            tp.z              = tileZoomAt(mon->m_id, tp.id, t);
            const CBox base   = tileBox(p.layout, i);
            if (tp.big) {
                // A commit's target leaves its zoom over the close as QML's Behavior does; the
                // zoom fades with e, so the full output is exact at e = 1.
                const double z = 1 + (tp.z - 1) * (1 - eBig);
                tp.box         = scaledAbout(lerpBox(base, full, eBig), z);
                tp.radius      = R * (1 - eBig) * static_cast<float>(z);
                tp.shadowA     = 0.45F * decor;
                tp.frameA      = tp.active ? decor : 0;
                // The texture as the live path draws it (liveWallDim): 0.9 at the tile's size, 1
                // full screen. A big tile that shows the texture (a switch, or the active tile
                // after a reorder renumbered it, §9.6) keeps the brightness of the frame before.
                tp.wallA       = 1 - 0.1F * (1 - eBig);
                tp.z           = static_cast<float>(z);
                // Its layers' live blur fades in with e (render.cpp): none in its slot, where
                // every tile draws them without it, all of it at full screen, the desktop's own
                // look (exact at e = 1, T5). No jump when the origin becomes a plain tile at OPEN
                // or when a commit makes a small tile the big one.
                tp.blurW       = eBig;
                // With frosted tile pictures the small tiles' cards are frosted too: the big
                // tile keeps all of its blur, so the look is frosted at both ends (design M2 §6.5).
                if (tilefb::bigFullBlur())
                    tp.blurW = 1;
                tp.e           = eBig;
                bigIdx         = i;
            } else {
                const float fade = bigRole ? decor : others; // the origin's decor fades in at OPEN
                tp.box           = scaledAbout(base, tp.z);
                tp.radius        = R * tp.z;
                tp.shadowA       = 0.45F * fade;
                tp.frameA        = tp.active ? fade : 0;
                tp.wallA         = 0.9F;
                // QML's z (Service.qml:1557): the zoomed tile (highlighted, not active) above
                // the others at 0, which keep their index order (also one shrinking back).
                // D18: the active tile too, once the selection has moved since the open.
                if (tp.selected && (!tp.active || g->navigated))
                    zoomIdx = i;
            }
            tp.grey          = grey;
            tp.liveWallpaper = tp.active && !switched;
            // Small tiles show the wallpaper at 0.9 over the backdrop; the live layer has no alpha,
            // so a backdrop-coloured rect at 0.1 over it gives the same pixels (none when full screen).
            tp.liveWallDim = tp.liveWallpaper ? 0.1F * (tp.big ? 1 - e : 1) : 0;
        }

        // Culling (§7.2): the no-cull element turns Hyprland's culling off for the whole pass.
        bool             covered[kMaxTiles] = {};
        if (bigIdx >= 0) {
            const CBox&  bb = tiles[bigIdx].box;
            const double r  = tiles[bigIdx].radius;
            p.scrimCovered  = contains(bb, full) && r < 0.5;
            const CBox bandH{bb.x + r, bb.y, bb.w - 2 * r, bb.h};
            const CBox bandV{bb.x, bb.y + r, bb.w, bb.h - 2 * r};
            for (int i = 0; i < b.n; ++i) {
                if (i == bigIdx)
                    continue;
                const CBox ext = extentOf(tiles[i]);
                covered[i]     = p.scrimCovered || contains(bandH, ext) || contains(bandV, ext);
                if (covered[i])
                    ++p.culled;
            }
        }

        // QML's z (Service.qml:1557): big 10, zoomed 1, the rest 0 in index order. The big tile
        // exists only while OPENING and CLOSING.
        const auto push = [&](int i) {
            if (i >= 0 && !covered[i])
                p.order.push_back(tiles[i]);
        };
        for (int i = 0; i < b.n; ++i)
            if (i != bigIdx && i != zoomIdx)
                push(i);
        push(zoomIdx);
        push(bigIdx);
        reorder::applyToPlan(mon, f, t); // a move under way (M3a): offsets, the moving tile on top
        p.empty = p.order.empty();
    }

    std::optional<SSelection> tileAt(const Vector2D& global) {
        if (!g)
            return std::nullopt;
        for (const auto& m : State::monitorState()->monitors()) {
            if (!m)
                continue;
            const CBox monBox{m->m_position, m->m_size};
            if (!monBox.containsPoint(global))
                continue;
            const auto it = g->frames.find(m->m_id);
            if (it == g->frames.end())
                return std::nullopt;
            const Vector2D local = global - m->m_position;
            const auto&    order = it->second.plan.order;
            for (auto tp = order.rbegin(); tp != order.rend(); ++tp)
                if (tp->box.containsPoint(local))
                    return SSelection{.monitor = m->m_id, .workspace = tp->id, .lastIndex = tp->index, .shown = true};
            return std::nullopt;
        }
        return std::nullopt;
    }

    bool onAnyBoard(const PHLWORKSPACE& ws) {
        if (!g || !ws)
            return false;
        const auto num = ws->numberedID();
        const auto mon = ws->m_monitor.lock();
        for (const auto& [id, f] : g->frames)
            for (int i = 0; i < f.board.n; ++i) {
                const auto& t = f.board.tiles[i];
                if (t.ws.get() == ws.get())
                    return true;
                // a placeholder in the last frame that exists now (created by a move or a switch)
                if (!t.ws && num && *num == t.id && mon && mon->m_id == id)
                    return true;
            }
        return false;
    }
}
