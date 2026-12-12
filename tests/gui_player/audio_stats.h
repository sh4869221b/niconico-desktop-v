#pragma once

// Frame counts and hysteretic rising crossings only. No retained PCM.
struct AudioStats {
    unsigned frames = 0, nonzero = 0, peak = 0;
    unsigned strong[2]{}, cycles[2]{}, gaps = 0;
    bool low[2]{};

    void sample(int left, int right) {
        ++frames;
        if (left || right) ++nonzero;
        for (int ch = 0; ch < 2; ++ch) {
            int value = ch ? right : left;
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
