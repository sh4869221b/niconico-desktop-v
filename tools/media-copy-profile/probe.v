module main

import media
import os
import time

fn C.GC_get_memory_use() usize

struct WorkingSet {
	source      []u8
	samples     []media.Sample
	input_bytes usize
	joint_bytes usize
	demux_ns    u64
}

// Keep the source and samples live for the joint measurement. Returning the
// source is optional only for the revision whose demuxer owns its sample bytes.
@[noinline]
fn read_working_set(path string, keep_source bool) !WorkingSet {
	source := os.read_bytes(path)!
	init := media.InitSegment{
		tracks: [media.Track{
			id:        1
			timescale: 48000
			codec:     .aac
		}]
	}
	gc_collect()
	input_bytes := C.GC_get_memory_use()
	start := time.sys_mono_now()
	samples := media.demux_fragment(init, source)!
	demux_ns := time.sys_mono_now() - start
	gc_collect()
	joint_bytes := C.GC_get_memory_use()
	if source.last() == 0 {
		return error('Unexpected fragment sentinel')
	}
	return WorkingSet{
		source:      if keep_source { source } else { []u8{} }
		samples:     samples
		input_bytes: input_bytes
		joint_bytes: joint_bytes
		demux_ns:    demux_ns
	}
}

fn peak_rss_kib() !int {
	for line in os.read_lines('/proc/self/status')! {
		if line.starts_with('VmHWM:') {
			return line.fields()[1].int()
		}
	}
	return error('VmHWM is unavailable')
}

fn main() {
	if os.args.len != 6 || !gc_is_enabled() {
		panic('Expected a fixture, sample count, sample size, source mode and fragment size with default GC')
	}
	path, count, size := os.args[1], os.args[2].int(), os.args[3].int()
	keep_source := os.args[4] == 'keep'
	fragment_size := os.args[5].int()
	set := read_working_set(path, keep_source) or { panic(err) }
	gc_collect()
	retained_bytes := C.GC_get_memory_use()
	if set.samples.len != count || (keep_source && set.source.len != fragment_size)
		|| (!keep_source && set.source.len != 0) {
		panic('Unexpected working set')
	}
	if keep_source && set.source.last() == 0 {
		panic('Unexpected retained fragment sentinel')
	}
	for i, sample in set.samples {
		if sample.data.len != size || sample.dts != i64(i) * 1024 || sample.pts != sample.dts
			|| sample.duration != 1024 {
			panic('Unexpected synthetic sample metadata')
		}
		value := u8(i % 251 + 1)
		for byte in sample.data {
			if byte != value {
				panic('Unexpected synthetic sample payload')
			}
		}
	}
	rss := peak_rss_kib() or { panic(err) }
	println('${set.input_bytes} ${set.joint_bytes} ${retained_bytes} ${rss} ${set.demux_ns}')
}
