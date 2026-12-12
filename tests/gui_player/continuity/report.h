#pragma once
#include "observation.h"

// One machine-readable record. Positions in ranges are zero-based [start,end).
inline void print_observation(const Observation &o) {
    printf("\"frames\":%u,\"wall_ms\":%u,\"packets\":%u,\"invalid_time\":%u,"
           "\"device_gaps\":%u,\"qpc_gaps\":%u,\"first_gap_flag\":%u,\"gap_flags\":%u,"
           "\"missing_data\":%u,\"transport_ok\":%d,\"continuity_ok\":%d,\"tone_ok\":%d,"
           "\"long_periods\":[%u,%u],\"max_period\":[%u,%u],\"max_at\":[%u,%u],",
           o.frames, o.elapsed_ms, o.packets, o.invalid_time, o.device_gaps, o.qpc_gaps,
           o.first_gap_flag, o.gap_flags, o.missing_data, o.transport_ok(), o.continuity_ok(),
           o.tone_ok(), o.periods[0].long_periods, o.periods[1].long_periods,
           o.periods[0].max_period, o.periods[1].max_period, o.periods[0].max_at, o.periods[1].max_at);
    printf("\"quiet\":");
    o.quiet.print();
    printf(",\"left_quiet\":");
    o.left.print();
    printf(",\"right_quiet\":");
    o.right.print();
    printf(",\"flagged_silence\":");
    o.tagged.print();
    printf(",\"windows\":[");
    for (unsigned i = 0; i < 3; ++i) {
        const auto &w = o.windows[i];
        printf("%s{\"start\":%u,\"arrival_ms\":%u,\"qpc_delta_100ns\":%llu,\"frames\":%u,"
               "\"raw_result\":%d,\"tone_ok\":%d,\"hz\":[%u,%u],\"band\":[%d,%d],"
               "\"regular_millihz\":[%u,%u],\"peak\":%u,\"strong\":[%u,%u],"
               "\"quiet_prefix\":%u,\"quiet_suffix\":%u,\"longest_quiet\":%u,\"longest_quiet_at\":%u,"
               "\"silent_packets\":%u,\"silent_frames\":%u,\"qpc_rate\":%u}",
               i ? "," : "", o.start_frame[i], o.arrival_ms[i], o.qpc_delta[i], w.frames,
               !w.complete() ? 4 : w.matches(true) ? 0 : 2, Observation::consistent(w),
               w.hz(0), w.hz(1), w.band[0].strongest(), w.band[1].strongest(),
               w.intervals[0].regular_millihz(), w.intervals[1].regular_millihz(), w.peak,
               w.strong[0], w.strong[1], w.quiet_prefix, w.quiet_run, w.longest_quiet,
               w.longest_quiet_at, w.silent_packets, w.silent_frames, w.qpc_rate());
    }
    printf("]");
}
