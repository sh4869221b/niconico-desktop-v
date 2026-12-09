module main

$if stream_ui_deadline ? {
	import gg
	import os
	import time
}

struct UiDeadlineTick {
mut:
	generation    u64
	outer_start   u64
	outer_end     u64
	app_start     u64
	app_end       u64
	cpu_start     u64
	cpu_end       u64
	poll_start    u64
	accept_start  u64
	accept_end    u64
	poll_end      u64
	cursor_ns     i64
	page          int = -1
	chosen        int = -1
	uploaded      int = -1
	convert_start u64
	upload_start  u64
	upload_end    u64
	hash_end      u64
	draw_start    u64
	draw_end      u64
	hold_start    u64
	hold_end      u64
}

@[heap]
struct UiDeadlineTrace {
	control string
mut:
	tick        UiDeadlineTick
	rows        []UiDeadlineTick
	used        int
	dropped     int
	held        bool
	last_cursor i64
}

$if stream_ui_deadline ? {
	fn (mut trace UiDeadlineTrace) begin() {
		trace.tick = UiDeadlineTick{
			outer_start: stream_perf_now()
			cpu_start:   stream_perf_thread_cpu()
		}
		if trace.control == 'hold' && !trace.held && trace.last_cursor >= 1_200_000_000 {
			trace.held = true
			trace.tick.hold_start = stream_perf_now()
			time.sleep(65 * time.millisecond)
			trace.tick.hold_end = stream_perf_now()
		}
	}

	fn (mut trace UiDeadlineTrace) end() {
		if trace.tick.app_start == 0 {
			return
		}
		trace.tick.cpu_end = stream_perf_thread_cpu()
		trace.tick.outer_end = stream_perf_now()
		trace.last_cursor = trace.tick.cursor_ns
		if trace.used == trace.rows.len {
			trace.dropped++
			return
		}
		trace.rows[trace.used] = trace.tick
		trace.used++
	}

	fn (trace &UiDeadlineTrace) dump(generation u64) {
		for i in 0 .. trace.used {
			t := trace.rows[i]
			println('stream deadline-tick ${t.generation} ${i} ${t.outer_start} ${t.outer_end} ${t.app_start} ${t.app_end} ${t.cpu_start} ${t.cpu_end} ${t.poll_start} ${t.accept_start} ${t.accept_end} ${t.poll_end} ${t.cursor_ns} ${t.page} ${t.chosen} ${t.uploaded} ${t.convert_start} ${t.upload_start} ${t.upload_end} ${t.hash_end} ${t.draw_start} ${t.draw_end} ${t.hold_start} ${t.hold_end}')
		}
		println('stream deadline-done ${generation} ${trace.used} ${trace.dropped}')
	}

	fn (mut player StreamPlayer) attach_deadline_trace(mut graphics gg.Context) {
		player.scalar_rgba = os.getenv('NICO_UI_DEADLINE_BASELINE') == '1'
		control := os.getenv('NICO_UI_DEADLINE_CONTROL')
		enabled := os.getenv('NICO_UI_DEADLINE_TRACE') == '1' || control in ['hold', 'quiet']
		player.quiet_deadline = control == 'quiet'
		println('stream deadline-config ${player.generation} ${if player.scalar_rgba {
			'baseline'
		} else {
			'candidate'
		}} ${if control in ['hold', 'quiet'] { control } else { 'normal' }} ${if enabled {
			'traced'
		} else {
			'off'
		}}')
		if !enabled {
			return
		}
		mut trace := &UiDeadlineTrace{
			control: control
			rows:    []UiDeadlineTick{len: 4096}
		}
		player.deadline = trace
		original := graphics.config.frame_fn
		// Keep official UI ownership of the window/render loop. This measures
		// exactly around its frame callback after gg's pacing and before return to Sokol.
		graphics.config = gg.Config{
			...graphics.config
			frame_fn: fn [original, mut trace] (user_data voidptr) {
				trace.begin()
				original(user_data)
				trace.end()
			}
		}
	}
}
