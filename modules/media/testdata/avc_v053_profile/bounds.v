module main

import kernels
import os

#include <time.h>

struct C.timespec {
	tv_sec  i64
	tv_nsec i64
}

fn C.clock_gettime(i32, &C.timespec) i32

fn thread_cpu_ns() !i64 {
	mut ts := C.timespec{}
	if C.clock_gettime(C.CLOCK_THREAD_CPUTIME_ID, &ts) != 0 {
		return error('cannot read thread CPU time')
	}
	return ts.tv_sec * 1_000_000_000 + ts.tv_nsec
}

fn main() {
	if os.args.len != 2 {
		panic('usage: bounds <phase>')
	}
	phase := os.args[1].int()
	lookup := [52]u8{init: u8((index * 13 + 3) % 251)}
	samples := []u8{len: 4096, init: u8((index * 17 + index / 51) % 52)}
	for _ in 0 .. 3 {
		start := thread_cpu_ns() or { panic(err) }
		total := kernels.total(samples, lookup, phase, 32 * 1024 * 1024)
		stop := thread_cpu_ns() or { panic(err) }
		println('${total} ${stop - start}')
	}
}
