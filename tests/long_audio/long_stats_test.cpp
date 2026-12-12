#include "long_stats.h"
#include <cassert>
#include <cstdio>

static LongStats simulate(unsigned start, unsigned count, bool right_only = false) {
    LongStats s;
    for (unsigned i = 0; i < LongStats::blocks * LongStats::block; ++i) {
        if (i % 441 == 0) s.packet(1000000ull + 100000ull * (i / 441), false);
        int y = int(1800 * std::sin(6.283185307179586 * 440 * i / 44100));
        if (i >= start && i - start < count) s.sample(right_only ? y : 0, 0);
        else s.sample(y, y);
    }
    s.wall_ms = 120000;
    return s;
}

int main() {
    auto clean = simulate(0, 0);
    auto gap = clean, timing = clean, short_clock = clean, fast = clean;
    fast.clock.span_100ns /= 2;
    assert(fast.finish() == 4);
    assert(clean.finish() == 0 && clean.completed == 100 && clean.clock.qpc_rate() == 44100);
    gap.gaps++;
    timing.packet(0, true);
    short_clock.wall_ms--;
    assert(gap.finish() == 4 && timing.finish() == 4 && short_clock.finish() == 4);
    auto prefix = simulate(0, 1387);
    assert(prefix.finish() == 2 && prefix.failed == 1 && prefix.first_failure == 1);
    assert(prefix.first_hz[0] == 428 && prefix.first_peak[0] == 440);
    assert(prefix.prefix[0] >= 1387 && prefix.longest[0] < 8);
    auto middle = simulate(50 * LongStats::block - 300, 600, true);
    assert(middle.finish() == 2 && !middle.failed && middle.longest[1] >= 600);
    assert(!middle.spacing[0].long_periods && middle.spacing[1].long_periods);
    auto tail = simulate(100 * LongStats::block - 200, 200);
    assert(tail.finish() == 2 && tail.trailing[0] >= 200);
    printf("Control 120s clean=0 prefix=2 first=%uHz band=%uHz right_cross_boundary=2 tail=2 timing/gap=4\n",
           prefix.first_hz[0], prefix.first_peak[0]);
}
