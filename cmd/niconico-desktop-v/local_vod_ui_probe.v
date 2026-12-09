module main

import os

// Only the optional Windows presentation test allocates this state.
@[heap]
struct LocalVodUiProbe {
	software_clock bool
mut:
	clock_trace &LocalVodClockTrace = unsafe { nil }
	frame_trace &LocalVodFrameTrace = unsafe { nil }
	file       os.File
	clock      ?thread
	ready      bool
	painted    bool
	first_draw bool
	canvas_at  u64
	id         int
	committed  int
	at         i64
	end        i64
	read       i64
	origin     i64
	sampled    u64
}
