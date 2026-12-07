// Timelines as pure functions of time (§6.2, A.2), presentation prediction, key time.
#pragma once

#include "common.hpp"

OMASPACES_NS {
    enum class ECurve : uint8_t {
        BEZIER,
        OUT_CUBIC,
        OUT_BACK,
    };

    // One segment of a timeline: value(t) is a pure function of t. A reversal or any change of
    // target starts a new segment from the current value (retarget), never from a stepped state.
    struct SAnim {
        float                                     from = 0, to = 0, durMs = 0;
        Time::steady_tp                           start{};
        ECurve                                    kind = ECurve::BEZIER;
        const Hyprutils::Animation::CBezierCurve* bez  = nullptr;

        float                                     ease(float x) const;
        float                                     progress(Time::steady_tp t) const;
        float                                     value(Time::steady_tp t) const;
        bool                                      done(Time::steady_tp t) const;
        void retarget(float target, Time::steady_tp t, float ms, ECurve k, const Hyprutils::Animation::CBezierCurve* b = nullptr);
        static SAnim constant(float v);
    };

    // "x1,y1,x2,y2" into a curve. False (curve untouched) on a malformed string.
    bool parseBezier(std::string_view text, Hyprutils::Animation::CBezierCurve& out);

    struct SMonFrame;

    // Render margin for the prediction: render_margin_ms, or from getRenderTimes (clamped 2-12 ms).
    float marginMs(const PHLMONITOR& mon);

    // The presentation time of the frame being rendered on mon: the first vblank after
    // now + margin, counted from the last presentation (Monitor.hpp:93, :194).
    Time::steady_tp predictPresent(const SMonFrame& f, const PHLMONITOR& mon, Time::steady_tp now);

    // SKeyEvent::timeMs (CLOCK_MONOTONIC ms, 32-bit) as a time point, clamped to [now - 50 ms, now].
    Time::steady_tp keyTime(uint32_t timeMs, Time::steady_tp now);

    // The anchor of a toggle: the time of the key being dispatched if it was stamped less than
    // 5 ms ago (the bind runs inside that key's own dispatch), otherwise now (hyprctl, Lua).
    Time::steady_tp keyAnchor(Time::steady_tp now);

    // One refresh of mon in ms (16.68 at 59.95 Hz).
    float periodMs(const PHLMONITOR& mon);
}
