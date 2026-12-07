#include "anim.hpp"
#include "state.hpp"

OMASPACES_NS {
    float SAnim::ease(float x) const {
        switch (kind) {
            case ECurve::OUT_CUBIC: {
                const float u = 1 - x;
                return 1 - u * u * u;
            }
            case ECurve::OUT_BACK: { // Qt's OutBack with overshoot 1.4 (Service.qml:1559-1565)
                const float s = 1.4F, u = x - 1;
                return u * u * ((s + 1) * u + s) + 1;
            }
            default: return bez ? bez->getYForPoint(x) : x;
        }
    }

    float SAnim::progress(Time::steady_tp t) const {
        if (durMs <= 0)
            return 1;
        return std::clamp(msBetween(start, t) / durMs, 0.F, 1.F);
    }

    float SAnim::value(Time::steady_tp t) const {
        return from + (to - from) * ease(progress(t));
    }

    bool SAnim::done(Time::steady_tp t) const {
        return progress(t) >= 1;
    }

    void SAnim::retarget(float target, Time::steady_tp t, float ms, ECurve k, const Hyprutils::Animation::CBezierCurve* b) {
        from  = value(t);
        to    = target;
        start = t;
        durMs = ms;
        kind  = k;
        bez   = b;
    }

    SAnim SAnim::constant(float v) {
        return SAnim{.from = v, .to = v, .durMs = 0};
    }

    bool parseBezier(std::string_view text, Hyprutils::Animation::CBezierCurve& out) {
        std::array<float, 4> v{};
        size_t               n = 0;
        while (!text.empty() && n < 4) {
            const auto  comma = text.find(',');
            std::string part{text.substr(0, comma)};
            try {
                size_t used = 0;
                v[n]        = std::stof(part, &used);
                if (used == 0)
                    return false;
            } catch (...) { return false; }
            ++n;
            text = comma == std::string_view::npos ? std::string_view{} : text.substr(comma + 1);
        }
        if (n != 4 || !text.empty())
            return false;
        for (float f : v)
            if (!std::isfinite(f))
                return false;
        if (v[0] < 0 || v[0] > 1 || v[2] < 0 || v[2] > 1) // x of the control points must stay in [0, 1]
            return false;
        out.setup({Vector2D{v[0], v[1]}, Vector2D{v[2], v[3]}});
        return true;
    }

    float marginMs(const PHLMONITOR& mon) {
        if (const auto m = g->opt.renderMarginMs.get(); m >= 0)
            return static_cast<float>(m);
        const auto [avg, max, min] = g_pHyprRenderer->getRenderTimes(mon);
        (void)avg;
        (void)min;
        return std::clamp(max + 1.F, 2.F, 12.F);
    }

    float periodMs(const PHLMONITOR& mon) {
        return 1000.F / std::max(1.F, mon->m_refreshRate);
    }

    Time::steady_tp predictPresent(const SMonFrame& f, const PHLMONITOR& mon, Time::steady_tp now) {
        using msd = std::chrono::duration<double, std::milli>;
        const msd  period{periodMs(mon)};
        const auto ready = now + std::chrono::duration_cast<Time::steady_dur>(msd{marginMs(mon)});
        if (!f.lastPresented)
            return ready;
        const double n = std::max(1.0, std::ceil(msd(ready - *f.lastPresented) / period));
        return *f.lastPresented + std::chrono::duration_cast<Time::steady_dur>(period * n);
    }

    Time::steady_tp keyTime(uint32_t timeMs, Time::steady_tp now) {
        const auto    nowMs = static_cast<uint32_t>(std::chrono::duration_cast<std::chrono::milliseconds>(now.time_since_epoch()).count());
        const int32_t age   = static_cast<int32_t>(nowMs - timeMs); // modular difference
        // A stamp from another clock (virtual keyboards: wtype sends 0) is not a key time: use the
        // receipt time. A real one is clamped to [now - 50 ms, now].
        if (age < -5 || age > 1000)
            return now;
        return now - std::chrono::milliseconds(std::clamp(age, 0, 50));
    }

    Time::steady_tp keyAnchor(Time::steady_tp now) {
        return g->lastKey && now - g->lastKey->seen < std::chrono::milliseconds(5) ? g->lastKey->at : now;
    }
}
