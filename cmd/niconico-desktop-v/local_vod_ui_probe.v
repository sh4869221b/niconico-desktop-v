module main

import os

// Only the optional Windows presentation test allocates this state.
@[heap]
struct LocalVodUiProbe {
	software_clock bool
	schedule_trace bool
mut:
	file             os.File
	clock            ?thread
	ready            bool
	painted          bool
	first_draw       bool
	canvas_at        u64
	id               int
	committed        int
	at               i64
	end              i64
	read             i64
	origin           i64
	sampled          u64
	draw_at          u64
	previous_read    i64
	active_draws     int
	multi_tick_draws int
	draw_over_33ms   int
	max_draw_gap     u64
	starved_draws    int
	upload_started   u64
	max_upload       u64
}
