#include "audio_stats.h"
#include <cassert>
#include <cmath>
#include <cstdio>
#include <initializer_list>

int main() {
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
