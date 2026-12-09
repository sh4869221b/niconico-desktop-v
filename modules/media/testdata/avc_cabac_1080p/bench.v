module main

import encoding.binary
import media
import os
import time

#include <time.h>

struct C.timespec {
	tv_sec  i64
	tv_nsec i64
}

fn C.clock_gettime(i32, &C.timespec) i32

fn cpu_ns() !i64 {
	mut ts := C.timespec{}
	if C.clock_gettime(C.CLOCK_THREAD_CPUTIME_ID, &ts) != 0 {
		return error('cannot read the Linux thread CPU clock')
	}
	return ts.tv_sec * 1_000_000_000 + ts.tv_nsec
}

fn run() ! {
	if os.args.len !in [3, 5] || os.args[2] !in ['strict', 'final'] {
		return error('usage: bench <generated.mp4> <strict|final> [width height]')
	}
	width := if os.args.len == 5 { os.args[3].int() } else { 1920 }
	height := if os.args.len == 5 { os.args[4].int() } else { 1080 }
	expected_width := match height {
		360 { 640 }
		720 { 1280 }
		1080 { 1920 }
		else { 0 }
	}

	if expected_width == 0 || width != expected_width {
		return error('the probe expects a 360p, 720p or 1080p fixture')
	}
	data := os.read_bytes(os.args[1])!
	mut first_fragment := 0
	for first_fragment + 8 < data.len
		&& data[first_fragment + 4..first_fragment + 8].bytestr() != 'moof' {
		size := int(binary.big_endian_u32(data[first_fragment..]))
		if size < 8 || size > data.len - first_fragment {
			return error('invalid benchmark MP4 box')
		}
		first_fragment += size
	}
	init := media.parse_init(data[..first_fragment])!
	samples := media.demux_fragment(init, data[first_fragment..])!
	options := media.AvcDecoderOptions{
		allow_cabac_720p:                     height == 720
		allow_cabac_1080p_probe:              height == 1080
		allow_x264_cabac_final_alignment_bit: os.args[2] == 'final'
	}
	mut frame_ns := []u64{cap: samples.len * 3}
	for repeat in 0 .. 4 {
		mut decoder := media.new_avc_decoder_with_options(init.tracks[0], options)!
		watch := time.new_stopwatch()
		start := cpu_ns()!
		for sample in samples {
			before := time.sys_mono_now()
			frame := decoder.decode(sample)!
			elapsed := time.sys_mono_now() - before
			if repeat != 0 {
				frame_ns << elapsed
			}
			if frame.width != width || frame.height != height || frame.pts != sample.pts {
				return error('decoded picture does not match the fixture geometry and PTS')
			}
		}
		cpu := cpu_ns()! - start
		wall := watch.elapsed().nanoseconds()
		if repeat != 0 {
			println('${samples.len} frames, wall ${f64(wall) / 1_000_000.0:.2f} ms, CPU ${f64(cpu) / 1_000_000.0:.2f} ms')
		}
	}
	if os.getenv('NICO_AVC_BENCH_FRAME_TRACE') == '1' {
		for index, ns in frame_ns {
			println('frame ${samples[index % samples.len].pts} ${ns}')
		}
	}
	frame_ns.sort()
	n := frame_ns.len
	if n == 0 {
		return error('no samples in benchmark')
	}
	p50 := f64(frame_ns[(n * 50 + 99) / 100 - 1]) / 1_000_000.0
	p95 := f64(frame_ns[(n * 95 + 99) / 100 - 1]) / 1_000_000.0
	maximum := f64(frame_ns.last()) / 1_000_000.0
	slow := frame_ns.filter(it * 30 > 1_000_000_000).len
	println('per-frame wall ms: p50 ${p50:.2f}, p95 ${p95:.2f}, max ${maximum:.2f}, over 1/30s ${slow}/${n}')
	for line in os.read_lines('/proc/self/status')! {
		if line.starts_with('VmHWM:') {
			println(line)
		}
	}
}

fn main() {
	run() or { panic(err) }
}
