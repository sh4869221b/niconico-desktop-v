#include "report.h"
#include "reference.h"
#include <cassert>

enum class Fault { none, one_side, low_pitch, dropped_packet, time_jump, gap_flag, marked };

static void exercise(const char *name, unsigned start, unsigned length, Fault fault, int expected) {
    Observation o;
    short packet[882];
    for (unsigned n = 0; n < 360; ++n) {
        if (fault == Fault::dropped_packet && n == 120) continue;
        unsigned base = n * 441;
        for (unsigned i = 0; i < 441; ++i) {
            auto frame = base + i;
            short value = fault == Fault::low_pitch
                ? short(442 * std::sin(6.283185307179586 * 428 * frame / 44100))
                : reference_sample(frame);
            bool gap = frame >= start && frame < start + length;
            packet[2*i] = gap ? 0 : value;
            packet[2*i+1] = gap && fault != Fault::one_side ? 0 : value;
        }
        auto qpc = 1000000ull + n * 100000ull + (fault == Fault::time_jump && n >= 200 ? 100000 : 0);
        bool flagged = fault == Fault::marked && n == 180;
        o.consume_packet(n * 10, base, qpc, false, fault == Fault::gap_flag && n == 120,
                         flagged, flagged ? nullptr : packet, 441);
    }
    o.elapsed_ms = 3600;
    printf("{\"case\":\"%s\",\"result\":%d,", name, o.verdict());
    print_observation(o);
    puts("}");
    assert(o.verdict() == expected);
    if (fault == Fault::none && length) {
        assert(o.tone_ok() && !o.continuity_ok() && o.transport_ok());
        assert(o.quiet.runs == 1 && o.quiet.longest_at == start && o.quiet.longest == length);
        assert(o.quiet.ranges[0].start == start && o.quiet.ranges[0].end == start + length);
    }
    if (fault == Fault::one_side) assert(!o.quiet.runs && o.left.runs == 1 && !o.right.runs);
    if (fault == Fault::low_pitch) assert(!o.tone_ok() && o.continuity_ok());
    if (fault == Fault::marked) assert(o.tagged.runs == 1 && o.tagged.longest == 441);
    if (fault == Fault::dropped_packet) assert(o.device_gaps && o.qpc_gaps);
    if (fault == Fault::time_jump) assert(o.qpc_gaps && !o.device_gaps);
}

int main() {
    exercise("clean", 0, 0, Fault::none, 0);
    exercise("prefix", 0, 1387, Fault::none, 2);
    exercise("suffix", 158760 - 1387, 1387, Fault::none, 2);
    exercise("interior", 62020, 1387, Fault::none, 2);
    exercise("split", 52919, 1387, Fault::none, 2);
    exercise("short", 18888, 16, Fault::none, 2);
    exercise("left", 17000, 1387, Fault::one_side, 2);
    exercise("428hz", 0, 0, Fault::low_pitch, 2);
    exercise("flagged", 0, 0, Fault::marked, 2);
    exercise("missing", 0, 0, Fault::dropped_packet, 4);
    exercise("timestamp", 0, 0, Fault::time_jump, 4);
    exercise("flag", 0, 0, Fault::gap_flag, 4);
}
