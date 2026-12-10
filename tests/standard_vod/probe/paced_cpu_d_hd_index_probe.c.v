module main

import time

$if linux {
	#include <sched.h>
	#include <time.h>

	fn C.sched_setaffinity(int, uint, voidptr) int
	fn C.sched_getaffinity(int, uint, voidptr) int
	fn C.sched_getcpu() int

	fn pace_pin(cpu int) ! {
		if cpu < 0 {
			return
		}
		// Linux's affinity mask here has space for up to 1024 logical CPUs.
		mut mask := []u64{len: 16}
		mask[cpu / 64] = u64(1) << (cpu % 64)
		mut observed := []u64{len: mask.len}
		check(C.sched_setaffinity(0, uint(mask.len * 8), mask.data) == 0
			&& C.sched_getaffinity(0, uint(observed.len * 8), observed.data) == 0
			&& observed == mask && C.sched_getcpu() == cpu, 'cannot verify worker CPU affinity')!
	}

	fn pace_thread_ns() i64 {
		t := C.timespec{}
		if C.clock_gettime(C.CLOCK_THREAD_CPUTIME_ID, &t) != 0 {
			panic('thread CPU clock unavailable')
		}
		return i64(t.tv_sec) * 1_000_000_000 + i64(t.tv_nsec)
	}

	fn pace_sample_cpu() i64 { return pace_thread_ns() }
	fn pace_timer() !voidptr { return unsafe { nil } }
	fn pace_close_timer(_ voidptr) {}
	fn pace_sleep(_ voidptr, ns i64) ! { time.sleep(ns) }
	fn pace_rss() ! { print_soak_rss() }
}
