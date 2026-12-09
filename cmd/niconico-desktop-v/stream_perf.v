module main

import time

$if stream_perf ? {
	$if linux {
		#include <time.h>

		struct C.timespec {
			tv_sec  i64
			tv_nsec i64
		}

		fn C.clock_gettime(i32, &C.timespec) i32
	}
}

@[inline]
fn stream_perf_now() u64 {
	$if stream_perf ? {
		return time.sys_mono_now()
	} $else {
		return 0
	}
}

@[inline]
fn stream_perf_thread_cpu() u64 {
	$if stream_perf ? {
		$if linux {
			mut ts := C.timespec{}
			if C.clock_gettime(C.CLOCK_THREAD_CPUTIME_ID, &ts) == 0 {
				return u64(ts.tv_sec) * u64(ns_per_second) + u64(ts.tv_nsec)
			}
		}
	}
	return 0
}

struct StreamRenderPerf {
mut:
	begin        u64
	previous     u64
	max_interval u64
	max_draw     u64
	total_draw   u64
	ticks        int
}

fn (mut perf StreamRenderPerf) record(generation u64, number int, start u64) {
	end := stream_perf_now()
	if perf.begin == 0 {
		perf.begin = start
	}
	if perf.previous != 0 && start - perf.previous > perf.max_interval {
		perf.max_interval = start - perf.previous
	}
	perf.previous = start
	duration := end - start
	if duration > perf.max_draw {
		perf.max_draw = duration
	}
	perf.total_draw += duration
	perf.ticks++
	if end - perf.begin >= u64(ns_per_second) {
		println('stream perf-ui ${generation} ${number} ${end} ${perf.max_interval} ${perf.max_draw} ${perf.total_draw} ${perf.ticks}')
		perf.begin = end
		perf.max_interval = 0
		perf.max_draw = 0
		perf.total_draw = 0
		perf.ticks = 0
	}
}
