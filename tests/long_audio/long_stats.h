#pragma once
#include "audio_stats.h"

// Keep the package QA's 1.2 s decision, including the first samples.
// One capture, no re-activation at boundaries. Monitor both channels across
// the boundaries too. Memory use does not grow with the number of packets.
struct LongStats {
    static constexpr unsigned block = 52920, blocks = 100;
    AudioStats window, clock;
    CrossingIntervals spacing[2];
    unsigned frames = 0, gaps = 0, wall_ms = 0, completed = 0, failed = 0;
    unsigned first_failure = 0, first_hz[2]{}, first_peak[2]{};
    unsigned cycles[2]{}, prefix[2]{}, trailing[2]{}, longest[2]{}, offset[2]{};
    bool low[2]{};

    void close_window() {
        if (!completed) {
            for (int i = 0; i < 2; ++i) {
                first_hz[i] = window.hz(i);
                first_peak[i] = window.band[i].strongest();
            }
        }
        ++completed;
        if (!window.matches(true)) {
            if (!failed) first_failure = completed;
            ++failed;
        }
        window = AudioStats{};
    }

    void packet(unsigned long long qpc, bool invalid) {
        clock.frames = frames;
        clock.packet(qpc, invalid);
    }

    void sample(int left, int right) {
        if (window.frames == block && completed < blocks - 1) close_window();
        window.sample(left, right);
        for (int ch = 0; ch < 2; ++ch) {
            const int x = ch ? right : left;
            if (std::abs(x) <= 2) {
                ++trailing[ch];
                if (trailing[ch] == frames + 1) ++prefix[ch];
            } else {
                if (trailing[ch] > longest[ch] && trailing[ch] != frames) {
                    longest[ch] = trailing[ch];
                    offset[ch] = frames - trailing[ch];
                }
                trailing[ch] = 0;
            }
            if (x < -32) low[ch] = true;
            if (low[ch] && x > 32) {
                spacing[ch].rising(frames, cycles[ch]++);
                low[ch] = false;
            }
        }
        ++frames;
    }

    void silent(unsigned count) {
        for (unsigned i = 0; i < count; ++i) sample(0, 0);
    }

    // Call once after the last packet. Incomplete, discontinuous and
    // unreliable-time captures always remain inconclusive.
    int finish() {
        bool full = window.complete() && completed == blocks - 1;
        if (window.frames) close_window();
        if (!full || gaps || clock.timing_errors || !clock.span_100ns
            || wall_ms < 120000 || wall_ms > 120200) return 4;
        // QPC span ends at the start of the last packet, as does span_frames.
        const auto expected = clock.span_frames * 10000000ull / 44100;
        const auto observed = clock.span_100ns;
        if ((expected > observed ? expected - observed : observed - expected) > 2000000ull)
            return 4;
        for (int i = 0; i < 2; ++i)
            if (spacing[i].long_periods || longest[i] >= 8 || trailing[i] >= 8) return 2;
        return failed ? 2 : 0;
    }
};
