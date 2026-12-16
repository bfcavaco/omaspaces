#include "reorder.hpp"
#include "state.hpp"
#include "guard.hpp"
#include "actions.hpp"

#include <fcntl.h>
#include <functional>

#include <hyprland/src/layout/space/Space.hpp>
#include <unistd.h>

OMASPACES_NS {
    namespace {
        constexpr float kShiftMs      = 200;   // Service.qml shiftMs: the glide, Bezier 0.23,1,0.32,1 (Style.easeOut)
        constexpr float kLiftMs       = 130;   // the scale, OutBack 1.4 (Service.qml:1559-1565)
        constexpr float kLift         = 0.92F; // the picked-up tile (Service.qml:1557)
        constexpr float kCrossMs      = 260;   // a move across monitors: the glides, tiles sliding past the edges
        constexpr int   kCoverExtraMs = 150;   // bfcavaco.background re-reads the JSON after the id change

        using EPhase = SReorder::EPhase;

        SReorder& R() {
            return g->reorder;
        }

        float dur(float ms) {
            return g->animsOn ? ms : 0.F; // Style.duration(): 0 with reduced motion
        }

        const char* phaseName(EPhase p) {
            switch (p) {
                case EPhase::IDLE: return "IDLE";
                case EPhase::DRAG: return "DRAG";
                case EPhase::SETTLE: return "SETTLE";
            }
            return "?";
        }

        // Service.qml slotFor(): where tile k shows up while the move from -> to is under way.
        int slotFor(int k, int from, int to) {
            if (k == from)
                return to;
            if (from < to && k > from && k <= to)
                return k - 1;
            if (to < from && k >= to && k < from)
                return k + 1;
            return k;
        }

        // Service.qml slotOf(): the place of an id in its block, 1 ... 10 (the JSON's "desktop").
        int64_t slotOf(WsNum id) {
            return (static_cast<int64_t>(id) - 1) % kSlots + 1;
        }

        CBox scaledAbout(const CBox& b, double z) {
            const double w = b.w * z, h = b.h * z;
            return CBox{b.x - (w - b.w) / 2, b.y - (h - b.h) / 2, w, h};
        }

        Vector2D gridPos(const SLayout& L, int k) {
            const CBox b = tileBox(L, k);
            return {b.x, b.y};
        }

        SLayout layoutOf(const PHLMONITOR& mon, int n) {
            return layoutFor(std::max(1, n), mon->m_size.x, mon->m_size.y, g->assets.theme().k);
        }

        std::string envOr(const char* name, const std::string& fallback) {
            const char* v = getenv(name);
            return v && *v ? std::string{v} : fallback;
        }

        std::string homeDir() {
            return envOr("HOME", "/");
        }

        bool readSmallFile(const std::string& path, std::string& out, size_t maxBytes = 1 << 20) {
            out.clear();
            const int fd = ::open(path.c_str(), O_RDONLY | O_CLOEXEC);
            if (fd < 0)
                return false;
            char buf[16384];
            bool ok = true;
            while (true) {
                const ssize_t n = ::read(fd, buf, sizeof(buf));
                if (n < 0) {
                    if (errno == EINTR)
                        continue;
                    ok = false;
                    break;
                }
                if (n == 0)
                    break;
                out.append(buf, static_cast<size_t>(n));
                if (out.size() > maxBytes) {
                    ok = false;
                    break;
                }
            }
            ::close(fd);
            return ok;
        }

        // Omarchy's records of workspaces that joined this monitor's block while their own monitor
        // was unplugged (monitor-workspaces.lua: "<id>\t<original id>\t<identity>" per line).
        // Omarchy keys them by id and moves them back by id when that monitor returns, so a
        // renumber would send other content there: such ids are never renumbered. Read-only.
        std::set<WsNum> mergedIds() {
            std::set<WsNum> out;
            std::string     text;
            if (!readSmallFile(envOr("XDG_STATE_HOME", homeDir() + "/.local/state") + "/omarchy/monitors/workspaces-merged", text))
                return out;
            size_t pos = 0;
            while (pos < text.size()) {
                size_t eol = text.find('\n', pos);
                if (eol == std::string::npos)
                    eol = text.size();
                const std::string_view line{text.data() + pos, eol - pos};
                pos = eol + 1;
                // "^(%d+)\t(%d+)\t(.+)$"
                const size_t t1 = line.find('\t');
                const size_t t2 = t1 == std::string_view::npos ? t1 : line.find('\t', t1 + 1);
                if (t1 == 0 || t1 == std::string_view::npos || t2 == std::string_view::npos || t2 == t1 + 1 || t2 + 1 >= line.size() || t1 > 9)
                    continue;
                const auto digits = [](std::string_view s) { return std::ranges::all_of(s, [](char c) { return c >= '0' && c <= '9'; }); };
                if (!digits(line.substr(0, t1)) || !digits(line.substr(t1 + 1, t2 - t1 - 1)))
                    continue;
                uint64_t v = 0;
                for (char c : line.substr(0, t1))
                    v = v * 10 + static_cast<uint64_t>(c - '0');
                if (v > 0)
                    out.insert(static_cast<WsNum>(v));
            }
            return out;
        }

        // ------------------------------------------------------------ workspace-backgrounds.json

        size_t skipWs(std::string_view s, size_t i) {
            while (i < s.size() && (s[i] == ' ' || s[i] == '\t' || s[i] == '\n' || s[i] == '\r'))
                ++i;
            return i;
        }

        // A string at s[i] == '"': the index after it (npos if malformed). out: its raw text
        // between the quotes (the keys we compare are plain digits or ASCII names).
        size_t scanString(std::string_view s, size_t i, std::string* out) {
            if (i >= s.size() || s[i] != '"')
                return std::string_view::npos;
            const size_t start = ++i;
            while (i < s.size()) {
                if (s[i] == '\\') {
                    i += 2;
                    continue;
                }
                if (s[i] == '"') {
                    if (out)
                        *out = std::string{s.substr(start, i - start)};
                    return i + 1;
                }
                ++i;
            }
            return std::string_view::npos;
        }

        struct SMember {
            std::string key;
            size_t      keyStart = 0, valStart = 0, valEnd = 0; // [keyStart, valEnd) is the member
        };

        size_t skipValue(std::string_view s, size_t i, int depth);

        // The members of the object at s[i] == '{'; end: the index after its '}'.
        bool members(std::string_view s, size_t i, std::vector<SMember>& out, size_t& end, int depth) {
            if (i >= s.size() || s[i] != '{' || depth > 32)
                return false;
            i = skipWs(s, i + 1);
            if (i < s.size() && s[i] == '}') {
                end = i + 1;
                return true;
            }
            while (i < s.size()) {
                SMember m;
                m.keyStart = i;
                i          = scanString(s, i, &m.key);
                if (i == std::string_view::npos)
                    return false;
                i = skipWs(s, i);
                if (i >= s.size() || s[i] != ':')
                    return false;
                m.valStart = skipWs(s, i + 1);
                m.valEnd   = skipValue(s, m.valStart, depth + 1);
                if (m.valEnd == std::string_view::npos)
                    return false;
                out.push_back(std::move(m));
                i = skipWs(s, out.back().valEnd);
                if (i < s.size() && s[i] == ',') {
                    i = skipWs(s, i + 1);
                    continue;
                }
                if (i < s.size() && s[i] == '}') {
                    end = i + 1;
                    return true;
                }
                return false;
            }
            return false;
        }

        size_t skipValue(std::string_view s, size_t i, int depth) {
            if (i >= s.size() || depth > 32)
                return std::string_view::npos;
            if (s[i] == '"')
                return scanString(s, i, nullptr);
            if (s[i] == '{') {
                std::vector<SMember> m;
                size_t               end = 0;
                return members(s, i, m, end, depth) ? end : std::string_view::npos;
            }
            if (s[i] == '[') {
                i = skipWs(s, i + 1);
                if (i < s.size() && s[i] == ']')
                    return i + 1;
                while (i < s.size()) {
                    i = skipValue(s, i, depth + 1);
                    if (i == std::string_view::npos)
                        return i;
                    i = skipWs(s, i);
                    if (i < s.size() && s[i] == ',') {
                        i = skipWs(s, i + 1);
                        continue;
                    }
                    if (i < s.size() && s[i] == ']')
                        return i + 1;
                    return std::string_view::npos;
                }
                return std::string_view::npos;
            }
            const size_t start = i;
            while (i < s.size() && std::string_view{"+-.0123456789eEtruefalsn"}.find(s[i]) != std::string_view::npos)
                ++i;
            return i > start ? i : std::string_view::npos;
        }

        std::optional<WsNum> idOfKey(const std::string& key) {
            if (key.empty() || key.size() > 9 || !std::ranges::all_of(key, [](char c) { return c >= '0' && c <= '9'; }))
                return std::nullopt;
            uint64_t v = 0;
            for (char c : key)
                v = v * 10 + static_cast<uint64_t>(c - '0');
            return v > 0 ? std::optional<WsNum>{static_cast<WsNum>(v)} : std::nullopt;
        }

        // An entry's text with its "desktop" set to n (added after its last member if absent);
        // everything else byte for byte.
        std::string withDesktop(std::string_view v, int64_t n) {
            std::vector<SMember> m;
            size_t               end = 0;
            if (v.empty() || v[0] != '{' || !members(v, 0, m, end, 1))
                return std::string{v}; // not an object: left as it is
            for (const auto& e : m)
                if (e.key == "desktop")
                    return std::string{v.substr(0, e.valStart)} + std::to_string(n) + std::string{v.substr(e.valEnd)};
            if (m.empty())
                return std::format("{{\"desktop\": {}}}", n);
            const std::string_view lead = v.substr(1, m.front().keyStart - 1); // the indentation of its members
            return std::string{v.substr(0, m.back().valEnd)} + "," + std::string{lead.empty() ? std::string_view{" "} : lead} + std::format("\"desktop\": {}", n) +
                std::string{v.substr(m.back().valEnd)};
        }

        // Service.qml remapBackgrounds(pairs, 0): each workspace's entry goes to its new id with its
        // "desktop" updated; the entries of the ids that move and have no entry to take over go.
        // Unknown fields, other top-level members and the layout stay; the entries are written in
        // ascending id order, as QML's JSON.stringify does. nullopt: nothing changes; err: malformed.
        // An entry's text with member key set to the JSON value val, if it has that member.
        std::string withMember(std::string_view v, std::string_view key, const std::string& val) {
            std::vector<SMember> m;
            size_t               end = 0;
            if (v.empty() || v[0] != '{' || !members(v, 0, m, end, 1))
                return std::string{v};
            for (const auto& e : m)
                if (e.key == key)
                    return std::string{v.substr(0, e.valStart)} + val + std::string{v.substr(e.valEnd)};
            return std::string{v};
        }

        std::string jsonString(std::string_view s) {
            std::string out = "\"";
            for (const char c : s) {
                if (c == '"' || c == '\\')
                    out += '\\';
                if (static_cast<unsigned char>(c) >= 0x20)
                    out += c;
            }
            return out + "\"";
        }

        // A move across monitors is not a permutation of its ids: an entry under an id that only
        // receives (the far monitor's new last id) and moves nowhere goes, so no id is written
        // twice. labels: the "monitor" member of an entry under its new id (the far monitor's).
        std::optional<std::string> remapBackgroundsJson(std::string_view text, const std::vector<std::pair<WsNum, WsNum>>& pairs, std::string& err,
                                                        const std::map<WsNum, std::string>& labels = {}) {
            const size_t         i0 = skipWs(text, 0);
            std::vector<SMember> top;
            size_t               topEnd = 0;
            if (i0 >= text.size() || !members(text, i0, top, topEnd, 0)) {
                err = "not a JSON object";
                return std::nullopt;
            }
            const SMember* wsm = nullptr;
            for (const auto& m : top)
                if (m.key == "workspaces" && m.valStart < text.size() && text[m.valStart] == '{')
                    wsm = &m;
            if (!wsm)
                return std::nullopt;
            std::vector<SMember> entries;
            size_t               wsEnd = 0;
            if (!members(text, wsm->valStart, entries, wsEnd, 1)) {
                err = "\"workspaces\" is malformed";
                return std::nullopt;
            }
            const auto mapped = [&](WsNum id) -> std::optional<WsNum> {
                for (const auto& [a, b] : pairs)
                    if (a == id)
                        return b;
                return std::nullopt;
            };
            struct SOut {
                std::optional<WsNum> id; // numeric key (sorted first), else kept in place after them
                std::string          text;
                size_t               order = 0;
            };
            std::vector<SOut> out;
            bool              changed = false;
            for (size_t k = 0; k < entries.size(); ++k) {
                const auto& e   = entries[k];
                const auto  id  = idOfKey(e.key);
                const auto  dst = id ? mapped(*id) : std::nullopt;
                if (!dst) {
                    if (id && std::ranges::any_of(pairs, [&](const auto& p) { return p.second == *id; })) {
                        changed = true; // taken over by the entry that moves here
                        continue;
                    }
                    out.push_back({id, std::string{text.substr(e.keyStart, e.valEnd - e.keyStart)}, k});
                    continue;
                }
                changed                    = true;
                const std::string_view gap = text.substr(e.keyStart, e.valStart - e.keyStart).substr(e.key.size() + 2); // ": "
                std::string            val = withDesktop(text.substr(e.valStart, e.valEnd - e.valStart), slotOf(*dst));
                if (const auto it = labels.find(*dst); it != labels.end())
                    val = withMember(val, "monitor", jsonString(it->second));
                out.push_back({*dst, std::format("\"{}\"", *dst) + std::string{gap} + val, k});
            }
            if (!changed)
                return std::nullopt;
            std::ranges::stable_sort(out, [](const SOut& a, const SOut& b) {
                if (a.id && b.id)
                    return *a.id < *b.id;
                if (a.id != b.id)
                    return a.id.has_value(); // numeric keys first, as a JS object
                return a.order < b.order;
            });
            // The object's own layout: what came before its first member, between two members and
            // after its last one.
            const size_t           open = wsm->valStart, close = wsEnd - 1;
            const std::string_view lead = text.substr(open + 1, entries.front().keyStart - open - 1);
            const std::string_view tail = text.substr(entries.back().valEnd, close - entries.back().valEnd);
            std::string            sep  = entries.size() > 1 ? std::string{text.substr(entries[0].valEnd, entries[1].keyStart - entries[0].valEnd)} : "," + std::string{lead};
            std::string            body = std::string{text.substr(0, open + 1)} + std::string{lead};
            for (size_t k = 0; k < out.size(); ++k) {
                if (k > 0)
                    body += sep;
                body += out[k].text;
            }
            body += std::string{tail} + std::string{text.substr(close)};
            return body;
        }

        std::string backgroundsPath() {
            return envOr("XDG_CONFIG_HOME", homeDir() + "/.config") + "/omarchy/workspace-backgrounds.json";
        }

        // ------------------------------------------------------------ the move

        PHLWORKSPACE workspaceById(WsNum id) {
            for (const auto& ref : State::workspaceState()->workspaces()) {
                const auto ws = ref.lock();
                if (!ws)
                    continue;
                if (const auto n = ws->numberedID(); n && *n == id)
                    return ws;
            }
            return nullptr;
        }

        bool sameBoard(const SReorder& r, const SBoard& b) {
            if (b.n != r.n || b.blockEnd != r.blockEnd)
                return false;
            for (int i = 0; i < b.n; ++i)
                if (b.tiles[i].id != r.ids[i] || !(b.tiles[i].ws == r.refs[i]))
                    return false;
            return true;
        }

        void snapshot(SReorder& r, const SBoard& b) {
            r.n        = b.n;
            r.blockEnd = b.blockEnd;
            for (int i = 0; i < kMaxTiles; ++i) {
                r.ids[i] = i < b.n ? b.tiles[i].id : 0;
                if (i < b.n)
                    r.refs[i] = b.tiles[i].ws;
                else
                    r.refs[i].reset();
            }
        }

        // Is k a place the moving tile may go to? A block tile (no guest), with no merged id from
        // the moving tile's place to k (each of them would be renumbered).
        bool validTarget(const SReorder& r, int k) {
            if (k < 0 || k >= r.blockEnd || r.from < 0 || r.from >= r.blockEnd)
                return false;
            for (int j = std::min(r.from, k); j <= std::max(r.from, k); ++j)
                if (r.fixed[j])
                    return false;
            return true;
        }

        void resetGlides(SReorder& r) {
            for (int k = 0; k < kMaxTiles; ++k) {
                r.dx[k] = SAnim::constant(0);
                r.dy[k] = SAnim::constant(0);
            }
        }

        // Every tile towards its place for the target r.to (QML slotDX/slotDY and their Behavior);
        // the dragged tile follows the pointer instead.
        void retargetGlides(SReorder& r, const SLayout& L, Time::steady_tp t) {
            for (int k = 0; k < r.n; ++k) {
                if (r.phase == EPhase::DRAG && k == r.moving)
                    continue;
                const int      s = r.committed ? k : slotFor(k, r.from, r.to);
                const Vector2D d = gridPos(L, s) - gridPos(L, k);
                if (r.dx[k].to != static_cast<float>(d.x) || r.dy[k].to != static_cast<float>(d.y)) {
                    r.dx[k].retarget(static_cast<float>(d.x), t, dur(kShiftMs), ECurve::BEZIER, &r.glide);
                    r.dy[k].retarget(static_cast<float>(d.y), t, dur(kShiftMs), ECurve::BEZIER, &r.glide);
                }
            }
        }

        bool settled(const SReorder& r, Time::steady_tp t) {
            if (!r.lift.done(t) || !r.prevScale.done(t))
                return false;
            for (int k = 0; k < r.n; ++k)
                if (!r.dx[k].done(t) || !r.dy[k].done(t))
                    return false;
            for (const auto& cb : r.boards)
                for (int k = 0; k < cb.n; ++k)
                    if (!cb.dx[k].done(t) || !cb.dy[k].done(t))
                        return false;
            for (const auto& gh : r.ghosts)
                if (!gh.dx.done(t) || !gh.dy.done(t))
                    return false;
            return true;
        }

        // The overview's cursor in the lowest override group (as announceOpen's arrow, IN-06): an
        // open hand over a tile, a closed one while it is dragged (Service.qml:2071). Set only on
        // a change; a new open (take()) sets the arrow again, so the remembered shape is per take.
        void setCursor(const char* shape) {
            auto& r = R();
            if (g->state == EState::CLOSED || (r.cursorTake == g->input.takes && r.cursorShape == shape))
                return;
            Pointer::Cursor::overrideController->setOverride(shape, Pointer::Cursor::CURSOR_OVERRIDE_UNKNOWN);
            r.cursorShape = shape;
            r.cursorTake  = g->input.takes;
        }

        // Back to no move. Only our state (callable inside a render stage).
        void end(const char* why) {
            auto& r = R();
            r.commitLater.reset();
            r.phase     = EPhase::IDLE;
            r.mon       = MONITOR_INVALID;
            r.from      = -1;
            r.to        = -1;
            r.moving    = -1;
            r.byKey     = false;
            r.pending   = false;
            r.committed = false;
            r.n         = 0;
            r.blockEnd  = 0;
            for (auto& ref : r.refs)
                ref.reset();
            resetGlides(r);
            r.lift       = SAnim::constant(1);
            r.prevMoving = -1;
            r.prevScale  = SAnim::constant(0);
            if (r.over != MONITOR_INVALID)
                damageAll(); // the far monitor's bar and dragged copy go
            r.over     = MONITOR_INVALID;
            r.overTo   = -1;
            r.overOk   = false;
            if (!r.boards.empty() || !r.ghosts.empty())
                damageAll(); // the other boards' glides and ghosts go
            r.boards.clear();
            r.ghosts.clear();
            r.cross    = false;
            r.crossMon = MONITOR_INVALID;
            r.crossTo  = -1;
            r.crossSnap.clear();
            tlog("reorder", "end why={}", why ? why : "?");
        }

        // The released (or cancelled) tile glides from where it is drawn into its place r.to, back
        // to its own zoom (QML: dragging false, the Translate and scale Behaviors).
        void settleDragged(SReorder& r, const SLayout& L, Time::steady_tp t) {
            const Vector2D off = r.pointer - r.press;
            const Vector2D d   = gridPos(L, r.to) - gridPos(L, r.from);
            r.dx[r.from]       = SAnim{.from = static_cast<float>(off.x), .to = static_cast<float>(d.x), .durMs = dur(kShiftMs), .start = t, .kind = ECurve::BEZIER, .bez = &r.glide};
            r.dy[r.from]       = SAnim{.from = static_cast<float>(off.y), .to = static_cast<float>(d.y), .durMs = dur(kShiftMs), .start = t, .kind = ECurve::BEZIER, .bez = &r.glide};
            r.lift.retarget(r.natural, t, dur(kLiftMs), ECurve::OUT_BACK);
            r.phase = EPhase::SETTLE;
        }

        // ------------------------------------------------------------ commit

        struct SStep {
            PHLWORKSPACE ws;
            WsNum        from = 0, to = 0;
        };

        // The renames for the pairs (old id -> new id, a permutation of their ids), only for the
        // workspaces that exist: a chain ending at a free id from its free end; a cycle through
        // one temporary id. temp: the temporary id used (0 if none).
        std::vector<SStep> planRenames(const std::vector<std::pair<WsNum, WsNum>>& pairs, const std::map<WsNum, PHLWORKSPACE>& exist, int block, WsNum& temp) {
            std::map<WsNum, WsNum> to, back;
            for (const auto& [a, b] : pairs) {
                to[a]   = b;
                back[b] = a;
            }
            std::vector<SStep> steps;
            std::set<WsNum>    done;
            const auto         has = [&](WsNum id) { return exist.contains(id); };
            for (const auto& [a, b] : pairs) { // chain ends: a exists, its target is free
                if (!has(a) || has(b) || done.contains(a))
                    continue;
                for (WsNum x = a; has(x) && !done.contains(x); x = back[x]) {
                    steps.push_back({exist.at(x), x, to[x]});
                    done.insert(x);
                }
            }
            temp = 0;
            for (const auto& [c, target] : pairs) { // cycles: every id on them exists
                if (!has(c) || done.contains(c))
                    continue;
                if (temp == 0) {
                    // The highest free id of the block that is none of the pairs', else one above all.
                    const auto free = [&](int64_t id) { return id > 0 && !to.contains(static_cast<WsNum>(id)) && !workspaceById(static_cast<WsNum>(id)); };
                    for (int64_t id = static_cast<int64_t>(block) * kSlots + kSlots; id > static_cast<int64_t>(block) * kSlots && !temp; --id)
                        if (free(id))
                            temp = static_cast<WsNum>(id);
                    if (!temp) {
                        int64_t top = 0;
                        for (const auto& ref : State::workspaceState()->workspaces())
                            if (const auto ws = ref.lock())
                                if (const auto n = ws->numberedID())
                                    top = std::max<int64_t>(top, *n);
                        for (const auto& [a, b] : pairs)
                            top = std::max<int64_t>(top, std::max<int64_t>(a, b));
                        temp = static_cast<WsNum>(top + 1);
                    }
                }
                steps.push_back({exist.at(c), c, temp});
                done.insert(c);
                for (WsNum x = back[c]; x != c; x = back[x]) {
                    steps.push_back({exist.at(x), x, to[x]});
                    done.insert(x);
                }
                steps.push_back({exist.at(c), temp, target});
            }
            return steps;
        }

        // Undo the done renames, last first. False if one of them failed too.
        bool rollBack(const std::vector<SStep>& steps, size_t done) {
            bool ok = true;
            for (size_t i = done; i-- > 0;) {
                const auto& s = steps[i];
                const auto  r = Config::Actions::changeWorkspaceID(s.ws, s.from);
                if (!r) {
                    ok = false;
                    logErr("reorder: rolling back {} -> {} failed: {}", s.to, s.from, r.error().message);
                }
            }
            ++R().rollbacks;
            return ok;
        }

        // The commit failed before or during the renames: everything is as it was; the tiles glide back.
        void failed(const std::string& why) {
            auto& r = R();
            ++r.failures;
            r.last = "fail";
            logErr("reorder of {} -> {} not done: {}", r.from, r.to, why);
            notifyOnce("reorder-failed", std::format("a tile could not be moved ({}); nothing changed", why));
            tlog("reorder", "commit mon={} from={} to={} result=fail why=\"{}\"", r.mon, r.from, r.to, why);
            const auto mon = monitorById(r.mon);
            if (!mon || r.phase != EPhase::SETTLE) {
                end("failed");
                return;
            }
            r.to = r.from; // back home
            retargetGlides(r, layoutOf(mon, r.n), Time::steadyNow());
            damageAll();
        }

        void remapSel(SSelection& s, const std::vector<std::pair<WsNum, WsNum>>& pairs, int lo, int hi, const SReorder& r) {
            if (s.monitor != r.mon)
                return;
            for (const auto& [a, b] : pairs)
                if (s.workspace == a) {
                    s.workspace = b;
                    break;
                }
            if (s.lastIndex >= lo && s.lastIndex <= hi)
                s.lastIndex = slotFor(s.lastIndex, r.from, r.to);
        }

        // ------------------------------------------------------------ across monitors

        bool usableMon(const PHLMONITOR& m) {
            return m && m->m_enabled && !m->m_isUnsafeFallback && !m->isMirror();
        }

        PHLMONITOR monitorAt(const Vector2D& global) {
            for (const auto& m : State::monitorState()->monitors())
                if (usableMon(m) && CBox{m->m_position, m->m_size}.containsPoint(global))
                    return m;
            return nullptr;
        }

        std::optional<WsNum> activeId(const PHLMONITOR& m) {
            if (m && m->m_activeWorkspace)
                if (const auto id = m->m_activeWorkspace->numberedID(); id && *id > 0)
                    return static_cast<WsNum>(*id);
            return std::nullopt;
        }

        // The own tile of board b of mon under global, else the nearest (by its centre).
        int nearestOwn(const PHLMONITOR& mon, const SBoard& b, const Vector2D& global) {
            const SLayout  L     = layoutOf(mon, b.n);
            const Vector2D local = global - mon->m_position;
            int            best  = 0;
            double         bestD = 1e18;
            for (int k = 0; k < b.blockEnd; ++k) {
                const CBox     t = tileBox(L, k);
                const Vector2D c{t.x + t.w / 2, t.y + t.h / 2};
                const double   d = t.containsPoint(local) ? -1 : (local - c).size();
                if (d < bestD) {
                    bestD = d;
                    best  = k;
                }
            }
            return best;
        }

        // The usable monitors in the list's order: by x, then y (as the arrows go).
        std::vector<PHLMONITOR> orderedMons() {
            std::vector<PHLMONITOR> ms;
            for (const auto& m : State::monitorState()->monitors())
                if (usableMon(m))
                    ms.push_back(m);
            std::ranges::sort(ms, [](const PHLMONITOR& a, const PHLMONITOR& b) {
                return a->m_position.x != b->m_position.x ? a->m_position.x < b->m_position.x : a->m_position.y < b->m_position.y;
            });
            return ms;
        }

        // The monitor next to mon in the list's order, or nullptr.
        PHLMONITOR neighbourMon(const PHLMONITOR& mon, int dir) {
            const auto ms = orderedMons();
            for (size_t i = 0; i < ms.size(); ++i)
                if (ms[i] == mon) {
                    const auto k = static_cast<int64_t>(i) + dir;
                    return k >= 0 && k < static_cast<int64_t>(ms.size()) ? ms[static_cast<size_t>(k)] : nullptr;
                }
            return nullptr;
        }

        // A move across monitors, as a reorder of every monitor's own tiles in one list.
        struct SCrossMove {
            int m0 = 0, k0 = 0, m1 = 0, k1 = 0; // from place k0 of board m0 to place k1 of board m1
        };
        struct SCrossPlan {
            std::vector<PHLMONITOR> mons;   // from the move's own monitor to the far one, in the list's order
            std::vector<SBoard>     boards; // theirs, now
            int                     src = -1, dst = -1, i = -1, j = -1;
            std::vector<SCrossMove> moves; // every tile whose place changes, the dragged one first
            const char*             why = nullptr;
        };

        // Tile r.from of the move's board to place j of far's own tiles: every tile between the two
        // places steps one place towards where it came from, across the boards between too. False
        // (P.why) if it is refused.
        bool planCross(const SReorder& r, const PHLMONITOR& far, int j, SCrossPlan& P) {
            P              = SCrossPlan{};
            const auto all = orderedMons();
            int        ia = -1, ib = -1;
            for (size_t k = 0; k < all.size(); ++k) {
                if (all[k]->m_id == r.mon)
                    ia = static_cast<int>(k);
                if (far && all[k] == far)
                    ib = static_cast<int>(k);
            }
            if (ia < 0 || ib < 0 || ia == ib) {
                P.why = "no_monitor";
                return false;
            }
            const int lo = std::min(ia, ib), hi = std::max(ia, ib);
            P.boards.resize(static_cast<size_t>(hi - lo + 1));
            for (int m = lo; m <= hi; ++m) {
                P.mons.push_back(all[static_cast<size_t>(m)]);
                buildBoard(P.mons.back(), P.boards[static_cast<size_t>(m - lo)]);
            }
            P.src            = ia - lo;
            P.dst            = ib - lo;
            P.i              = r.from;
            P.j              = j;
            const SBoard& bB = P.boards[static_cast<size_t>(P.dst)];
            const auto    wsX = r.from >= 0 && r.from < kMaxTiles ? r.refs[r.from].lock() : nullptr;
            if (r.from < 0 || r.from >= r.blockEnd)
                P.why = "guest";
            else if (!wsX)
                P.why = "placeholder"; // nothing there to move
            else if (wsX->getWindowCount() == 0)
                P.why = "empty"; // Hyprland drops an empty workspace once it is not shown: nothing would arrive
            else if (bB.blockEnd <= 0 || j < 0 || j >= bB.blockEnd)
                P.why = "no_place";
            if (P.why)
                return false;
            std::vector<std::pair<int, int>> list; // (board, place) of every own tile, in order
            int                              a = -1, t = -1;
            for (int m = 0; m < static_cast<int>(P.mons.size()); ++m)
                for (int k = 0; k < P.boards[static_cast<size_t>(m)].blockEnd; ++k) {
                    if (m == P.src && k == P.i)
                        a = static_cast<int>(list.size());
                    if (m == P.dst && k == j)
                        t = static_cast<int>(list.size());
                    list.emplace_back(m, k);
                }
            if (a < 0 || t < 0) {
                P.why = "no_place";
                return false;
            }
            const auto at = [&](int p) { return list[static_cast<size_t>(p)]; };
            P.moves.push_back({at(a).first, at(a).second, at(t).first, at(t).second});
            if (a < t)
                for (int p = a + 1; p <= t; ++p)
                    P.moves.push_back({at(p).first, at(p).second, at(p - 1).first, at(p - 1).second});
            else
                for (int p = t; p < a; ++p)
                    P.moves.push_back({at(p).first, at(p).second, at(p + 1).first, at(p + 1).second});
            const auto merged = mergedIds();
            for (int p = std::min(a, t); p <= std::max(a, t) && !P.why; ++p)
                if (merged.contains(P.boards[static_cast<size_t>(at(p).first)].tiles[at(p).second].id))
                    P.why = "merged";
            return !P.why;
        }

        void snapshotCross(SReorder& r, const SCrossPlan& P) {
            r.crossSnap.clear();
            for (size_t m = 0; m < P.mons.size(); ++m) {
                std::vector<std::pair<WsNum, PHLWORKSPACEREF>> tiles;
                for (int k = 0; k < P.boards[m].n; ++k)
                    tiles.emplace_back(P.boards[m].tiles[k].id, P.boards[m].tiles[k].ws);
                r.crossSnap.emplace_back(P.mons[m]->m_id, std::move(tiles));
            }
        }

        bool sameCross(const SReorder& r, const SCrossPlan& P) {
            if (r.crossSnap.size() != P.mons.size())
                return false;
            for (size_t m = 0; m < P.mons.size(); ++m) {
                const auto& [id, tiles] = r.crossSnap[m];
                if (id != P.mons[m]->m_id || static_cast<int>(tiles.size()) != P.boards[m].n)
                    return false;
                for (int k = 0; k < P.boards[m].n; ++k)
                    if (tiles[static_cast<size_t>(k)].first != P.boards[m].tiles[k].id || !(tiles[static_cast<size_t>(k)].second == P.boards[m].tiles[k].ws))
                        return false;
            }
            return true;
        }

        // Hyprland lays a hidden workspace's windows out again only when it is shown: after a move
        // to another monitor they keep the old monitor's coordinates, and its tile would draw them
        // off the tile. The work area (global coordinates) and the layout, now.
        void relayout(const PHLWORKSPACE& ws) {
            if (!ws)
                return;
            if (const auto sp = ws->space()) {
                sp->recheckWorkArea();
                sp->recalculate();
            }
        }

        // The offset that takes the tile at place k of mon's board (n tiles) just past the edge
        // towards the monitors after it in the list (dir 1) or before it (dir -1).
        Vector2D edgeOffset(const PHLMONITOR& mon, int n, int k, int dir) {
            const CBox       b   = tileBox(layoutOf(mon, n), k);
            constexpr double pad = 60; // past its shadow
            return dir > 0 ? Vector2D{mon->m_size.x - b.x + pad, 0.0} : Vector2D{-(b.x + b.w + pad), 0.0};
        }

        void glideTo(SReorder& r, SAnim& ax, SAnim& ay, const Vector2D& d, Time::steady_tp t) {
            if (ax.to != static_cast<float>(d.x) || ay.to != static_cast<float>(d.y)) {
                ax.retarget(static_cast<float>(d.x), t, dur(kCrossMs), ECurve::BEZIER, &r.glide);
                ay.retarget(static_cast<float>(d.y), t, dur(kCrossMs), ECurve::BEZIER, &r.glide);
            }
        }

        SAnim glideFrom(SReorder& r, float from, Time::steady_tp t) {
            if (std::abs(from) < 0.5F)
                return SAnim::constant(0);
            return SAnim{.from = from, .to = 0, .durMs = dur(kCrossMs), .start = t, .kind = ECurve::BEZIER, .bez = &r.glide};
        }

        // The glides of another board of the move (made when first needed; its tiles' ids now).
        SReorder::SCrossBoard& crossBoard(SReorder& r, const PHLMONITOR& mon, const SBoard& b) {
            for (auto& cb : r.boards)
                if (cb.mon == mon->m_id) {
                    bool same = cb.n == b.n;
                    for (int k = 0; k < b.n && same; ++k)
                        same = cb.ids[k] == b.tiles[k].id;
                    if (!same) {
                        cb.n = b.n;
                        for (int k = 0; k < kMaxTiles; ++k) {
                            cb.ids[k] = k < b.n ? b.tiles[k].id : 0;
                            cb.dx[k]  = SAnim::constant(0);
                            cb.dy[k]  = SAnim::constant(0);
                        }
                    }
                    return cb;
                }
            auto& cb = r.boards.emplace_back();
            cb.mon   = mon->m_id;
            cb.n     = b.n;
            for (int k = 0; k < kMaxTiles; ++k) {
                cb.ids[k] = k < b.n ? b.tiles[k].id : 0;
                cb.dx[k]  = SAnim::constant(0);
                cb.dy[k]  = SAnim::constant(0);
            }
            return cb;
        }

        // Every board towards plan P (nullptr: everything home): the move's own board in r.dx/r.dy,
        // the others in r.boards; a tile that changes boards slides off its board by the edge
        // towards its new monitor, and a ghost of it onto its new place from the facing edge.
        void retargetCross(SReorder& r, const SCrossPlan* P, Time::steady_tp t) {
            std::map<std::pair<MONITORID, int>, Vector2D> to;
            struct SIn {
                MONITORID       mon;
                WsNum           id;
                PHLWORKSPACEREF ws;
                int             at;
                Vector2D        edge;
            };
            std::vector<SIn> in;
            if (P) {
                for (size_t m = 0; m < P->mons.size(); ++m)
                    if (static_cast<int>(m) != P->src)
                        crossBoard(r, P->mons[m], P->boards[m]);
                for (size_t q = 1; q < P->moves.size(); ++q) { // the dragged tile (0) is under the pointer
                    const auto&   mv = P->moves[q];
                    const auto&   m0 = P->mons[static_cast<size_t>(mv.m0)];
                    const SBoard& b0 = P->boards[static_cast<size_t>(mv.m0)];
                    if (mv.m0 == mv.m1) {
                        const SLayout L        = layoutOf(m0, b0.n);
                        to[{m0->m_id, mv.k0}] = gridPos(L, mv.k1) - gridPos(L, mv.k0);
                        continue;
                    }
                    const auto&   m1  = P->mons[static_cast<size_t>(mv.m1)];
                    const SBoard& b1  = P->boards[static_cast<size_t>(mv.m1)];
                    const int     dir = mv.m1 > mv.m0 ? 1 : -1;
                    to[{m0->m_id, mv.k0}] = edgeOffset(m0, b0.n, mv.k0, dir);
                    in.push_back({m1->m_id, b0.tiles[mv.k0].id, b0.tiles[mv.k0].ws, mv.k1, edgeOffset(m1, b1.n, mv.k1, -dir)});
                }
            }
            const auto target = [&](MONITORID m, int k) {
                const auto it = to.find({m, k});
                return it == to.end() ? Vector2D{} : it->second;
            };
            for (int k = 0; k < r.n; ++k)
                if (!(r.phase == EPhase::DRAG && k == r.moving))
                    glideTo(r, r.dx[k], r.dy[k], target(r.mon, k), t);
            for (auto& cb : r.boards)
                for (int k = 0; k < cb.n; ++k)
                    glideTo(r, cb.dx[k], cb.dy[k], target(cb.mon, k), t);
            for (auto& gh : r.ghosts) {
                const bool want = std::ranges::any_of(in, [&](const SIn& i) { return i.mon == gh.mon && i.id == gh.id && i.at == gh.at; });
                gh.leaving      = !want;
                glideTo(r, gh.dx, gh.dy, want ? Vector2D{} : gh.edge, t);
            }
            for (const auto& i : in) {
                if (std::ranges::any_of(r.ghosts, [&](const SReorder::SGhost& gh) { return i.mon == gh.mon && i.id == gh.id && i.at == gh.at; }))
                    continue;
                SReorder::SGhost gh;
                gh.mon  = i.mon;
                gh.id   = i.id;
                gh.ws   = i.ws;
                gh.at   = i.at;
                gh.edge = i.edge;
                gh.dx   = SAnim::constant(static_cast<float>(i.edge.x));
                gh.dy   = SAnim::constant(static_cast<float>(i.edge.y));
                glideTo(r, gh.dx, gh.dy, Vector2D{0, 0}, t);
                r.ghosts.push_back(std::move(gh));
            }
        }

        // The ghosts on mon's board, styled as its plain tile at their place.
        void addGhosts(const PHLMONITOR& mon, SMonFrame& f, Time::steady_tp t) {
            auto&         r = R();
            auto&         p = f.plan;
            const SLayout L = p.layout;
            if (L.tileW <= 0)
                return;
            for (const auto& gh : r.ghosts) {
                if (gh.mon != mon->m_id)
                    continue;
                STilePlan tp;
                tp.shadowA = 0.45F;
                for (const auto& o : p.order)
                    if (o.index == gh.at) {
                        tp = o;
                        break;
                    }
                tp.ws            = gh.ws;
                tp.id            = gh.id;
                tp.index         = -1;
                tp.big           = false;
                tp.active        = false;
                tp.selected      = false;
                tp.liveWallpaper = false;
                tp.frameA        = 0;
                tp.liveWallDim   = 0;
                tp.grey          = 0;
                tp.blurW         = 0;
                tp.e             = 0;
                tp.z             = 1;
                tp.wallA         = 0.9F;
                tp.radius        = p.R;
                const CBox b     = tileBox(L, gh.at);
                tp.box           = CBox{b.x + gh.dx.value(t), b.y + gh.dy.value(t), b.w, b.h};
                p.order.push_back(tp);
            }
        }

        void crossFailed(const std::string& why) {
            auto& r = R();
            ++r.failures;
            r.last = "cross_fail";
            logErr("move of a tile to another monitor not done: {}", why);
            notifyOnce("cross-failed", std::format("a tile could not be moved to the other monitor ({}); nothing changed", why));
            tlog("reorder", "cross mon={} from={} to_mon={} to={} result=fail why=\"{}\"", r.mon, r.from, r.crossMon, r.crossTo, why);
            end("cross failed");
            damageAll();
        }

        // The move across monitors (a tracked doLater, as runCommit). Every step is checked first
        // and undone, last first, if a later one fails; the wallpapers' JSON first, as a reorder.
        void runCross() {
            auto&      r    = R();
            const auto t0   = Time::steadyNow();
            const auto monA = monitorById(r.mon), monB = monitorById(r.crossMon);
            if (r.phase != EPhase::SETTLE || g->state != EState::OPEN || locked() || !monA || !monB || monA == monB) {
                end("cross without a move");
                return;
            }
            SBoard bA;
            buildBoard(monA, bA);
            SCrossPlan P;
            const bool planned = planCross(r, monB, r.crossTo, P);
            if (!sameBoard(r, bA) || !sameCross(r, P)) {
                crossFailed("the board changed");
                return;
            }
            if (!planned) {
                crossFailed(P.why ? P.why : "refused");
                return;
            }
            const int  src = P.src, dst = P.dst, i = P.i;
            const auto nM  = P.mons.size();
            const auto idAt = [&](int m, int k) { return P.boards[static_cast<size_t>(m)].tiles[k].id; };
            const auto wsAt = [&](int m, int k) { return P.boards[static_cast<size_t>(m)].tiles[k].ws.lock(); };
            const auto monAt = [&](int m) { return P.mons[static_cast<size_t>(m)]; };
            const WsNum X = r.ids[i], newX = idAt(dst, P.j);

            // The renames: every tile on the way takes the id of its new place (placeholders too,
            // for the wallpapers), labelled with its new monitor when it changes boards.
            struct SMover {
                PHLWORKSPACE ws;
                WsNum        from = 0, to = 0, temp = 0;
                int          m0 = 0, m1 = 0;
            };
            std::vector<std::pair<WsNum, WsNum>> all;
            std::map<WsNum, std::string>         labels;
            std::vector<SMover>                  movers, vacate;
            for (const auto& mv : P.moves) {
                const WsNum a = idAt(mv.m0, mv.k0), b = idAt(mv.m1, mv.k1);
                all.emplace_back(a, b);
                if (mv.m0 != mv.m1) {
                    // The label Background.qml writes: the monitor's model (Quickshell's screen.model).
                    const auto& m = monAt(mv.m1);
                    labels[b]     = m->m_output && !m->m_output->model.empty() ? m->m_output->model : m->m_name;
                }
                if (const auto ws = wsAt(mv.m0, mv.k0)) {
                    // A shown empty workspace that changes boards is a placeholder there: it stays,
                    // out of the way under a temporary id, and takes its id back if nothing came.
                    if (mv.m0 != mv.m1 && ws->getWindowCount() == 0 && monAt(mv.m0)->m_activeWorkspace == ws)
                        vacate.push_back({ws, a, a, 0, mv.m0, mv.m0});
                    else
                        movers.push_back({ws, a, b, 0, mv.m0, mv.m1});
                }
            }

            // Where every tile is drawn now (grid place plus glide), for the glides after the commit.
            const auto           tNow = Time::steadyNow();
            std::vector<SLayout> Lo;
            for (size_t m = 0; m < nM; ++m)
                Lo.push_back(layoutOf(P.mons[m], P.boards[m].n));
            std::vector<std::array<Vector2D, kMaxTiles>> drawn(nM);
            for (size_t m = 0; m < nM; ++m)
                for (int k = 0; k < P.boards[m].n && k < kMaxTiles; ++k) {
                    if (static_cast<int>(m) == src)
                        drawn[m][k] = {r.dx[k].value(tNow), r.dy[k].value(tNow)};
                    else
                        for (const auto& cb : r.boards)
                            if (cb.mon == P.mons[m]->m_id && k < cb.n && cb.ids[k] == P.boards[m].tiles[k].id)
                                drawn[m][k] = {cb.dx[k].value(tNow), cb.dy[k].value(tNow)};
                }
            const auto ghostOff = [&](MONITORID mon, WsNum id, int at) -> std::optional<Vector2D> {
                for (const auto& gh : r.ghosts)
                    if (gh.mon == mon && gh.id == id && gh.at == at && !gh.leaving)
                        return Vector2D{gh.dx.value(tNow), gh.dy.value(tNow)};
                return std::nullopt;
            };
            const bool     byKey  = r.byKey;
            const float    zDrop  = r.lift.value(tNow);
            const Vector2D dropAt = r.pointer - monB->m_position - Vector2D{r.grab.x * Lo[static_cast<size_t>(dst)].tileW * zDrop, r.grab.y * Lo[static_cast<size_t>(dst)].tileH * zDrop};

            // 1. The wallpapers: each entry goes with its tile, labelled with its new monitor.
            const std::string path = backgroundsPath();
            std::string       oldText, jsonErr;
            bool              wrote = false;
            if (readSmallFile(path, oldText)) {
                if (const auto next = remapBackgroundsJson(oldText, all, jsonErr, labels)) {
                    if (!replaceUserFile(path, *next, jsonErr)) {
                        crossFailed("workspace-backgrounds.json: " + jsonErr);
                        return;
                    }
                    wrote = true;
                } else if (!jsonErr.empty())
                    logOnce("reorder-json", std::format("{} is not as expected ({}); the wallpapers do not follow the move", path, jsonErr));
            }

            std::vector<std::optional<WsNum>> activeBefore;
            for (size_t m = 0; m < nM; ++m)
                activeBefore.push_back(activeId(P.mons[m]));
            std::vector<std::function<bool()>> undo;
            size_t                             steps = 0;
            const auto                         fail  = [&](const std::string& why) {
                bool back = true;
                for (size_t k = undo.size(); k-- > 0;)
                    back = undo[k]() && back;
                ++r.rollbacks;
                std::string err;
                if (wrote && !replaceUserFile(path, oldText, err))
                    logErr("reorder: restoring {} failed: {}", path, err);
                if (wrote)
                    g->assets.remapWorkspaces({});
                crossFailed(why + (back ? "" : "; the rollback failed too"));
            };
            const auto rename = [&](const PHLWORKSPACE& ws, WsNum from, WsNum to, const PHLMONITOR& on) -> std::string {
                if (!ws || ws->m_monitor.get() != on.get() || ws->numberedID() != std::optional<WsNum>{from})
                    return std::format("workspace {} is not where it was", from);
                if (workspaceById(to))
                    return std::format("id {} is taken", to);
                if (const int64_t fs = g->opt.debugReorderFailStep.get(); fs > 0 && static_cast<int64_t>(steps) + 1 == fs)
                    return std::format("debug_reorder_fail_step={}", fs);
                if (const auto res = Config::Actions::changeWorkspaceID(ws, to); !res)
                    return std::format("changeWorkspaceID({}, {}): {}", from, to, res.error().message);
                ++steps;
                undo.push_back([ws, from] { return static_cast<bool>(Config::Actions::changeWorkspaceID(ws, from)); });
                return {};
            };
            const auto leaves = [&](const PHLWORKSPACE& ws) {
                return std::ranges::any_of(movers, [&](const SMover& mv) { return mv.ws == ws && mv.m0 != mv.m1; });
            };
            WsNum top = 0;
            for (const auto& ref : State::workspaceState()->workspaces())
                if (const auto ws = ref.lock())
                    if (const auto n = ws->numberedID())
                        top = std::max<WsNum>(top, static_cast<WsNum>(std::max<int64_t>(0, *n)));
            for (const auto& [a, b] : all)
                top = std::max(top, std::max(a, b));

            // 2. A monitor whose shown workspace changes boards shows another of its own first, the
            //    nearest one that stays (else a new empty one): a workspace moved away while shown
            //    makes Hyprland create a stray one in its place.
            std::vector<int> shownLeft(nM, -1); // the board place of a shown workspace that leaves
            const auto       placeOf = [&](size_t m, const PHLWORKSPACE& ws) {
                for (int k = 0; k < P.boards[m].n; ++k)
                    if (P.boards[m].tiles[k].ws.lock() == ws)
                        return k;
                return -1;
            };
            for (const auto& v : vacate)
                shownLeft[static_cast<size_t>(v.m0)] = placeOf(static_cast<size_t>(v.m0), v.ws);
            for (size_t m = 0; m < nM; ++m) {
                const auto& mon   = P.mons[m];
                const auto  shown = mon->m_activeWorkspace;
                if (!shown || !leaves(shown))
                    continue;
                const SBoard& b    = P.boards[m];
                const int     from = placeOf(m, shown);
                shownLeft[m]       = from;
                PHLWORKSPACE next;
                for (int d = 1; d < b.blockEnd && !next; ++d)
                    for (const int k : {from - d, from + d})
                        if (!next && k >= 0 && k < b.blockEnd)
                            if (const auto ws = b.tiles[k].ws.lock(); ws && ws->m_monitor.get() == mon.get() && !leaves(ws))
                                next = ws;
                if (!next) {
                    WsNum nid = 0;
                    if (b.blockEnd > 0) {
                        const int64_t block = (static_cast<int64_t>(b.tiles[0].id) - 1) / kSlots;
                        for (int64_t id = block * kSlots + 1; id <= block * kSlots + kSlots && !nid; ++id)
                            if (!workspaceById(static_cast<WsNum>(id)) && std::ranges::none_of(all, [&](const auto& pr) { return pr.second == static_cast<WsNum>(id); }))
                                nid = static_cast<WsNum>(id);
                    }
                    if (!nid)
                        nid = ++top;
                    next = State::workspaceState()->createNumbered(Workspace::SWorkspaceNumberedID(nid), mon);
                }
                if (!next) {
                    fail("nothing else to show on its monitor");
                    return;
                }
                mon->changeWorkspace(next, false, true, false);
                if (mon->m_activeWorkspace != next) {
                    fail("a monitor could not show another workspace");
                    return;
                }
                undo.push_back([mon, shown] {
                    mon->changeWorkspace(shown, false, true, false);
                    return mon->m_activeWorkspace == shown;
                });
            }

            // 3. Every workspace that moves (or is vacated) out of the way under a temporary id.
            for (auto& v : vacate) {
                v.temp = ++top;
                if (const auto why = rename(v.ws, v.from, v.temp, monAt(v.m0)); !why.empty()) {
                    fail(why);
                    return;
                }
            }
            for (auto& mv : movers) {
                mv.temp = ++top;
                if (const auto why = rename(mv.ws, mv.from, mv.temp, monAt(mv.m0)); !why.empty()) {
                    fail(why);
                    return;
                }
            }
            // 4. The ones that change boards onto their new monitor (hidden: its view stays).
            for (const auto& mv : movers) {
                if (mv.m0 == mv.m1)
                    continue;
                const auto on = monAt(mv.m1), off = monAt(mv.m0);
                const auto shown = on->m_activeWorkspace;
                if (const auto res = Config::Actions::moveToMonitor(mv.ws, on); !res || mv.ws->m_monitor.get() != on.get()) {
                    fail(std::format("moveToMonitor({}, {}){}", mv.from, on->m_name, res ? "" : ": " + res.error().message));
                    return;
                }
                relayout(mv.ws);
                undo.push_back([ws = mv.ws, off] {
                    const bool ok = Config::Actions::moveToMonitor(ws, off) && ws->m_monitor.get() == off.get();
                    relayout(ws);
                    return ok;
                });
                if (shown && on->m_activeWorkspace != shown) {
                    on->changeWorkspace(shown, false, true, false);
                    if (on->m_activeWorkspace != shown) {
                        fail("a monitor's view changed");
                        return;
                    }
                }
            }
            // 5. Each takes the id of its new place.
            for (const auto& mv : movers)
                if (const auto why = rename(mv.ws, mv.temp, mv.to, monAt(mv.m1)); !why.empty()) {
                    fail(why);
                    return;
                }
            for (const auto& v : vacate) // nothing came to its place: its id back
                if (!workspaceById(v.from))
                    if (const auto why = rename(v.ws, v.temp, v.from, monAt(v.m0)); !why.empty()) {
                        fail(why);
                        return;
                    }
            // 6. A monitor whose shown workspace left shows the one now in its place, if any (a
            //    vacated empty one is dropped by Hyprland once hidden).
            for (size_t m = 0; m < nM; ++m) {
                if (shownLeft[m] < 0)
                    continue;
                const auto& mon = P.mons[m];
                if (const auto ws = workspaceById(P.boards[m].tiles[shownLeft[m]].id); ws && ws->m_monitor.get() == mon.get() && mon->m_activeWorkspace != ws)
                    mon->changeWorkspace(ws, false, true, false);
            }

            // 7. Our own id-keyed state follows.
            g->assets.remapWorkspaces(all);
            {
                std::map<std::pair<MONITORID, WsNum>, std::pair<MONITORID, WsNum>> moved;
                for (const auto& mv : P.moves)
                    moved[{monAt(mv.m0)->m_id, idAt(mv.m0, mv.k0)}] = {monAt(mv.m1)->m_id, idAt(mv.m1, mv.k1)};
                std::map<std::pair<MONITORID, WsNum>, SAnim> zoom;
                for (auto& [key, a] : g->tileZoom) {
                    const auto it = moved.find(key);
                    zoom.insert_or_assign(it == moved.end() ? key : it->second, a);
                }
                g->tileZoom = std::move(zoom);
            }
            int         coverMs = 0;
            std::string views;
            for (size_t m = 0; m < nM; ++m) {
                const auto& mon   = P.mons[m];
                const auto  after = activeId(mon);
                if (after)
                    g->big[mon->m_id] = *after;
                views += std::format(" active_{}={}->{}", mon->m_id, activeBefore[m] ? static_cast<int64_t>(*activeBefore[m]) : -1, after ? static_cast<int64_t>(*after) : -1);
                if (after && after != activeBefore[m]) {
                    // bfcavaco.background slides on the id change: the texture from now on, a close waits.
                    g->switched.insert(mon->m_id);
                    coverMs      = actions::wsAnimMs() + kCoverExtraMs;
                    r.coverUntil = t0 + std::chrono::milliseconds(coverMs);
                    g->assets.wantFull(mon, *after, /*now=*/false, /*hold=*/true);
                }
            }
            ++r.crosses;
            r.renames += steps;
            r.last = std::format("cross_ok_steps={}", steps);
            tlog("reorder", "cross mon={} from={} ws={} to_mon={} to={} new_ws={} pairs={} movers={} steps={} json={}{} cover_ms={} us={:.0f} result=ok", monA->m_id, i, X, monB->m_id,
                 P.j, newX, all.size(), movers.size(), steps, wrote ? 1 : 0, views, coverMs, msBetween(t0, Time::steadyNow()) * 1000.F);
            end("cross");

            // 8. The tiles glide from where they were drawn into their new places, on every board
            //    (a settle, as after a reorder's commit); one that changed boards from its ghost
            //    (else from the edge facing its old monitor), with a ghost leaving its old board
            //    unless it is past the edge already; a dropped tile from where it was let go.
            std::vector<SBoard>  nb(nM);
            std::vector<SLayout> Ln;
            for (size_t m = 0; m < nM; ++m) {
                buildBoard(P.mons[m], nb[m]);
                Ln.push_back(layoutOf(P.mons[m], nb[m].n));
            }
            const auto indexOf = [&](int m, WsNum id) {
                for (int k = 0; k < nb[static_cast<size_t>(m)].n; ++k)
                    if (nb[static_cast<size_t>(m)].tiles[k].id == id)
                        return k;
                return -1;
            };
            std::vector<std::array<Vector2D, kMaxTiles>> start(nM);
            std::vector<std::array<bool, kMaxTiles>>     moved(nM);
            for (auto& a : moved)
                a.fill(false);
            for (const auto& mv : P.moves)
                moved[static_cast<size_t>(mv.m0)][mv.k0] = true;
            for (size_t m = 0; m < nM; ++m) // the tiles that stay where they are
                for (int k = 0; k < P.boards[m].n && k < kMaxTiles; ++k)
                    if (!moved[m][k])
                        if (const int nk = indexOf(static_cast<int>(m), P.boards[m].tiles[k].id); nk >= 0)
                            start[m][nk] = gridPos(Lo[m], k) + drawn[m][k] - gridPos(Ln[m], nk);
            std::vector<SReorder::SGhost> ghosts;
            for (size_t q = 0; q < P.moves.size(); ++q) {
                const auto& mv = P.moves[q];
                const auto  m0 = static_cast<size_t>(mv.m0), m1 = static_cast<size_t>(mv.m1);
                const WsNum nid = idAt(mv.m1, mv.k1);
                const int   nk  = indexOf(mv.m1, nid);
                Vector2D    from;
                const Vector2D place = nk >= 0 ? gridPos(Ln[m1], nk) : gridPos(Lo[m1], mv.k1);
                if (q == 0 && !byKey)
                    from = dropAt - place;
                else if (mv.m0 == mv.m1)
                    from = gridPos(Lo[m0], mv.k0) + drawn[m0][mv.k0] - place;
                else {
                    const int dir = mv.m1 > mv.m0 ? 1 : -1;
                    if (const auto go = ghostOff(P.mons[m1]->m_id, idAt(mv.m0, mv.k0), mv.k1))
                        from = gridPos(Lo[m1], mv.k1) + *go - place;
                    else
                        from = gridPos(Lo[m1], mv.k1) + edgeOffset(P.mons[m1], P.boards[m1].n, mv.k1, -dir) - place;
                    const Vector2D now  = drawn[m0][mv.k0];
                    const Vector2D edge = edgeOffset(P.mons[m0], P.boards[m0].n, mv.k0, dir);
                    if ((now - edge).size() > 1) {
                        SReorder::SGhost gh;
                        gh.mon     = P.mons[m0]->m_id;
                        gh.id      = nid;
                        gh.ws      = P.boards[m0].tiles[mv.k0].ws;
                        gh.at      = mv.k0;
                        gh.edge    = edge;
                        gh.leaving = true;
                        gh.dx      = SAnim::constant(static_cast<float>(now.x));
                        gh.dy      = SAnim::constant(static_cast<float>(now.y));
                        glideTo(r, gh.dx, gh.dy, edge, tNow);
                        ghosts.push_back(std::move(gh));
                    }
                }
                if (nk >= 0 && nk < kMaxTiles)
                    start[m1][nk] = from;
            }
            snapshot(r, nb[static_cast<size_t>(src)]);
            for (int k = 0; k < nb[static_cast<size_t>(src)].n && k < kMaxTiles; ++k) {
                r.dx[k] = glideFrom(r, static_cast<float>(start[static_cast<size_t>(src)][k].x), tNow);
                r.dy[k] = glideFrom(r, static_cast<float>(start[static_cast<size_t>(src)][k].y), tNow);
            }
            for (size_t m = 0; m < nM; ++m) {
                if (static_cast<int>(m) == src)
                    continue;
                auto& cb = crossBoard(r, P.mons[m], nb[m]);
                for (int k = 0; k < nb[m].n && k < kMaxTiles; ++k) {
                    cb.dx[k] = glideFrom(r, static_cast<float>(start[m][k].x), tNow);
                    cb.dy[k] = glideFrom(r, static_cast<float>(start[m][k].y), tNow);
                }
            }
            r.ghosts    = std::move(ghosts);
            r.mon       = monA->m_id;
            r.phase     = EPhase::SETTLE;
            r.committed = true;
            r.byKey     = true; // no lift: every tile at its own zoom
            r.from = r.to = r.moving = -1;
            // The moved tile is the selection, on its new board.
            select(SSelection{.monitor = monB->m_id, .workspace = newX, .lastIndex = std::max(0, indexOf(dst, newX)), .shown = true}, Time::steadyNow());
            reconcileZoom(Time::steadyNow());
            damageAll();
        }

        void runCommit() {
            auto& r = R();
            r.commitLater.reset();
            if (!r.pending)
                return;
            r.pending = false;
            if (r.cross) {
                runCross();
                return;
            }
            const auto t0  = Time::steadyNow();
            const auto mon = monitorById(r.mon);
            if (r.phase != EPhase::SETTLE || g->state != EState::OPEN || locked() || !mon) {
                end("commit without a move");
                return;
            }
            SBoard b;
            buildBoard(mon, b);
            if (!sameBoard(r, b)) {
                failed("the board changed");
                return;
            }
            const int lo = std::min(r.from, r.to), hi = std::max(r.from, r.to);
            std::vector<std::pair<WsNum, WsNum>> pairs; // old id -> new id (Service.qml applyOrder)
            std::map<WsNum, PHLWORKSPACE>        exist;
            for (int k = lo; k <= hi; ++k) {
                pairs.emplace_back(r.ids[k], r.ids[slotFor(k, r.from, r.to)]);
                if (const auto ws = r.refs[k].lock())
                    exist[r.ids[k]] = ws;
            }
            WsNum      temp  = 0;
            const auto steps = planRenames(pairs, exist, static_cast<int>((static_cast<int64_t>(r.ids[0]) - 1) / kSlots), temp);

            // 1. The wallpapers first (QML rewrites them too): a crash between the two leaves
            //    wallpapers moved, never workspaces moved without them.
            const std::string path = backgroundsPath();
            std::string       oldText, jsonErr;
            bool              wrote = false;
            if (readSmallFile(path, oldText)) {
                if (const auto next = remapBackgroundsJson(oldText, pairs, jsonErr)) {
                    if (!replaceUserFile(path, *next, jsonErr)) {
                        failed("workspace-backgrounds.json: " + jsonErr);
                        return;
                    }
                    wrote = true;
                } else if (!jsonErr.empty())
                    logOnce("reorder-json", std::format("{} is not as expected ({}); the wallpapers do not follow the reorder", path, jsonErr));
            }
            const auto restoreJson = [&] {
                std::string err;
                if (wrote && !replaceUserFile(path, oldText, err))
                    logErr("reorder: restoring {} failed: {}", path, err);
                if (wrote)
                    g->assets.remapWorkspaces({}); // a read of the rewritten file may be on its way
            };

            // 2. The renames, each checked first.
            const auto tJson = Time::steadyNow();
            const auto activeBefore = mon->m_activeWorkspace ? mon->m_activeWorkspace->numberedID() : std::nullopt;
            const int64_t failStep  = g->opt.debugReorderFailStep.get();
            size_t        done      = 0;
            for (; done < steps.size(); ++done) {
                const auto& s = steps[done];
                std::string why;
                if (!s.ws || s.ws->m_monitor.get() != mon.get() || s.ws->numberedID() != std::optional<WsNum>{s.from})
                    why = std::format("workspace {} is not where it was", s.from);
                else if (workspaceById(s.to))
                    why = std::format("id {} is taken", s.to);
                else if (failStep > 0 && static_cast<int64_t>(done) + 1 == failStep)
                    why = std::format("debug_reorder_fail_step={}", failStep);
                else if (const auto res = Config::Actions::changeWorkspaceID(s.ws, s.to); !res)
                    why = std::format("changeWorkspaceID({}, {}): {}", s.from, s.to, res.error().message);
                if (!why.empty()) {
                    const bool back = rollBack(steps, done);
                    restoreJson();
                    failed(why + (back ? "" : "; the rollback failed too"));
                    return;
                }
            }

            const auto tRen = Time::steadyNow();
            // 3. Our own id-keyed state follows the workspaces (§9.6).
            remapSel(g->sel, pairs, lo, hi, r);
            {
                // The per-tile zoom timelines (Round A) are keyed by id: each follows its tile, so
                // a tile still zooming or shrinking back goes on from where it is. Rebuilt at
                // once, the pairs being a permutation of the moved ids.
                std::map<std::pair<MONITORID, WsNum>, SAnim> zoom;
                for (auto& [key, a] : g->tileZoom) {
                    auto k = key;
                    if (k.first == r.mon)
                        for (const auto& [from, to] : pairs)
                            if (k.second == from) {
                                k.second = to;
                                break;
                            }
                    zoom.emplace(k, a);
                }
                g->tileZoom = std::move(zoom);
            }
            if (const auto it = g->big.find(r.mon); it != g->big.end())
                for (const auto& [a, bb] : pairs)
                    if (it->second == a) {
                        it->second = bb;
                        break;
                    }
            g->assets.remapWorkspaces(pairs);
            const auto activeAfter = mon->m_activeWorkspace ? mon->m_activeWorkspace->numberedID() : std::nullopt;
            int        coverMs     = 0;
            if (activeAfter && activeAfter != activeBefore) {
                // bfcavaco.background slides its wallpaper on the id change: the active tile shows
                // the texture from this frame on, and a close waits for the slide (M1 cover, §9.4).
                g->switched.insert(r.mon);
                coverMs      = actions::wsAnimMs() + kCoverExtraMs;
                r.coverUntil = t0 + std::chrono::milliseconds(coverMs);
                g->assets.wantFull(mon, *activeAfter, /*now=*/false, /*hold=*/true); // a close shows it (beginClose asks again with now)
            }

            // 4. The glides re-keyed from old index k to new index slotFor(k), shifted by the
            //    difference of the two grid places: what is drawn does not move at the renames.
            const SLayout                L = layoutOf(mon, r.n);
            std::array<SAnim, kMaxTiles> ndx = r.dx, ndy = r.dy;
            for (int k = lo; k <= hi; ++k) {
                const int      s     = slotFor(k, r.from, r.to);
                const Vector2D shift = gridPos(L, k) - gridPos(L, s);
                ndx[s]               = r.dx[k];
                ndy[s]               = r.dy[k];
                ndx[s].from += static_cast<float>(shift.x);
                ndx[s].to += static_cast<float>(shift.x);
                ndy[s].from += static_cast<float>(shift.y);
                ndy[s].to += static_cast<float>(shift.y);
            }
            r.dx        = ndx;
            r.dy        = ndy;
            if (r.prevMoving >= lo && r.prevMoving <= hi) // a superseded move's tile, still scaling back
                r.prevMoving = slotFor(r.prevMoving, r.from, r.to);
            r.moving    = r.to;
            r.committed = true;
            SBoard after;
            buildBoard(mon, after);
            snapshot(r, after); // the same ids, the workspaces in their new places
            ++r.commits;
            r.renames += steps.size();
            r.last = std::format("ok_steps={}_temp={}", steps.size(), temp);
            // QML applyOrderFinish selects the moved tile (Shift+arrows may have moved a hidden one).
            if (g->sel.monitor == r.mon && !g->sel.shown) {
                SSelection s = g->sel;
                s.shown      = true;
                select(s, Time::steadyNow());
            }
            reconcileZoom(Time::steadyNow()); // the active tile may carry another id now
            tlog("reorder", "commit mon={} from={} to={} pairs={} steps={} temp={} json={} active={}->{} cover_ms={} us={:.0f} json_us={:.0f} renames_us={:.0f} result=ok", r.mon, r.from, r.to, pairs.size(),
                 steps.size(), temp, wrote ? 1 : 0, activeBefore ? static_cast<int64_t>(*activeBefore) : -1, activeAfter ? static_cast<int64_t>(*activeAfter) : -1,
                 coverMs, msBetween(t0, Time::steadyNow()) * 1000.F, msBetween(t0, tJson) * 1000.F, msBetween(tJson, tRen) * 1000.F);
            damageAll();
        }

        void queueCommit() {
            auto& r       = R();
            r.pending     = true;
            r.commitLater = hooks::doLater([] {
                guarded("reorder commit", [] {
                    if (g)
                        runCommit();
                });
            });
        }

        // The tile at a board index, last drawn (its scale now), or nullptr.
        const STilePlan* drawnTile(const SMonFrame& f, int index) {
            for (const auto& tp : f.plan.order)
                if (tp.index == index)
                    return &tp;
            return nullptr;
        }

        // Sets up r for a move of board b's tile `from` on mon; false (and a log line) if refused.
        bool begin(const PHLMONITOR& mon, const SBoard& b, int from, int to, bool byKey) {
            auto&           r      = R();
            const auto      merged = mergedIds();
            const char*     why    = nullptr;
            if (from < 0 || from >= b.n)
                why = "no_tile";
            else if (from >= b.blockEnd)
                why = "guest";
            else if (merged.contains(b.tiles[from].id))
                why = "merged";
            if (!why) {
                snapshot(r, b);
                for (int k = 0; k < kMaxTiles; ++k)
                    r.fixed[k] = k < b.n && merged.contains(b.tiles[k].id);
                r.from = from;
                if (to != from && !validTarget(r, to))
                    why = to >= b.blockEnd ? "guest_target" : "merged_between";
            }
            if (why) {
                ++r.refused;
                tlog("reorder", "refused why={} mon={} from={} to={} ws={} by_key={}", why, mon->m_id, from, to, from >= 0 && from < b.n ? static_cast<int64_t>(b.tiles[from].id) : -1,
                     byKey ? 1 : 0);
                end("refused");
                return false;
            }
            r.mon       = mon->m_id;
            r.from      = from;
            r.to        = to;
            r.moving    = from;
            r.byKey     = byKey;
            r.pending   = false;
            r.committed = false;
            resetGlides(r);
            return true;
        }
    }

    namespace reorder {
        void init() {
            parseBezier("0.23,1,0.32,1", g->reorder.glide);
            g->reorder.lift = SAnim::constant(1);
        }

        void hoverCursor(bool overTile) {
            if (g && g->state == EState::OPEN && R().phase == EPhase::IDLE)
                setCursor(overTile ? "grab" : "default");
        }

        bool dragging() {
            return g && g->reorder.phase == EPhase::DRAG;
        }

        bool busy() {
            return g && g->reorder.phase != EPhase::IDLE;
        }

        EPickup pressDragged(const SPress& press) {
            auto& r = R();
            if (g->state != EState::OPEN || r.phase == EPhase::DRAG || locked() || press.button != BTN_LEFT || press.overTop || !press.tile)
                return EPickup::DRAGGED;
            if (r.phase == EPhase::SETTLE && r.pending)
                return EPickup::LATER; // the commit runs at the next idle and changes the board's ids
            const auto mon = monitorById(press.tile->monitor);
            if (!mon)
                return EPickup::DRAGGED;
            SBoard b;
            buildBoard(mon, b);
            int from = -1;
            for (int i = 0; i < b.n && from < 0; ++i)
                if (b.tiles[i].id == press.tile->workspace)
                    from = i;
            if (from < 0)
                return EPickup::DRAGGED; // the board changed since the press: M1's rule
            const auto now = Time::steadyNow();
            // A move still settling (committed, or nothing to commit: every glide's target is its
            // tile's own place) is superseded, as QML beginDrag stops settleTimer: on the same
            // board the tiles keep their glides and the previously moved tile the rest of its
            // scale's way back; the new tile is picked up where it is drawn now.
            const bool                   carry = r.phase == EPhase::SETTLE && r.mon == mon->m_id && sameBoard(r, b);
            std::array<SAnim, kMaxTiles> cdx = r.dx, cdy = r.dy;
            int                          prevMoving = -1;
            SAnim                        prevScale  = SAnim::constant(0);
            if (r.phase == EPhase::SETTLE) {
                if (from >= b.blockEnd || mergedIds().contains(b.tiles[from].id)) {
                    ++r.refused; // the settling move goes on untouched
                    tlog("reorder", "refused why={} mon={} from={} to={} ws={} by_key=0 settling=1", from >= b.blockEnd ? "guest" : "merged", mon->m_id, from, from,
                         b.tiles[from].id);
                    return EPickup::REFUSED;
                }
                if (carry && !r.byKey && r.moving >= 0 && r.moving != from && !r.lift.done(now)) {
                    prevMoving = r.moving;
                    prevScale  = SAnim{.from = r.lift.value(now) - r.natural, .to = 0, .durMs = std::max(0.F, r.lift.durMs - msBetween(r.lift.start, now)), .start = now,
                                       .kind = ECurve::OUT_CUBIC};
                }
                end(carry ? "superseded" : "superseded_elsewhere");
            }
            if (!begin(mon, b, from, from, false))
                return EPickup::REFUSED;
            Vector2D residual;
            if (carry) {
                r.dx         = cdx;
                r.dy         = cdy;
                r.prevMoving = prevMoving;
                r.prevScale  = prevScale;
                residual     = {cdx[from].value(now), cdy[from].value(now)};
            }
            r.phase   = EPhase::DRAG;
            r.press   = press.pos - residual; // drawn at its place plus pointer - press: where it is now
            r.pointer = press.pos;
            {
                const CBox base = tileBox(layoutOf(mon, b.n), from);
                const Vector2D in = r.press - mon->m_position - Vector2D{base.x, base.y};
                r.grab = base.w > 0 && base.h > 0 ? Vector2D{std::clamp(in.x / base.w, 0.0, 1.0), std::clamp(in.y / base.h, 0.0, 1.0)} : Vector2D{0.5, 0.5};
            }
            // The lift starts at the scale the tile is drawn at now (its selection zoom).
            const auto& f = frameOf(mon);
            r.natural     = 1;
            if (const STilePlan* tp = drawnTile(f, from); tp && f.plan.layout.tileW > 0)
                r.natural = static_cast<float>(tp->box.w / f.plan.layout.tileW);
            r.lift = SAnim{.from = r.natural, .to = kLift, .durMs = dur(kLiftMs), .start = now, .kind = ECurve::OUT_BACK};
            ++r.drags;
            // QML beginDrag(): the tile becomes the selection.
            select(SSelection{.monitor = mon->m_id, .workspace = b.tiles[from].id, .lastIndex = from, .shown = true}, now);
            setCursor("grabbing");
            tlog("reorder", "drag mon={} from={} ws={} n={} block_end={} z0={:.3f} carried={}", r.mon, from, b.tiles[from].id, b.n, b.blockEnd, r.natural, carry ? 1 : 0);
            g_pHyprRenderer->damageMonitor(mon);
            return EPickup::DRAGGED;
        }

        bool pointerMoved(const Vector2D& global) {
            auto& r = R();
            if (r.phase == EPhase::IDLE)
                return false;
            if (r.phase == EPhase::SETTLE)
                return true; // QML pointerWatch: no hover while settling
            r.pointer      = global;
            const auto mon = monitorById(r.mon);
            if (!mon)
                return true;
            // Over another monitor's board: the place of its own tile under the pointer (or the
            // nearest), every board on the way as one list.
            if (!CBox{mon->m_position, mon->m_size}.containsPoint(global)) {
                if (const auto far = monitorAt(global); far && far != mon) {
                    SBoard fb;
                    buildBoard(far, fb);
                    const int j = fb.blockEnd > 0 ? nearestOwn(far, fb, global) : 0;
                    if (r.over != far->m_id || r.overTo != j) {
                        SCrossPlan P;
                        const bool ok = planCross(r, far, j, P);
                        tlog("reorder", "over mon={} from={} to_mon={} to={} ok={} why={} moves={}", r.mon, r.from, far->m_id, j, ok ? 1 : 0, P.why ? P.why : "-", P.moves.size());
                        r.over   = far->m_id;
                        r.overTo = j;
                        r.overOk = ok;
                        r.to     = r.from; // no place on its own board
                        retargetCross(r, ok ? &P : nullptr, Time::steadyNow());
                    }
                }
                damageAll();
                return true;
            }
            if (r.over != MONITOR_INVALID) {
                // Back over its own board: the other boards glide home, its own as for a reorder.
                r.over   = MONITOR_INVALID;
                r.overTo = -1;
                r.overOk = false;
                retargetCross(r, nullptr, Time::steadyNow());
                retargetGlides(r, layoutOf(mon, r.n), Time::steadyNow());
                damageAll();
            }
            // The target: the tile whose grid place is under the pointer (QML tileAt: the grid,
            // not the boxes drawn now); a gap, a refused place or another monitor keep the last.
            if (CBox{mon->m_position, mon->m_size}.containsPoint(global)) {
                const SLayout  L     = layoutOf(mon, r.n);
                const Vector2D local = global - mon->m_position;
                for (int k = 0; k < r.n; ++k) {
                    const CBox b = tileBox(L, k);
                    if (local.x < b.x || local.x >= b.x + b.w || local.y < b.y || local.y >= b.y + b.h)
                        continue;
                    if (k != r.to && validTarget(r, k)) {
                        r.to = k;
                        retargetGlides(r, L, Time::steadyNow());
                        tlog("reorder", "target mon={} from={} to={} ws={}", r.mon, r.from, k, r.ids[k]);
                    }
                    break;
                }
            }
            g_pHyprRenderer->damageMonitor(mon);
            return true;
        }

        bool release(const Vector2D& global) {
            auto& r = R();
            if (r.phase != EPhase::DRAG)
                return false;
            r.pointer      = global;
            const auto mon = monitorById(r.mon);
            if (!mon) {
                end("monitor gone");
                return true;
            }
            ++r.drops;
            if (const auto far = monitorById(r.over); far && r.over != r.mon && monitorAt(global) == far) {
                // Dropped on another monitor's board: the move across is queued (or refused: home).
                SBoard fb;
                buildBoard(far, fb);
                const int  j = fb.blockEnd > 0 ? nearestOwn(far, fb, global) : 0;
                SCrossPlan P;
                const bool ok = planCross(r, far, j, P);
                r.over        = MONITOR_INVALID;
                r.overTo      = -1;
                r.overOk      = false;
                r.to          = r.from;
                settleDragged(r, layoutOf(mon, r.n), Time::steadyNow());
                if (!ok) { // refused: everything home
                    retargetCross(r, nullptr, Time::steadyNow());
                    retargetGlides(r, layoutOf(mon, r.n), Time::steadyNow());
                }
                setCursor("grab");
                tlog("reorder", "drop mon={} from={} to_mon={} to={} ok={} why={}", r.mon, r.from, far->m_id, j, ok ? 1 : 0, P.why ? P.why : "-");
                if (ok) {
                    r.cross    = true;
                    r.crossMon = far->m_id;
                    r.crossTo  = j;
                    snapshotCross(r, P);
                    queueCommit();
                } else
                    ++r.refused;
                damageAll();
                return true;
            }
            settleDragged(r, layoutOf(mon, r.n), Time::steadyNow());
            setCursor("grab"); // over the tile it let go of
            tlog("reorder", "drop mon={} from={} to={} commit={}", r.mon, r.from, r.to, r.to != r.from ? 1 : 0);
            if (r.to != r.from)
                queueCommit();
            g_pHyprRenderer->damageMonitor(mon);
            return true;
        }

        void cancel(const char* why) {
            auto& r = R();
            if (r.phase != EPhase::DRAG)
                return;
            const auto mon = monitorById(r.mon);
            if (!mon) {
                end("monitor gone");
                return;
            }
            ++r.cancels;
            const auto    now = Time::steadyNow();
            const SLayout L   = layoutOf(mon, r.n);
            r.to              = r.from;
            settleDragged(r, L, now); // home
            retargetGlides(r, L, now);
            setCursor("grab");
            tlog("reorder", "cancel why={} mon={} from={}", why ? why : "?", r.mon, r.from);
            g_pHyprRenderer->damageMonitor(mon);
        }

        void shift(int dx, int dy) {
            auto& r = R();
            if (r.phase != EPhase::IDLE || locked())
                return; // QML shift(): not while dragging or settling
            if (g->state != EState::OPEN) {
                tlog("reorder", "shift ignored state={}", stateName(g->state));
                return;
            }
            const auto sel = actions::resolve(g->sel);
            if (!sel)
                return;
            const auto mon = monitorById(sel->monitor);
            if (!mon)
                return;
            SBoard b;
            buildBoard(mon, b);
            const int from = sel->lastIndex;
            if (from < 0 || from >= b.n || b.tiles[from].id != sel->workspace)
                return;
            const int to = from + (dy != 0 ? dy * layoutOf(mon, b.n).cols : dx);
            if (to < 0 || to >= b.n) // QML: nothing beyond the board
                return;
            if (!begin(mon, b, from, to, true))
                return;
            const auto& f = frameOf(mon);
            r.natural     = 1;
            if (const STilePlan* tp = drawnTile(f, from); tp && f.plan.layout.tileW > 0)
                r.natural = static_cast<float>(tp->box.w / f.plan.layout.tileW);
            r.lift  = SAnim::constant(r.natural);
            r.phase = EPhase::SETTLE;
            retargetGlides(r, layoutOf(mon, b.n), Time::steadyNow()); // the moving tile glides too
            ++r.shifts;
            tlog("reorder", "shift mon={} from={} to={} ws={}", r.mon, from, to, b.tiles[from].id);
            queueCommit();
            g_pHyprRenderer->damageMonitor(mon);
        }

        void shiftMonitor(int dir) {
            auto& r = R();
            if (r.phase != EPhase::IDLE || locked() || g->state != EState::OPEN)
                return;
            const auto sel = actions::resolve(g->sel);
            if (!sel)
                return;
            const auto mon = monitorById(sel->monitor);
            const auto far = mon ? neighbourMon(mon, dir) : nullptr;
            if (!mon || !far)
                return;
            SBoard b, fb;
            buildBoard(mon, b);
            buildBoard(far, fb);
            const int from = sel->lastIndex;
            if (from < 0 || from >= b.n || b.tiles[from].id != sel->workspace)
                return;
            if (!begin(mon, b, from, from, true))
                return;
            // As one list: the first own place of the monitor to the right, the last to the left.
            const int  j = dir > 0 ? 0 : fb.blockEnd - 1;
            SCrossPlan P;
            if (!planCross(r, far, j, P)) {
                ++r.refused;
                tlog("reorder", "refused why={} mon={} from={} to_mon={} by_key=1", P.why ? P.why : "?", mon->m_id, from, far->m_id);
                end("refused");
                return;
            }
            r.phase    = EPhase::SETTLE;
            r.cross    = true;
            r.crossMon = far->m_id;
            r.crossTo  = j;
            snapshotCross(r, P);
            ++r.shifts;
            tlog("reorder", "shift_monitor mon={} from={} ws={} to_mon={} to={}", r.mon, from, b.tiles[from].id, far->m_id, j);
            queueCommit();
        }

        void abort(const char* why) {
            if (!g || g->reorder.phase == EPhase::IDLE)
                return;
            ++g->reorder.aborts;
            tlog("reorder", "abort why={} phase={} pending={} committed={}", why ? why : "?", phaseName(g->reorder.phase), g->reorder.pending ? 1 : 0,
                 g->reorder.committed ? 1 : 0);
            end(why);
        }

        std::optional<Time::steady_tp> onClose() {
            auto& r = R();
            if (r.phase == EPhase::DRAG || (r.phase == EPhase::SETTLE && r.pending)) {
                // No commit at a close: the drag or the queued commit is dropped, and the tiles
                // glide home during CLOSING rather than jump there on its first frame.
                ++r.aborts;
                tlog("reorder", "abort why=close phase={} pending={} committed={} glide=1", phaseName(r.phase), r.pending ? 1 : 0, r.committed ? 1 : 0);
                const auto mon = monitorById(r.mon);
                if (!mon)
                    end("close");
                else {
                    r.commitLater.reset();
                    r.pending      = false;
                    const auto now = Time::steadyNow();
                    const SLayout L = layoutOf(mon, r.n);
                    r.to            = r.from;
                    if (r.phase == EPhase::DRAG)
                        settleDragged(r, L, now); // home, back to its own zoom
                    retargetGlides(r, L, now);
                    g_pHyprRenderer->damageMonitor(mon);
                }
            } // a settling move (committed, or nothing to commit) glides on

            if (r.coverUntil && *r.coverUntil > Time::steadyNow())
                return r.coverUntil;
            return std::nullopt;
        }

        void onClosed() {
            if (g && R().phase != EPhase::IDLE)
                end("closed");
        }

        void exit() noexcept {
            try {
                if (!g)
                    return;
                abort("unload");
                g->reorder.commitLater.reset();
                g->reorder.abortLater.reset();
            } catch (...) {}
        }

        void applyToPlan(const PHLMONITOR& mon, SMonFrame& f, Time::steady_tp t) {
            if (!g)
                return;
            auto& r = R();
            if (r.phase == EPhase::IDLE)
                return;
            std::erase_if(r.ghosts, [&](const SReorder::SGhost& gh) { return gh.leaving && gh.dx.done(t) && gh.dy.done(t); });
            if (mon->m_id != r.mon) {
                if (g->state != EState::OPEN && g->state != EState::CLOSING)
                    return;
                // Another board of a move across: its glides (while its tiles are the ones they
                // were made for), its ghosts, and the dragged tile under the pointer, dimmed where
                // it cannot go.
                auto&       p = f.plan;
                const auto& b = f.board;
                for (const auto& cb : r.boards) {
                    if (cb.mon != mon->m_id)
                        continue;
                    bool same = b.n == cb.n;
                    for (int k = 0; k < b.n && same; ++k)
                        same = b.tiles[k].id == cb.ids[k];
                    if (same)
                        for (STilePlan& tp : p.order)
                            if (tp.index >= 0 && tp.index < cb.n) {
                                tp.box.x += cb.dx[tp.index].value(t);
                                tp.box.y += cb.dy[tp.index].value(t);
                            }
                }
                addGhosts(mon, f, t);
                const SLayout L = p.layout;
                if (r.phase == EPhase::DRAG && r.over == mon->m_id && g->state == EState::OPEN && L.tileW > 0 && r.from >= 0 && r.from < r.n) {
                    STilePlan gh;
                    gh.id                = r.ids[r.from];
                    gh.ws                = r.refs[r.from];
                    gh.index             = -1;
                    const float    z     = r.lift.value(t);
                    const double   w     = L.tileW * z, h = L.tileH * z;
                    const Vector2D local = r.pointer - mon->m_position;
                    gh.box               = CBox{local.x - r.grab.x * w, local.y - r.grab.y * h, w, h};
                    gh.radius            = p.R * z;
                    gh.shadowA           = 0.45F;
                    gh.wallA             = 0.9F;
                    gh.grey              = r.overOk ? 0.F : 1.F;
                    gh.z                 = z;
                    p.order.push_back(gh);
                }
                return;
            }
            if (r.phase == EPhase::IDLE || mon->m_id != r.mon)
                return;
            if (g->state != EState::OPEN && g->state != EState::CLOSING) { // reopened while it closed
                end("reopened");
                return;
            }
            if (!sameBoard(r, f.board)) { // a workspace came, went or was renumbered by someone else
                std::string was, now;
                for (int k = 0; k < r.n; ++k)
                    was += std::format("{}{}{}", k ? "," : "", r.ids[k], r.refs[k].lock() ? "" : "p");
                for (int k = 0; k < f.board.n; ++k)
                    now += std::format("{}{}{}", k ? "," : "", f.board.tiles[k].id, f.board.tiles[k].ws.lock() ? "" : "p");
                tlog("reorder", "board_changed mon={} was={} now={}", mon->m_id, was, now);
                abort("board changed");
                return;
            }
            if (r.phase == EPhase::SETTLE && !r.pending && settled(r, t)) {
                end("settled"); // every offset is 0 and the scale its own: nothing changes on screen
                return;
            }
            auto&         p       = f.plan;
            const SLayout L       = p.layout;
            const bool    closing = g->state == EState::CLOSING;
            int           moving  = -1;
            for (size_t i = 0; i < p.order.size(); ++i) {
                STilePlan& tp = p.order[i];
                const int  k  = tp.index;
                if (k < 0 || k >= r.n)
                    continue;
                if (k == r.moving && closing) {
                    // Gliding home while the close moves the boxes (onClose): planFrame's box, our
                    // offset, and what is left of the lift relative to the zoom it returns to.
                    if (!r.byKey && r.natural > 0) {
                        const float zr = r.lift.value(t) / r.natural;
                        tp.box         = scaledAbout(tp.box, zr);
                        tp.radius *= zr;
                    }
                } else if (k == r.moving) {
                    moving = static_cast<int>(i);
                    if (r.phase == EPhase::DRAG && L.tileW > 0) // planFrame's own zoom: where it goes back to when released
                        r.natural = static_cast<float>(tp.box.w / L.tileW);
                    if (!r.byKey) {
                        const Vector2D off  = r.phase == EPhase::DRAG ? r.pointer - r.press : Vector2D{r.dx[k].value(t), r.dy[k].value(t)};
                        const float    z    = r.lift.value(t);
                        const CBox     base = tileBox(L, k);
                        tp.box              = scaledAbout(CBox{base.x + off.x, base.y + off.y, base.w, base.h}, z);
                        tp.radius           = p.R * z;
                        continue;
                    }
                }
                if (k == r.prevMoving && !r.prevScale.done(t) && L.tileW > 0 && tp.box.w > 0) {
                    const double z0 = tp.box.w / L.tileW; // its own zoom now; the superseded lift's rest on top
                    const double zr = (z0 + r.prevScale.value(t)) / z0;
                    tp.box          = scaledAbout(tp.box, zr);
                    tp.radius *= static_cast<float>(zr);
                }
                tp.box.x += r.dx[k].value(t);
                tp.box.y += r.dy[k].value(t);
            }
            addGhosts(mon, f, t); // tiles coming in from (or, after the commit, leaving for) another monitor
            // The moving tile above everything (QML z 20); while closing, planFrame's order (the
            // growing tile on top).
            if (moving >= 0 && moving + 1 < static_cast<int>(p.order.size()))
                std::rotate(p.order.begin() + moving, p.order.begin() + moving + 1, p.order.end());
        }

        std::string describe() {
            const auto& r = R();
            return std::format("reorder phase={} mon={} from={} to={} moving={} by_key={} pending={} committed={} drags={} drops={} cancels={} aborts={} commits={} "
                               "failures={} rollbacks={} shifts={} refused={} renames={} crosses={} over={} over_to={} over_ok={} ghosts={} cover_ms={:.0f} last={}\n",
                               phaseName(r.phase), r.mon, r.from, r.to, r.moving, r.byKey ? 1 : 0, r.pending ? 1 : 0, r.committed ? 1 : 0, r.drags, r.drops, r.cancels,
                               r.aborts, r.commits, r.failures, r.rollbacks, r.shifts, r.refused, r.renames, r.crosses,
                               r.over == MONITOR_INVALID ? int64_t{-1} : static_cast<int64_t>(r.over), r.overTo, r.overOk ? 1 : 0, r.ghosts.size(),
                               r.coverUntil ? std::max(0.F, msBetween(Time::steadyNow(), *r.coverUntil)) : 0.F, r.last);
        }
    }
}
