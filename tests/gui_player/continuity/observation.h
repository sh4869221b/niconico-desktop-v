#pragma once
#include "../audio_stats.h"
#include <cstdio>

// A single process-loopback client is kept open across all three windows.
// Keep frame offsets only. A run spanning a window boundary remains one run.
struct LowRuns {
    struct Run { unsigned start, end; };
    static constexpr unsigned capacity = 8;
    Run ranges[capacity]{};
    unsigned length = 0, runs = 0, longest = 0, longest_at = 0, prefix = 0;

    void sample(unsigned frame, bool quiet) {
        if (!quiet) {
            length = 0;
            return;
        }
        ++length;
        if (length == frame + 1) prefix = length;
        if (length > longest) {
            longest = length;
            longest_at = frame + 1 - length;
        }
        if (length == 8) ++runs;
        if (length >= 8 && runs <= capacity)
            ranges[runs - 1] = {frame + 1 - length, frame + 1};
    }

    void print() const {
        printf("{\"prefix\":%u,\"suffix\":%u,\"longest\":%u,\"at\":%u,\"count\":%u,\"ranges\":[",
               prefix, length, longest, longest_at, runs);
        for (unsigned i = 0; i < runs && i < capacity; ++i)
            printf("%s[%u,%u]", i ? "," : "", ranges[i].start, ranges[i].end);
        printf("]}");
    }
};

struct Observation {
    static constexpr unsigned duration_ms = 3600, target_frames = 44100 * 36 / 10;
    static constexpr unsigned timeout_ms = duration_ms + 200;

    // Never discard the first packet or shorten the sample budget. Give the
    // final packet up to 200 ms to arrive, then fail a short observation.
    bool more(unsigned long long elapsed) const {
        return elapsed < timeout_ms && (elapsed < duration_ms || frames < target_frames);
    }
    AudioStats windows[3];
    LowRuns quiet, left, right, tagged;
    CrossingIntervals periods[2];
    bool low[2]{};
    unsigned cycles[2]{};
    unsigned frames = 0, packets = 0, elapsed_ms = 0, device_gaps = 0, qpc_gaps = 0;
    unsigned gap_flags = 0, first_gap_flag = 0, invalid_time = 0, missing_data = 0;
    unsigned start_frame[3]{}, arrival_ms[3]{};
    unsigned long long qpc_start = 0, device_start = 0, qpc_delta[3]{};

    void consume_packet(unsigned elapsed, unsigned long long device, unsigned long long qpc,
                        bool invalid, bool discontinuity, bool silent, const short *samples,
                        unsigned count) {
        unsigned index = elapsed < 1200 ? 0 : elapsed < 2400 ? 1 : 2;
        auto &w = windows[index];
        if (!packets) {
            qpc_start = qpc;
            device_start = device;
            first_gap_flag = discontinuity;
        }
        if (!w.packets) {
            start_frame[index] = frames;
            arrival_ms[index] = elapsed;
            qpc_delta[index] = qpc >= qpc_start ? qpc - qpc_start : 0;
        }
        if (invalid || !qpc || qpc < qpc_start) ++invalid_time;
        if (packets && device != device_start + frames) ++device_gaps;
        // A one-frame timestamp tolerance covers rounding to 100 ns.
        auto expected = qpc_start + (frames * 10000000ull + 22050) / 44100;
        if (qpc > expected + 227 || qpc + 227 < expected) ++qpc_gaps;
        if (packets && discontinuity) ++gap_flags;
        ++packets;
        w.packet(qpc, invalid);
        if (w.frames && discontinuity) ++w.gaps;
        if (silent) w.silent(count);
        if (!silent && !samples) {
            ++missing_data;
            ++w.gaps;
            return;
        }
        for (unsigned i = 0; i < count; ++i, ++frames) {
            int l = silent ? 0 : samples[2 * i];
            int r = silent ? 0 : samples[2 * i + 1];
            if (!silent) w.sample(l, r);
            bool lq = std::abs(l) <= 2, rq = std::abs(r) <= 2;
            quiet.sample(frames, lq && rq);
            left.sample(frames, lq);
            right.sample(frames, rq);
            tagged.sample(frames, silent);
            for (int ch = 0; ch < 2; ++ch) {
                int value = ch ? r : l;
                if (value < -32) low[ch] = true;
                if (low[ch] && value > 32) {
                    periods[ch].rising(frames, cycles[ch]++);
                    low[ch] = false;
                }
            }
        }
    }

    bool transport_ok() const {
        if (device_gaps || qpc_gaps || first_gap_flag || gap_flags || invalid_time || missing_data ||
            frames < target_frames || elapsed_ms < duration_ms || elapsed_ms > timeout_ms) return false;
        for (auto &w : windows)
            if (!w.complete() || w.timing_errors) return false;
        return true;
    }

    static bool consistent(const AudioStats &w) {
        if (!w.complete()) return false;
        for (int ch = 0; ch < 2; ++ch) {
            int peak = w.band[ch].strongest();
            unsigned rate = w.intervals[ch].regular_millihz();
            if (w.strong[ch] < w.frames / 2 || peak < 430 || peak > 450 ||
                rate < 430000 || rate > 450000) return false;
        }
        return true;
    }

    bool tone_ok() const {
        return consistent(windows[0]) && consistent(windows[1]) && consistent(windows[2]);
    }
    bool continuity_ok() const {
        for (auto &w : windows) if (w.silent_packets) return false;
        return transport_ok() && !left.runs && !right.runs &&
            !periods[0].long_periods && !periods[1].long_periods;
    }
    int verdict() const {
        if (!transport_ok()) return 4;
        if (!continuity_ok() || !tone_ok()) return 2;
        for (auto &w : windows) if (!w.matches(true)) return 2;
        return 0;
    }
};
