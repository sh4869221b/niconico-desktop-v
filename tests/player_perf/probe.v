module main

import danmaku
import gg
import os
import time
import ui

#include <time.h>

fn C.clock_gettime(i32, &C.timespec) i32

fn perf_thread_cpu_ns() i64 {
	mut value := C.timespec{}
	if C.clock_gettime(C.CLOCK_THREAD_CPUTIME_ID, &value) != 0 {
		panic('Thread CPU timer unavailable')
	}
	return value.tv_sec * ns_per_second + value.tv_nsec
}

const measure_start = 350_000_000
const measure_end = i64(2_700_000_000)
const list_repeats = 20

struct PerfProbe {
	plan []string
mut:
	index     int
	stamps    []i64
	active    int
	cpu_start i64
	widths    [danmaku.scrolling_lanes]PerfWidth
}

fn new_perf_probe() PerfProbe {
	plan := os.getenv('NICO_PERF_PLAN').split(',')
	if plan.len == 0 || plan[0] == '' {
		panic('NICO_PERF_PLAN is required')
	}
	os.setenv('NICO_PERF_PHASE', plan[0], true)
	return PerfProbe{
		plan:   plan
		stamps: []i64{cap: 160}
	}
}

fn (probe &PerfProbe) mode() string {
	return probe.plan[probe.index]
}

fn (mut view PlayerView) perf_observe(window &ui.Window, clip DemoClip, now i64, stamp i64, count int) {
	mode := view.perf.mode()
	if now < measure_start {
		return
	}
	if view.perf.stamps.len == 0 {
		if mode == 'pcm' && !view.audio.active {
			panic('PCM control requires an active output device')
		}
		view.perf.cpu_start = perf_thread_cpu_ns()
		println('START ${mode} ${stamp}')
		flush_stdout()
	}
	view.perf.stamps << stamp
	view.perf.active = if count > view.perf.active { count } else { view.perf.active }
	if now < measure_end {
		return
	}
	thread_cpu := perf_thread_cpu_ns() - view.perf.cpu_start
	println('END ${mode} ${view.perf.active} ${view.perf.stamps.map(it.str()).join(',')} ${thread_cpu}')
	flush_stdout()
	view.perf.index++
	if view.perf.index == view.perf.plan.len {
		view.audio.stop()
		mut g := window.get_ui().gg
		g.quit()
		return
	}
	view.perf.active = 0
	view.perf.stamps.clear()
	next := view.perf.mode()
	os.setenv('NICO_PERF_PHASE', next, true)
	view.move_playback(clip, 0, true)
}

fn (mut view PlayerView) perf_list(window &ui.Window) {
	order := os.getenv('NICO_PERF_LIST').split(',')
	if order.len != 2 {
		return
	}
	// Warm both layout and font atlas before the two order-controlled batches.
	view.refresh_comments(window, false)
	for mode in order {
		os.setenv('NICO_PERF_LIST_MODE', mode, true)
		start := time.sys_mono_now()
		for _ in 0 .. list_repeats {
			view.refresh_comments(window, false)
		}
		elapsed := time.sys_mono_now() - start
		println('LIST ${mode} ${elapsed / list_repeats}')
	}
	os.setenv('NICO_PERF_LIST_MODE', '', true)
	flush_stdout()
}

struct PerfWidth {
	text  string
	size  int
	scale f32
	width int
}

fn (mut probe PerfProbe) text_width(g &gg.Context, lane int, text string, size int) int {
	hit := probe.widths[lane]
	if hit.text == text && hit.size == size && hit.scale == g.scale {
		return hit.width
	}
	width := g.text_width(text)
	probe.widths[lane] = PerfWidth{
		text:  text
		size:  size
		scale: g.scale
		width: width
	}
	return width
}
