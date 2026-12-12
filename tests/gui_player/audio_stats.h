#pragma once

#include <cmath>

// Independent frequency diagnostic. Sum Goertzel power over complete 100 ms
// windows. No sample history, and no change to the crossing-based verdict.
struct ToneBand {
    static constexpr int first = 410, bins = 51;
    double coeff[bins]{}, prev[bins]{}, older[bins]{}, energy[bins]{};

    ToneBand() {
        for (int i = 0; i < bins; ++i)
            coeff[i] = 2 * std::cos(6.283185307179586 * (i + first) / 44100);
    }

    void add(int value, bool end) {
        for (int i = 0; i < bins; ++i) {
            double next = value + coeff[i] * prev[i] - older[i];
            older[i] = prev[i];
            prev[i] = next;
            if (end) {
                energy[i] += next * next + older[i] * older[i] - coeff[i] * next * older[i];
                prev[i] = older[i] = 0;
            }
        }
    }

    int strongest() const {
        int best = 0;
        for (int i = 1; i < bins; ++i)
            if (energy[i] > energy[best]) best = i;
        return energy[best] > 0 ? best + first : 0;
    }
};


struct AudioStats {
    unsigned frames = 0, nonzero = 0, peak = 0;
    unsigned strong[2]{}, cycles[2]{}, gaps = 0;
    bool low[2]{};
    ToneBand band[2];
    unsigned quiet_run = 0, longest_quiet = 0, quiet_frames = 0, silent_frames = 0;
    unsigned packets = 0, timing_errors = 0, span_frames = 0, wall_ms = 0;
    unsigned long long first_qpc = 0, span_100ns = 0;

    void packet(unsigned long long qpc, bool invalid) {
        ++packets;
        if (invalid || !qpc || (packets > 1 && qpc <= first_qpc + span_100ns)) ++timing_errors;
        if (packets == 1) first_qpc = qpc;
        if (!timing_errors) {
            span_frames = frames;
            span_100ns = qpc - first_qpc;
        }
    }

    unsigned qpc_rate() const {
        return !timing_errors && span_100ns ? unsigned(span_frames * 10000000ull / span_100ns) : 0;
    }

    void sample(int left, int right) {
        ++frames;
        if (left || right) ++nonzero;
        if (std::abs(left) <= 2 && std::abs(right) <= 2) {
            ++quiet_run;
            if (quiet_run == 8) quiet_frames += 8;
            if (quiet_run > 8) ++quiet_frames;
            if (quiet_run > longest_quiet) longest_quiet = quiet_run;
        } else {
            quiet_run = 0;
        }
        for (int ch = 0; ch < 2; ++ch) {
            int value = ch ? right : left;
            band[ch].add(value, frames % 4410 == 0);
            unsigned magnitude = value < 0 ? -value : value;
            if (magnitude > peak) peak = magnitude;
            if (magnitude > 64) ++strong[ch];
            if (value < -32) low[ch] = true;
            if (low[ch] && value > 32) {
                ++cycles[ch];
                low[ch] = false;
            }
        }
    }
    unsigned hz(int ch) const { return frames ? cycles[ch] * 44100u / frames : 0; }
    bool complete() const {
        // Nominal 1.2 seconds. Never credit short, missing or discontinuous data.
        return frames >= 44100 && frames <= 61740 && !gaps;
    }
    bool matches(bool tone) const {
        if (!complete()) return false;
        if (!tone) return peak <= 2; // s16 conversion can dither digital silence
        for (int ch = 0; ch < 2; ++ch) {
            if (strong[ch] < frames / 2 || hz(ch) < 430 || hz(ch) > 450) return false;
        }
        return true;
    }
};
