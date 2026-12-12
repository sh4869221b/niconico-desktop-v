#include "audio_stats.h"
#include <cassert>
#include <cmath>

int main() {
    AudioStats empty, quiet, dither, dropout, tone, mono, other;
    assert(!empty.matches(false) && !empty.matches(true));
    for (int i = 0; i < 52920; ++i) {
        int s = int(1800 * std::sin(2 * 3.141592653589793 * 440 * i / 44100));
        quiet.sample(0, 0);
        dither.sample(i % 3 - 1, 1);
        if (i < 40000) dropout.sample(0, 0);
        tone.sample(s, s);
        mono.sample(s, 0);
        other.sample(i % 2 ? -2000 : 2000, 3000);
    }
    assert(quiet.matches(false) && dither.matches(false) && !dither.matches(true));
    assert(!dropout.matches(false) && !mono.matches(true) && !other.matches(true));
    assert(tone.matches(true) && !tone.matches(false));
    quiet.sample(0, -32768);
    assert(quiet.peak == 32768 && !quiet.matches(false));
    tone.gaps++;
    assert(!tone.matches(true));
}
