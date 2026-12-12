#include "audio_stats.h"
#include <cassert>
#include <cmath>
#include <cstdio>
#include <initializer_list>

// 116 packets, matching the duration of one reported physical capture.
// Shift the same 30 ms gap between start, middle and end.
static void test_silent_packets(unsigned first_packet) {
    AudioStats stats;
    for (unsigned packet = 0; packet < 116; ++packet) {
        stats.packet(1000000 + packet * 100000, false);
        if (packet >= first_packet && packet < first_packet + 3) {
            stats.silent(441);
        } else {
            for (unsigned sample = 0; sample < 441; ++sample) {
                int value = int(442 * std::sin(2 * 3.141592653589793 * 440 * stats.frames / 44100));
                stats.sample(value, value);
            }
        }
    }
    auto &interval = stats.intervals[0];
    printf("silent=[%u,%u) frames=%u crossing=%u band=%d period_mHz=%u long=%u max=%u at=%u accepted=%d\n",
           stats.first_silent, stats.silent_end, stats.frames, stats.hz(0), stats.band[0].strongest(),
           interval.regular_millihz(), interval.long_periods, interval.max_period, interval.max_at,
           stats.matches(true));
    assert(stats.frames == 51156 && stats.qpc_rate() == 44100 && stats.complete());
    assert(stats.silent_packets == 3 && stats.silent_frames == 1323 && stats.silent_runs == 1);
    assert(stats.first_silent == first_packet * 441 && stats.silent_end == (first_packet + 3) * 441);
    assert(stats.band[0].strongest() == 440 && !stats.matches(true));
    assert(interval.regular_millihz() >= 439950 && interval.regular_millihz() <= 440050);
    assert((stats.quiet_prefix >= 1323) == (first_packet == 0));
    assert((stats.quiet_run >= 1323) == (first_packet == 113));
    assert(interval.long_periods == (first_packet == 50 ? 1u : 0u));
}

int main() {
    test_silent_packets(0);
    test_silent_packets(50);
    test_silent_packets(113);
    AudioStats lower, padded, empty, quiet, dither, dropout, tone, mono, other;
    assert(!empty.matches(false) && !empty.matches(true));
    for (int i = 0; i < 52920; ++i) {
        int s = int(1800 * std::sin(2 * 3.141592653589793 * 440 * i / 44100));
        quiet.sample(0, 0);
        dither.sample(i % 3 - 1, 1);
        if (i < 40000) dropout.sample(0, 0);
        tone.sample(s, s);
        int low = int(442 * std::sin(2 * 3.141592653589793 * 428 * i / 44100));
        lower.sample(low, low);
        int gated = (i >= 26460 && i < 27783) ? 0 : s;
        padded.sample(gated, gated);
        mono.sample(s, 0);
        other.sample(i % 2 ? -2000 : 2000, 3000);
    }
    assert(quiet.matches(false) && dither.matches(false) && !dither.matches(true));
    assert(!dropout.matches(false) && !mono.matches(true) && !other.matches(true));
    assert(tone.matches(true) && !tone.matches(false));
    quiet.sample(0, -32768);
    assert(quiet.peak == 32768 && !quiet.matches(false));
    for (const auto *stats : {&tone, &lower, &padded}) {
        printf("crossing=%u band=%d quiet=%u accepted=%d\n",
               stats->hz(0), stats->band[0].strongest(), stats->quiet_frames, stats->matches(true));
    }
    assert(tone.band[0].strongest() == 440 && tone.quiet_frames == 0);
    assert(lower.intervals[0].regular_millihz() >= 427950 && lower.intervals[0].regular_millihz() <= 428050);
    assert(lower.band[0].strongest() == 428 && !lower.matches(true));
    assert(padded.band[0].strongest() == 440 && padded.quiet_frames >= 1323 && !padded.matches(true));
    assert(padded.hz(0) >= 427 && padded.hz(0) <= 428);
    AudioStats timing;
    timing.packet(1000000, false);
    timing.frames += 441;
    timing.packet(1100000, false);
    assert(timing.qpc_rate() == 44100);
    timing.packet(1200000, true);
    assert(!timing.qpc_rate());
    tone.gaps++;
    assert(!tone.matches(true));
}
